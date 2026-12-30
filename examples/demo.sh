#!/usr/bin/env bash
# Papers-Please demo: build (stamp), stage (check), edit source
# without rebuilding (refused), rebuild (passes again).
# Everything happens in a temp tree that is removed on exit.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/papers-please.sh
source "$ROOT/lib/papers-please.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/papers-please-demo.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/src" "$WORK/build" "$WORK/staged"
STAMP="$WORK/build/.widget-fingerprint"

build_widget() {
    echo "== build =="
    pp_stamp_invalidate "$STAMP"          # up front: a failed build leaves no stamp
    cat "$WORK/src/widget.txt" > "$WORK/build/widget.txt"
    pp_stamp_write "$STAMP" "$WORK" dir:src file:tools/build.sh >/dev/null \
        || { echo "demo build FAILED"; exit 1; }
    echo "built + stamped"
}
mkdir -p "$WORK/tools"
printf '#!/bin/sh\n# demo builder\n' > "$WORK/tools/build.sh"
printf 'widget v1\n' > "$WORK/src/widget.txt"

stage_widget() {
    echo "== stage =="
    pp_gate_begin
    pp_check widget "$STAMP" "$WORK" "./tools/build.sh" \
        "$WORK/build/widget.txt" -- dir:src file:tools/build.sh || true
    if ! pp_gate_end; then
        echo "demo: staging REFUSED (papers expired)"
        return 1
    fi
    cp "$WORK/build/widget.txt" "$WORK/staged/widget.txt"
    echo "staged: $(cat "$WORK/staged/widget.txt")"
}

build_widget
stage_widget || exit 1

echo "== edit source WITHOUT rebuilding =="
printf 'widget v2 (unbuilt)\n' > "$WORK/src/widget.txt"
stage_widget && { echo "demo: BUG - stale staging was allowed"; exit 1; } \
    || echo "demo: correctly refused stale artifacts"

echo "== PP_ALLOW_STALE=1 downgrades to a warning =="
if PP_ALLOW_STALE=1 stage_widget; then
    echo "demo: allowed with warning, as intended"
fi

echo "== rebuild =="
build_widget
stage_widget || exit 1
echo "demo: PASS"
