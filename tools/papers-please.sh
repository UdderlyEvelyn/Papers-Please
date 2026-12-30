#!/usr/bin/env bash
# Papers-Please CLI: stamp / invalidate / check build artifacts.
#
#   papers-please stamp STAMPFILE ROOT ITEM...
#       Write the stamp (call ONLY after a successful build;
#       invalidate first, at build start).
#   papers-please invalidate STAMPFILE
#       Remove a stamp (call UP FRONT in builders).
#   papers-please check LABEL STAMPFILE ROOT HINT [ARTIFACT...] -- ITEM...
#       Exit 0 when fresh, 1 when stale (PP_ALLOW_STALE=1
#       downgrades stale to a warning and still exits 0).
#   papers-please mode-changed DIR NAME=VALUE...
#       Exit 1 (and update the mode stamps) when any mode value
#       differs from the recorded one; 0 when unchanged.
#
# ITEMs are dir:<path> / file:<path> / glob:<pat> relative to ROOT
# (file: may be absolute).  See lib/papers-please.sh.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
# shellcheck source=lib/papers-please.sh
source "$LIB_DIR/papers-please.sh"

usage() {
    sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

cmd="${1:-}"
case "$cmd" in
    stamp)
        shift
        (( $# >= 2 )) || { usage >&2; exit 2; }
        pp_stamp_write "$@" || exit 1
        ;;
    invalidate)
        shift
        (( $# == 1 )) || { usage >&2; exit 2; }
        pp_stamp_invalidate "$1"
        ;;
    check)
        shift
        (( $# >= 5 )) || { usage >&2; exit 2; }
        pp_gate_begin
        pp_check "$@" || true
        pp_gate_end
        ;;
    mode-changed)
        shift
        (( $# >= 2 )) || { usage >&2; exit 2; }
        pp_mode_stamp_changed "$@"
        rc=$?
        exit "$rc"
        ;;
    -h|--help|help|"")
        usage
        ;;
    *)
        echo "papers-please: unknown command: $cmd" >&2
        usage >&2
        exit 2
        ;;
esac
