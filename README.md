# Papers-Please

"Your papers, please." A build-staleness guard for build → stage
pipelines: builders stamp their artifacts with a content fingerprint
of their inputs, and the stage/package gate refuses anything whose
papers don't check out.

Extracted and generalized from Free9x's `tools/build-fingerprint.sh`
+ the refusal block in its `make-boot-image.sh`, where it catches the
silent-stale failure mode: a failed or partial build leaves older
DLLs/EXEs in the build tree, sources get edited, and the stager
happily ships the old artifacts paired with new code. Timestamps
can't be trusted for this (partial builds, clock skew, copied trees);
a content hash over the declared inputs can.

## The protocol

1. **Builder invalidates up front.** `pp_stamp_invalidate
   build/.compat-fingerprint` at build start — a failed or
   interrupted build can never leave a matching stamp behind
   old/partial artifacts.
2. **Builder stamps on success only.** After every artifact linked
   successfully: `pp_stamp_write stamp root inputs...` — fingerprint
   over `dir:`/`file:`/`glob:` inputs, written atomically
   (temp + rename).
3. **Gate recomputes and compares.** Missing stamp, missing
   artifact, or fingerprint mismatch = stale → refuse with the
   rebuild command as the hint. `PP_ALLOW_STALE=1` downgrades
   refusal to a warning for deliberately partial/experimental
   staging. Multiple artifact groups aggregate into one verdict.

Plus **mode stamps** for build systems that don't track flag
changes (command-line macros, feature toggles): `pp_mode_stamp_changed`
detects mode flips so the caller can discard stale objects instead
of silently reusing the old binary.

Plus **recorded-items stamps** for gates that cannot declare a
consumer artifact's inputs themselves (generic stage/run wrappers
staging many differently-built executables): `pp_stamp_write_recorded
stamp inputs root items...` records the item list next to the
fingerprint, and `pp_require_recorded label stamp inputs root hint
[artifacts...]` recomputes over the recorded list. The list is
data, not trust — editing any recorded input after the build
changes the fingerprint and fails the check.

## Quick start (bash)

```sh
source /path/to/Papers-Please/lib/papers-please.sh   # or symlink it in

# in the builder, at the end of a successful build:
pp_stamp_write build/.compat-fingerprint "$ROOT" \
    dir:src/compat dir:src/core dir:include \
    glob:tools/gen-*.py file:tools/build-compat.sh file:$HXRT_ZIP

# in the stager/gate:
pp_gate_begin
pp_check compat build/.compat-fingerprint "$ROOT" ./tools/build-compat.sh \
    build/compat -- \
    dir:src/compat dir:src/core dir:include \
    glob:tools/gen-*.py file:tools/build-compat.sh file:$HXRT_ZIP
pp_check dos build/.dos-fingerprint "$ROOT" ./tools/build-dos.sh \
    build/FREE9X.EXE -- dir:src/core file:Makefile.dos
pp_gate_end || exit 1
```

## Quick start (CLI)

```sh
tools/papers-please.sh stamp   build/.stamp $ROOT dir:src file:tools/build.sh
tools/papers-please.sh check widget build/.stamp $ROOT ./tools/build.sh \
    build/widget.bin -- dir:src file:tools/build.sh
tools/papers-please.sh invalidate build/.stamp
tools/papers-please.sh mode-changed build/modes smoke=0 metrics=0   # exit 1 = changed
```

Run `make demo` for a self-contained build→stage→stale→rebuild walkthrough.

## Layout

| Path | What |
|---|---|
| `lib/papers-please.sh` | Core: fingerprinting, stamp lifecycle, gate (`pp_check`/`pp_gate_*`), mode stamps, legacy `f9x_*_fingerprint` aliases (byte-identical hashes). |
| `tools/papers-please.sh` | CLI: `stamp` / `invalidate` / `check` / `mode-changed`. |
| `examples/demo.sh` | Runnable end-to-end demo (temp tree, cleaned up). |
| `tests/test-papers-please.sh` | Unit + CLI + legacy-equivalence + demo tests. |
| `docs/DESIGN.md` | Protocol rationale, invariants, failure modes, Free9x mapping. |
| `docs/MIGRATION.md` | Adopting in Free9x (shim + alias equivalence) and other projects. |

## Configuration

| Variable | Meaning |
|---|---|
| `PP_ALLOW_STALE=1` | Downgrade stale refusal to a warning (legacy `F9X_ALLOW_STALE=1` honoured). |
| input kinds `dir:` / `file:` / `glob:` | `file:` may be absolute (dependency archives); `glob:` is a shell glob relative to the root and must match ≥1 file. Any missing declared input fails loudly instead of silently changing the fingerprint. |

Stamps are machine-local build artifacts (the hash covers paths as
given, so prefer relative inputs): never ship or commit them.

## Name

Named for the border-inspector routine: every artifact presents its
stamp, the gate recomputes it from the current sources, and anything
stale is turned away — usually with a stamp of refusal and
instructions to come back with fresh papers. (Hence also the
`PP_` prefix.)

Not affiliated with the video game "Papers, Please" or Lucas Pope.
