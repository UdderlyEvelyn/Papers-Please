# Design: the stamp/check protocol

Generalized from Free9x's `tools/build-fingerprint.sh`, the stamp
writes in `tools/build-dos.sh` / `tools/build-compat.sh`, the mode
flags in `build-dos.sh`, and the refusal block in
`tools/make-boot-image.sh`. The mechanism is preserved exactly;
what changed is that the input sets are declared by the caller
instead of being two hardcoded Free9x functions (those survive as
`f9x_compat_fingerprint` / `f9x_dos_fingerprint` aliases producing
byte-identical hashes — pinned by a test against the original
algorithm).

## Free9x → Papers-Please mapping

| Free9x mechanism | Papers-Please |
|---|---|
| `_f9x_hash_file_list` (sort -z, sha256sum lines, hash again) | `_pp_hash_file_list` — identical algorithm |
| `f9x_compat_fingerprint ROOT HXRT HXGUI` (fixed dirs/glob/files) | `pp_fingerprint ROOT dir:src/compat … file:$HXRT_ZIP` + `f9x_compat_fingerprint` alias (same set, same hash) |
| `f9x_dos_fingerprint ROOT` | `pp_fingerprint ROOT dir:src/platform/dos …` + alias |
| Builder: `rm -f stamp` up front, `fn > stamp.tmp; mv` on success | `pp_stamp_invalidate` / `pp_stamp_write` (tmp suffix now `.$$` so parallel builders can't collide on the temp name) |
| Stager: recompute both, compare, accumulate `f9x_stale`, exit 1 with hints | `pp_gate_begin` / `pp_check LABEL STAMP ROOT HINT [ARTIFACT...] -- ITEM...` / `pp_gate_end` |
| `F9X_ALLOW_STALE=1` downgrades errors to warnings | `PP_ALLOW_STALE=1` (legacy name honoured; `=0` refuses) |
| Mode flags `.smoke-flag` / `.metrics-default-flag` discarding stale objects on flip | `pp_mode_stamp_changed DIR NAME=VALUE...` |

## Invariants

1. **Invalidate before building.** The stamp is deleted at build
   start and rewritten only after *every* artifact linked/copied
   successfully. A killed build therefore fails the gate instead of
   passing with yesterday's artifacts.
2. **Content, never timestamps.** The fingerprint is a hash over
   input file contents (plus their paths as given). Editing,
   adding, or removing any declared input after the build flips
   the verdict; touching files without content change does not.
3. **Declared inputs are exact.** The caller lists every input
   that can affect the artifacts (sources, generators, build
   scripts, dependency archives). A missing declared input is a
   hard error, not a silent omission — renaming a directory must
   not quietly produce a valid-looking stamp. Build *flags* are
   deliberately not fingerprinted (mode stamps handle flag flips
   by discarding objects; see Free9x's DEV/SMOKE handling).
4. **Atomic stamp publication.** Temp file in the same directory +
   rename. A concurrent gate never reads a half-written stamp.
5. **Artifacts are checked too.** A fresh stamp with a deleted
   artifact still refuses (`[ARTIFACT...]` in `pp_check`).
6. **Stamps are machine-local.** Hashes cover paths as given, so
   prefer relative inputs; stamps live in the (gitignored) build
   tree and are never shipped.

## Failure modes

- **Builder killed mid-build:** stamp was invalidated up front →
  gate refuses. Safe direction.
- **Builder killed after linking, before stamping:** same — refuse,
  rebuild. (The stamp write is the *last* step by design.)
- **Source edited after build:** fingerprint mismatch → refuse,
  hint names the rebuild command.
- **Artifact deleted after build:** artifact existence check →
  refuse.
- **`PP_ALLOW_STALE=1`:** prints `warning:` lines and passes;
  intended for deliberately partial/experimental staging, and it
  is loud in the log so it cannot pass silently.
- **Parallel builders, same stamp:** both compute the same
  fingerprint from the same inputs; temp names are per-PID, last
  rename wins with an equivalent stamp. Builders producing
  *different* artifact sets must use different stamps (that's what
  the labeled groups are for).
- **Checkout moved:** relative inputs keep stamps valid; absolute
  `file:` inputs (outside-tree archives) bake their path into the
  hash and will mismatch after a move → rebuild restamps. Safe
  direction again.

## Scope

This is a *build → stage* integrity check for one machine/worktree.
It is not binary reproducibility, not signing/provenance for
distribution, and not a cache key (though the fingerprint is a
usable cache key if you want one). It does not verify the artifacts
are *correct* — only that they were built, successfully and
completely, from the sources currently on disk.
