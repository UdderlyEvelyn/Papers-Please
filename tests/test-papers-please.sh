#!/usr/bin/env bash
# Papers-Please tests: fingerprint determinism/change detection,
# stamp lifecycle, gate aggregation + allow-stale downgrade,
# mode stamps, legacy f9x_* alias equivalence, CLI, demo.
# All against temp trees.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib/papers-please.sh
source "$ROOT/lib/papers-please.sh"

fail=0
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "ok - $desc"; else echo "FAIL - $desc" >&2; fail=1; fi
}
check_not() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "FAIL (unexpected pass) - $desc" >&2; fail=1; else echo "ok - $desc"; fi
}

P="$TMP/proj"
mkdir -p "$P/src/sub" "$P/tools" "$P/build"
printf 'one\n' > "$P/src/a.txt"
printf 'two\n' > "$P/src/sub/b.txt"
printf '# builder\n' > "$P/tools/build.sh"
printf 'dep-content\n' > "$TMP/dep.zip"

spec=(dir:src file:tools/build.sh "file:$TMP/dep.zip")

# --- fingerprint determinism + sensitivity -----------------------------------
h1="$(pp_fingerprint "$P" "${spec[@]}")"
h2="$(pp_fingerprint "$P" "${spec[@]}")"
check "fingerprint deterministic" test "$h1" = "$h2"
check "fingerprint is a sha256 hex" \
    bash -c '[[ "$1" =~ ^[0-9a-f]{64}$ ]]' _ "$h1"

printf 'one-changed\n' > "$P/src/a.txt"
h3="$(pp_fingerprint "$P" "${spec[@]}")"
check "content edit changes fingerprint" test "$h1" != "$h3"
printf 'one\n' > "$P/src/a.txt"
printf 'new\n' > "$P/src/c.txt"
h4="$(pp_fingerprint "$P" "${spec[@]}")"
check "added file changes fingerprint" test "$h1" != "$h4"
rm "$P/src/c.txt"
rm "$P/src/sub/b.txt"
h5="$(pp_fingerprint "$P" "${spec[@]}")"
check "removed file changes fingerprint" test "$h1" != "$h5"
printf 'two\n' > "$P/src/sub/b.txt"

printf 'dep-changed\n' > "$TMP/dep.zip"
h6="$(pp_fingerprint "$P" "${spec[@]}")"
check "dependency (absolute file:) change detected" test "$h1" != "$h6"
printf 'dep-content\n' > "$TMP/dep.zip"

check_not "missing dir input fails" pp_fingerprint "$P" dir:no-such-dir
check_not "missing file input fails" pp_fingerprint "$P" file:no-such.txt
check_not "glob with no matches fails" pp_fingerprint "$P" 'glob:tools/nope-*.py'
check_not "unknown item kind fails" pp_fingerprint "$P" bogus:src
g1="$(pp_fingerprint "$P" 'glob:tools/*.sh')"
check "glob fingerprint computes" test -n "$g1"

# --- stamp lifecycle + gate ----------------------------------------------------
STAMP="$P/build/.stamp"
printf 'artifact\n' > "$P/build/out.bin"
check_not "check fails with no stamp" \
    pp_require widget "$STAMP" "$P" "./tools/build.sh" "$P/build/out.bin" -- "${spec[@]}"

pp_stamp_write "$STAMP" "$P" "${spec[@]}" >/dev/null
check "stamp file written" test -f "$STAMP"
check "check passes fresh" \
    pp_require widget "$STAMP" "$P" "./tools/build.sh" "$P/build/out.bin" -- "${spec[@]}"

printf 'edited\n' >> "$P/src/a.txt"
check_not "check refuses after source edit" \
    pp_require widget "$STAMP" "$P" "./tools/build.sh" "$P/build/out.bin" -- "${spec[@]}"
check "PP_ALLOW_STALE=1 downgrades to warning (passes)" \
    env PP_ALLOW_STALE=1 bash -c "source '$ROOT/lib/papers-please.sh'; pp_require widget '$STAMP' '$P' './tools/build.sh' '$P/build/out.bin' -- ${spec[*]}"
check "legacy F9X_ALLOW_STALE=1 also downgrades" \
    env F9X_ALLOW_STALE=1 bash -c "source '$ROOT/lib/papers-please.sh'; pp_require widget '$STAMP' '$P' './tools/build.sh' '$P/build/out.bin' -- ${spec[*]}"
check_not "PP_ALLOW_STALE=0 does not downgrade" \
    env PP_ALLOW_STALE=0 bash -c "source '$ROOT/lib/papers-please.sh'; pp_require widget '$STAMP' '$P' './tools/build.sh' '$P/build/out.bin' -- ${spec[*]}"
printf 'one\n' > "$P/src/a.txt"

rm "$P/build/out.bin"
check_not "check refuses when artifact missing (stamp fresh)" \
    pp_require widget "$STAMP" "$P" "./tools/build.sh" "$P/build/out.bin" -- "${spec[@]}"
printf 'artifact\n' > "$P/build/out.bin"

pp_stamp_invalidate "$STAMP"
check "invalidate removes stamp" test ! -e "$STAMP"
check_not "check refuses after invalidate (failed-build shape)" \
    pp_require widget "$STAMP" "$P" "./tools/build.sh" "$P/build/out.bin" -- "${spec[@]}"

# aggregate gate: one fresh group + one stale group -> refuse; both fresh -> pass
pp_stamp_write "$STAMP" "$P" "${spec[@]}" >/dev/null
printf 'x\n' > "$P/other.txt"
line() {
    pp_gate_begin
    pp_check widget "$STAMP" "$P" "./tools/build.sh" "$P/build/out.bin" -- "${spec[@]}" || true
    pp_check other "$P/build/.other-stamp" "$P" "./tools/build.sh" "$P/other.txt" -- file:other.txt || true
    pp_gate_end
}
check_not "aggregate gate refuses when any group stale" line
pp_stamp_write "$P/build/.other-stamp" "$P" file:other.txt >/dev/null
check "aggregate gate passes when all fresh" line

# --- mode stamps -----------------------------------------------------------------
check_not "mode changed on first record" pp_mode_stamp_changed "$P/build/modes" "smoke=0" "metrics=0"
check "mode unchanged right after" pp_mode_stamp_changed "$P/build/modes" "smoke=0" "metrics=0"
check_not "mode changed when a value flips" pp_mode_stamp_changed "$P/build/modes" "smoke=1" "metrics=0"
check "mode stamps updated to new values" \
    bash -c '[[ "$(cat "$1/smoke.flag")" == 1 && "$(cat "$1/metrics.flag")" == 0 ]]' _ "$P/build/modes"
check_not "bad mode stamp name rejected" pp_mode_stamp_changed "$P/build/modes" "bad/name=1"

# --- legacy f9x_* alias equivalence ----------------------------------------------
# Build a fixture shaped like Free9x's inputs and compare the alias
# against the original algorithm computed inline (same file set,
# same hashing) - stamps must be interchangeable.
F="$TMP/f9xstyle"
mkdir -p "$F/src/compat" "$F/src/core" "$F/src/platform/dos" "$F/src/guest" "$F/include" "$F/tools"
for f in src/compat/a.c src/core/b.c src/platform/dos/c.c src/guest/d.c include/e.h \
         tools/build-compat.sh tools/build-dos.sh tools/build-fingerprint.sh tools/gen-x.py Makefile.dos; do
    mkdir -p "$F/$(dirname "$f")"
    printf 'content-%s\n' "$f" > "$F/$f"
done
printf 'zip1\n' > "$TMP/HXRT.zip"; printf 'zip2\n' > "$TMP/HXGUI.zip"
legacy_expected() {
    (
        cd "$F" || exit 1
        {
            find src/compat src/core include -type f -print0
            find tools -maxdepth 1 -name 'gen-*.py' -print0
            printf '%s\0' tools/build-compat.sh tools/build-fingerprint.sh "$TMP/HXRT.zip" "$TMP/HXGUI.zip"
        } | LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1
    )
}
compat_actual="$(f9x_compat_fingerprint "$F" "$TMP/HXRT.zip" "$TMP/HXGUI.zip")"
check "f9x_compat_fingerprint matches legacy algorithm" \
    test "$compat_actual" = "$(legacy_expected)"
legacy_dos_expected() {
    (
        cd "$F" || exit 1
        {
            find src/platform/dos src/core src/guest include -type f -print0
            printf '%s\0' tools/build-dos.sh tools/build-fingerprint.sh Makefile.dos
        } | LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1
    )
}
dos_actual="$(f9x_dos_fingerprint "$F")"
check "f9x_dos_fingerprint matches legacy algorithm" \
    test "$dos_actual" = "$(legacy_dos_expected)"

# --- CLI ---------------------------------------------------------------------------
CLI="$ROOT/tools/papers-please.sh"
check "CLI stamp+check roundtrip" \
    bash -c '"$1" stamp "$2" "$3" dir:src file:tools/build.sh >/dev/null && "$1" check widget "$2" "$3" ./tools/build.sh "$4/build/out.bin" -- dir:src file:tools/build.sh' \
    _ "$CLI" "$P/build/.cli-stamp" "$P" "$P"
printf 'cli-edit\n' >> "$P/src/a.txt"
check_not "CLI check refuses after edit" \
    "$CLI" check widget "$P/build/.cli-stamp" "$P" ./tools/build.sh "$P/build/out.bin" -- dir:src file:tools/build.sh
check "CLI check allow-stale passes" \
    env PP_ALLOW_STALE=1 "$CLI" check widget "$P/build/.cli-stamp" "$P" ./tools/build.sh "$P/build/out.bin" -- dir:src file:tools/build.sh
check_not "CLI unknown command exits 2" "$CLI" frobnicate
printf 'one\n' > "$P/src/a.txt"

# --- recorded-items stamps ---------------------------------------------------
RSTAMP="$P/build/.recorded-stamp"
RINPUTS="$P/build/.recorded-inputs"
printf 'recorded-artifact\n' > "$P/build/recorded.bin"
check "recorded stamp+inputs written" \
    bash -c "source '$ROOT/lib/papers-please.sh'; pp_stamp_write_recorded '$RSTAMP' '$RINPUTS' '$P' dir:src file:tools/build.sh >/dev/null && test -f '$RSTAMP' && test -f '$RINPUTS'"
check "recorded check passes fresh" \
    pp_require_recorded widget "$RSTAMP" "$RINPUTS" "$P" "./tools/build.sh" "$P/build/recorded.bin"
printf 'recorded-edit\n' >> "$P/src/a.txt"
check_not "recorded check refuses after recorded-input edit" \
    pp_require_recorded widget "$RSTAMP" "$RINPUTS" "$P" "./tools/build.sh" "$P/build/recorded.bin"
check "recorded check allow-stale downgrades" \
    env PP_ALLOW_STALE=1 bash -c "source '$ROOT/lib/papers-please.sh'; pp_require_recorded widget '$RSTAMP' '$RINPUTS' '$P' './tools/build.sh' '$P/build/recorded.bin'"
printf 'one\n' > "$P/src/a.txt"
check_not "recorded check refuses with inputs file missing" \
    bash -c "source '$ROOT/lib/papers-please.sh'; pp_require_recorded widget '$RSTAMP' '$P/build/no-inputs' '$P' './tools/build.sh' '$P/build/recorded.bin'"
check_not "recorded check refuses when artifact missing" \
    bash -c "source '$ROOT/lib/papers-please.sh'; rm -f '$P/build/recorded.bin'; pp_require_recorded widget '$RSTAMP' '$RINPUTS' '$P' './tools/build.sh' '$P/build/recorded.bin'"
check "invalidated recorded stamp refuses" \
    bash -c "source '$ROOT/lib/papers-please.sh'; printf 'recorded-artifact\n' > '$P/build/recorded.bin'; pp_stamp_invalidate '$RSTAMP'; ! pp_require_recorded widget '$RSTAMP' '$RINPUTS' '$P' './tools/build.sh' '$P/build/recorded.bin'"

# --- demo ----------------------------------------------------------------------------
check "examples/demo.sh passes" "$ROOT/examples/demo.sh"

if (( fail )); then
    echo "test-papers-please: FAILURES" >&2
    exit 1
fi
echo "test-papers-please: all checks passed"
