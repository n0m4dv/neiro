# Archive cleanup — 2026-12-09

Scope: move processed artifacts out of the working tree into a dated archive.
No training, no weight promotion. Files were **moved** (`mv`, same filesystem),
not copied, so no extra disk was consumed.

## Archive location

`archives/20261209/` — kept locally and ignored via `.git/info/exclude`
(`/archives/`), so it cannot be committed accidentally.

## Moved (80 items)

- `kokan/runs/*` — all training/eval run directories (P2/B1/B2/M1 evidence runs included).
  `kokan/runs/` itself is kept as an empty working directory for new runs.
- Old weight checkpoints not referenced by `tools/`/`Makefile` and not canonical, e.g.
  `neiro-nano-1.5-book2`, `…-book2-task`, `…-book3*`, `…-longctx`, `…-longctx2`,
  `…-task`/`task2`…`task7`, `neiro-nano-1-all`, `neiro-nano-1-last`,
  `neiro-nano-chat`, `neiro-nano-math`, `neiro-nano-v0.1`/`v0.3`…`v0.10`,
  `neiro-nano-x13`, `neiro-nano-x1-wd1e-3-{900,2700}`.
- Smoke / dated / stale output dirs:
  `kokan/ru_v02_smoke`, `kokan/ru_v02_smoke61440`,
  `kokan/20261116_*`, `kokan/20261117_*`,
  `kokan/arch_v2_smoke*`, `kokan/model.pre_promoted_20261118_102302`,
  `kokan/autonomous*`, `kokan/chat_sessions`.
- Root cleanup: `dubli/`, `Big_Pickle/`, and `tmp/*` (`Itar.rar`,
  `weights_archive.tar.gz`). The empty `tmp/` directory is kept.

## Kept (canon + training inputs + referenced weights)

- Canonical: `kokan/weights/neiro-nano-1/best` (do-not-touch) and
  soup_g baseline `kokan/weights/neiro-nano-1.5-lm-pass/best`.
- Datasets/corpora: `kokan/ru_v02`, `kokan/books`, `kokan/book_stream`,
  `kokan/book_stream_classic`, `kokan/classic_dialogue`, `kokan/mom_stream`,
  loose training mixes, `kokan/arch_v2`.
- Weights still referenced by `tools/`/`Makefile`:
  `neiro-nano`, `neiro-nano-1.5`, `neiro-nano-1.5-book`, `neiro-nano-1.5-book-lm`,
  `neiro-nano-1.5-task-auto`, `neiro-nano-1.5-task-replay300`, `neiro-nano-books`,
  `neiro-nano-code-3900`, `neiro-nano-max`, `neiro-nano-pd`, `neiro-nano-v0.11`,
  `neiro-nano-v0.2`, `neiro-nano-v0.2-ru`, `neiro-nano-x1-wd1e-3-{1800,3600}`,
  `neiro-v2-bpe-d256x4`, plus `progression.txt` / `_g60.txt`.

## Verification

- `kokan/weights/neiro-nano-1.5-lm-pass/best`, `kokan/weights/neiro-nano-1/best`,
  `kokan/ru_v02/ids/merges.txt` all present after the move.
- `kokan/runs/` exists and is empty (ready for the next run).
- No tracked file deletions (`git status --short | grep '^ D'` is empty).
- Size: `kokan/` ≈ 83.8 GB → 62.8 GB; `archives/` ≈ 25.6 GB.

## Restore

```bash
mv archives/20261209/kokan/runs/<name> kokan/runs/
mv archives/20261209/kokan/weights/<name> kokan/weights/
```
