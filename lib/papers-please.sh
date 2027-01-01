#!/usr/bin/env bash
# Papers-Please: build-staleness guard for build -> stage pipelines.
#
# "Papers, please."  The builder stamps its artifacts, the gate
# inspector checks the papers, and stale artifacts do not pass.
#
# Generalized from Free9x's tools/build-fingerprint.sh and the
# refusal block in its make-boot-image.sh (compat + DOS artifact
# groups, stamp invalidation up front in the builders).  The
# protocol, unchanged in substance:
#
#   1. BUILDER invalidates the stamp UP FRONT (rm), so a failed or
#      interrupted build can never leave a stamp that matches
#      old/partial artifacts.
#   2. BUILDER, only after a fully successful build, records a
#      content fingerprint of the declared inputs (source dirs,
#      files, globs, dependency archives) in the stamp file,
#      atomically (temp + rename).
#   3. GATE (stage/package/test entry) recomputes the fingerprint
#      and compares: missing stamp, missing artifact, or mismatch
#      means the artifacts predate the current sources (failed/
#      partial build, or sources edited since) -> refuse, with the
#      rebuild command as the hint.  PP_ALLOW_STALE=1 (legacy
#      F9X_ALLOW_STALE=1) downgrades refusal to a warning for
#      deliberately partial/experimental staging.
#
# Timestamps are never consulted: the stamp is a content hash, so
# it catches exactly the silent-stale failure mode (old DLLs/EXEs
# left behind by a failed build, happily shipped by the stager).
#
# This file only defines functions; sourcing it checks nothing.

# Hash a null-separated file list (paths relative to cwd, or as
# given).  Algorithm preserved from Free9x: sort paths, hash each
# file with sha256sum (line includes the path as given), hash the
# concatenation.  Prefer relative inputs so stamps survive a
# checkout move; absolute inputs (e.g. dependency archives outside
# the tree) hash their absolute path too -- stamps are machine-
# local build artifacts, never shipped.
_pp_hash_file_list() {
    LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1
}

# True when stale artifacts are downgraded to warnings
# (PP_ALLOW_STALE=1, legacy F9X_ALLOW_STALE=1; =0/unset refuses).
pp_allow_stale() {
    local v="${PP_ALLOW_STALE:-${F9X_ALLOW_STALE:-}}"
    [[ "$v" == "1" ]]
}

# Fingerprint the declared inputs under ROOT and print the hash.
# Items (repeatable):
#   dir:<path>    every regular file under <path>, recursively
#   file:<path>   one file (may be absolute, e.g. a dependency zip)
#   glob:<pat>    shell glob relative to ROOT (no globstar: '*'
#                 does not cross '/'; must match at least one file)
# Paths are relative to ROOT unless absolute.  Any missing declared
# input is an error (return 1, no hash printed): a renamed-away
# input must not silently change the fingerprint.
pp_fingerprint() {
    local root="$1"
    shift
    local item kind path p
    for item in "$@"; do
        kind="${item%%:*}"
        path="${item#*:}"
        case "$kind" in
            dir)
                p="$path"; [[ "$p" == /* ]] || p="$root/$p"
                [[ -d "$p" ]] || { echo "papers-please: missing input directory: $path (under $root)" >&2; return 1; }
                ;;
            file)
                p="$path"; [[ "$p" == /* ]] || p="$root/$p"
                [[ -f "$p" ]] || { echo "papers-please: missing input file: $path (under $root)" >&2; return 1; }
                ;;
            glob)
                (cd "$root" 2>/dev/null && compgen -G "$path" >/dev/null) \
                    || { echo "papers-please: glob matched nothing: $path (under $root)" >&2; return 1; }
                ;;
            *)
                echo "papers-please: unknown fingerprint item kind: $item (want dir:/file:/glob:)" >&2
                return 1
                ;;
        esac
    done
    (
        set -o pipefail
        cd "$root" || exit 1
        {
            for item in "$@"; do
                kind="${item%%:*}"
                path="${item#*:}"
                case "$kind" in
                    dir) find "$path" -type f -print0 ;;
                    file) printf '%s\0' "$path" ;;
                    glob) compgen -G "$path" | tr '\n' '\0' ;;
                esac
            done
        } | _pp_hash_file_list
    )
}

# Invalidate a stamp (call UP FRONT in builders, before building).
pp_stamp_invalidate() {
    rm -f -- "$1"
}

# Compute the fingerprint and write it to STAMPFILE atomically;
# prints the hash.  Call ONLY after a fully successful build.
# Usage: pp_stamp_write STAMPFILE ROOT ITEM...
pp_stamp_write() {
    local stamp="$1"
    local root="$2"
    shift 2
    local hash=""
    hash="$(pp_fingerprint "$root" "$@")" || return 1
    mkdir -p "$(dirname "$stamp")"
    printf '%s\n' "$hash" > "$stamp.tmp.$$" || return 1
    mv -f "$stamp.tmp.$$" "$stamp"
    printf '%s\n' "$hash"
}

# --- gating ---------------------------------------------------------------
# Aggregate pattern (several artifact groups, one verdict):
#
#   pp_gate_begin
#   pp_check compat "$COMPAT_STAMP" "$ROOT" "./tools/build-compat.sh" \
#       "$COMPAT_DIR" -- dir:src/compat file:tools/build-compat.sh
#   pp_check dos "$DOS_STAMP" "$ROOT" "./tools/build-dos.sh" \
#       "$BUILD/FREE9X.EXE" -- dir:src/core file:Makefile.dos
#   pp_gate_end || exit 1        # under set -e: refuses stale staging
#
# pp_check prints the verdict line per group; pp_gate_end prints
# the stage-anyway hint and returns 1 when anything was stale
# (unless PP_ALLOW_STALE=1, which downgrades to a warning).
PP_STALE=0

pp_gate_begin() {
    PP_STALE=0
}

# Check one artifact group.  Returns 0 fresh, 1 stale (and sets
# PP_STALE=1).  Under `set -e`, call as:  pp_check ... || true
# Usage: pp_check LABEL STAMPFILE ROOT HINT [ARTIFACT...] -- ITEM...
pp_check() {
    local label="$1"
    local stamp="$2"
    local root="$3"
    local hint="$4"
    shift 4
    local -a artifacts=()
    while (( $# > 0 )) && [[ "$1" != "--" ]]; do
        artifacts+=("$1")
        shift
    done
    (( $# > 0 )) && shift   # consume --
    local level="error"
    pp_allow_stale && level="warning"
    local stale=0
    local artifact apath
    for artifact in "${artifacts[@]}"; do
        apath="$artifact"
        [[ "$apath" == /* ]] || apath="$root/$apath"
        if [[ ! -e "$apath" ]]; then
            stale=1
            break
        fi
    done
    local have="" want=""
    if [[ "$stale" -eq 0 ]]; then
        if [[ ! -f "$stamp" ]]; then
            stale=1
        else
            have="$(cat "$stamp" 2>/dev/null || true)"
            want="$(pp_fingerprint "$root" "$@" 2>/dev/null || true)"
            [[ -n "$want" && "$have" == "$want" ]] || stale=1
        fi
    fi
    if [[ "$stale" -eq 1 ]]; then
        PP_STALE=1
        echo "$level: $label artifacts are missing or stale;" >&2
        echo "       run $hint to rebuild them" >&2
        return 1
    fi
    return 0
}

# Verdict for the checks since pp_gate_begin.
pp_gate_end() {
    if [[ "$PP_STALE" -eq 1 ]]; then
        if pp_allow_stale; then
            echo "warning: stale artifacts allowed (PP_ALLOW_STALE=1)" >&2
            return 0
        fi
        echo "hint: set PP_ALLOW_STALE=1 to stage anyway" >&2
        return 1
    fi
    return 0
}

# One-shot convenience: a single group, refuse-or-pass immediately.
# Usage: pp_require LABEL STAMPFILE ROOT HINT [ARTIFACT...] -- ITEM...
pp_require() {
    pp_gate_begin
    pp_check "$@" || true
    pp_gate_end
}

# --- recorded-items stamps --------------------------------------------------
# Some gates cannot declare a consumer artifact's inputs themselves
# (a generic stage/run wrapper stages many differently-built
# executables).  Recorded-items stamps let the BUILDER record the
# item list next to the stamp fingerprint; the gate then recomputes
# the fingerprint over the recorded list.  The list is data, not
# trust: it names the files the builder claims went in, and editing
# any of them after the build changes the fingerprint and fails the
# check.  A builder that records the wrong list only narrows its own
# coverage.  Convention: INPUTSFILE sits next to STAMPFILE and holds
# one item spec per line, exactly as passed to the fingerprint.
#
# Usage: pp_stamp_write_recorded STAMPFILE INPUTSFILE ROOT ITEM...
pp_stamp_write_recorded() {
    local stamp="$1"
    local inputs="$2"
    local root="$3"
    shift 3
    pp_stamp_write "$stamp" "$root" "$@" || return 1
    mkdir -p "$(dirname "$inputs")"
    printf '%s\n' "$@" > "$inputs.tmp.$$" || return 1
    mv -f "$inputs.tmp.$$" "$inputs"
}

# One-shot recorded check: recompute over the recorded items.
# Missing inputs file = no recorded items = fingerprint cannot
# match = stale (PP_ALLOW_STALE downgrades as usual).
# Usage: pp_require_recorded LABEL STAMPFILE INPUTSFILE ROOT HINT [ARTIFACT...]
pp_require_recorded() {
    local label="$1"
    local stamp="$2"
    local inputs="$3"
    local root="$4"
    local hint="$5"
    shift 5
    local -a items=()
    local line=""
    if [[ -f "$inputs" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -n "$line" ]] && items+=("$line")
        done < "$inputs"
    fi
    pp_require "$label" "$stamp" "$root" "$hint" "$@" -- "${items[@]}"
}

# --- build-mode stamps -----------------------------------------------------
# Some build systems do not track command-line macro/flag changes
# (Free9x's wmake only tracks source timestamps): switching modes
# must discard stale objects or the old binary is silently reused.
# pp_mode_stamp_changed records the current NAME=VALUE mode stamps
# under DIR (<name>.flag files); it returns 1 (and updates the
# stamps) when any value differs from what is recorded, 0 when
# unchanged.  Caller discards objects on the 1 path:
#
#   if ! pp_mode_stamp_changed "$BUILD/dos" smoke=$SMOKE_FLAG; then
#       rm -f "$BUILD/dos"/*.obj ...
#   fi
pp_mode_stamp_changed() {
    local dir="$1"
    shift
    local pair name value stamp current changed=0
    for pair in "$@"; do
        name="${pair%%=*}"
        value="${pair#*=}"
        if [[ ! "$name" =~ ^[A-Za-z0-9._-]+$ ]]; then
            echo "papers-please: bad mode stamp name: $name" >&2
            return 2
        fi
        stamp="$dir/$name.flag"
        current="$(cat "$stamp" 2>/dev/null || true)"
        [[ "$current" == "$value" ]] || changed=1
    done
    if [[ "$changed" -eq 1 ]]; then
        mkdir -p "$dir"
        for pair in "$@"; do
            name="${pair%%=*}"
            value="${pair#*=}"
            stamp="$dir/$name.flag"
            printf '%s' "$value" > "$stamp.tmp.$$"
            mv -f "$stamp.tmp.$$" "$stamp"
        done
        return 1
    fi
    return 0
}

# --- legacy Free9x aliases --------------------------------------------------
# Drop-in replacements for tools/build-fingerprint.sh: same input
# sets, same hashing, so stamps written by the old functions
# validate under these and vice versa.

# Fingerprint of everything that goes into the compat DLLs.
# Args: ROOT HXRT_ZIP HXGUI_ZIP
f9x_compat_fingerprint() {
    local root="$1" hxrt="$2" hxgui="$3"
    pp_fingerprint "$root" \
        dir:src/compat dir:src/core dir:include \
        glob:tools/gen-*.py \
        file:tools/build-compat.sh file:tools/build-fingerprint.sh \
        "file:$hxrt" "file:$hxgui"
}

# Fingerprint of everything that goes into FREE9X.EXE.
# Args: ROOT
f9x_dos_fingerprint() {
    local root="$1"
    pp_fingerprint "$root" \
        dir:src/platform/dos dir:src/core dir:src/guest dir:include \
        file:tools/build-dos.sh file:tools/build-fingerprint.sh \
        file:Makefile.dos
}
