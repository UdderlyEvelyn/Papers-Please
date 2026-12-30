# AGENTS.md — Papers-Please

Build-staleness guard for build → stage pipelines, generalized from
Free9x's `build-fingerprint.sh` + `make-boot-image.sh` refusal block.
Read `README.md` (protocol + quick start) and `docs/DESIGN.md`
(invariants, failure modes) before changing the lib.

## Standing rules

- **The protocol is the product.** Invalidate the stamp up front in
  builders, stamp only after a fully successful build, recompute
  and compare at the gate. Never weaken a check to make a build
  pass — `PP_ALLOW_STALE=1` exists for deliberate partial staging
  and must stay loud (warning lines, never silent).
- **Content hashes, never timestamps.** Fingerprints cover declared
  input *contents*; missing declared inputs are hard errors, not
  silent omissions. Build flags are handled by mode stamps, not by
  the fingerprint.
- **Legacy-hash compatibility is a feature.** The `f9x_*_fingerprint`
  aliases must keep producing byte-identical stamps to Free9x's
  original algorithm (pinned by test) so Free9x can adopt via shim
  with zero behaviour change. Change the hashing only with a
  migration note.
- **Stamps are machine-local.** They live in gitignored build
  trees; never commit them, and prefer relative inputs so stamps
  survive checkout moves.
- **Keep machine-specific absolute paths out of docs** — use
  `<projects-dir>`/`<path-to>` placeholders; layout assumptions
  belong behind env vars.

## Verify

```sh
make check   # bash -n + unit/CLI/legacy-equivalence/demo tests
make demo    # build -> stage -> stale-refused -> rebuild walkthrough
```

Shell only (bash). Commit locally only; `build/` is gitignored.
