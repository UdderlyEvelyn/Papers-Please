# Migrating a project (Free9x first) onto Papers-Please

Nothing depends on this project yet. Adoption is a shim plus, where
wanted, replacing the hand-rolled refusal block with the gate trio.

## Free9x (byte-identical hashes)

`lib/papers-please.sh` ships `f9x_compat_fingerprint` and
`f9x_dos_fingerprint` aliases that produce byte-identical stamps to
`tools/build-fingerprint.sh` (same input sets, same hashing —
pinned by `tests/test-papers-please.sh`). So adoption cannot
invalidate existing stamps or change behaviour:

**Option A — shim only.** Replace `tools/build-fingerprint.sh`
with a symlink (or a one-line `source`) to
`lib/papers-please.sh`. Every existing call site
(`build-dos.sh`, `build-compat.sh`, `make-boot-image.sh`) keeps
working unchanged, including `F9X_ALLOW_STALE=1`.

**Option B — shim + gate trio.** Additionally replace the refusal
block in `make-boot-image.sh` with:

```sh
pp_gate_begin
pp_check compat "$COMPAT_STAMP" "$ROOT" "./tools/build-dos.sh" \
    -- dir:src/compat dir:src/core dir:include \
        glob:tools/gen-*.py \
        file:tools/build-compat.sh file:tools/build-fingerprint.sh \
        "file:$HXRT_ZIP" "file:$HXGUI_ZIP" || true
pp_check dos "$DOS_STAMP" "$ROOT" "./tools/build-dos.sh" \
    "$ROOT/build/FREE9X.EXE" -- \
    dir:src/platform/dos dir:src/core dir:src/guest dir:include \
    file:tools/build-dos.sh file:tools/build-fingerprint.sh \
    file:Makefile.dos || true
pp_gate_end || exit 1
```

And in the builders, `pp_stamp_invalidate` up front +
`pp_stamp_write` on success replace the manual
`rm -f`/`> .tmp; mv` pairs. The mode-flag block in `build-dos.sh`
can become `pp_mode_stamp_changed "$BUILD/dos" smoke=$SMOKE_FLAG
metrics=$METRICS_FLAG` (note: generic stamps are named
`<name>.flag`, so keep Free9x's `.smoke-flag` /
`.metrics-default-flag` names via `smoke=` / `metrics-default=` —
byte-compatible with the existing files).

Hints in the refusal messages come from the `HINT` argument, so
`make-boot-image.sh`'s existing "run ./tools/build-dos.sh…"
guidance is preserved verbatim by passing it in.

## Other projects

Declare each artifact group's inputs (`dir:`/`file:`/`glob:`,
including every generator script and dependency archive that can
change the output), stamp on build success, gate at
stage/package/test entry. If your build has flag-dependent outputs
your build system doesn't track, add mode stamps. Keep stamps in
the gitignored build tree; never commit them.
