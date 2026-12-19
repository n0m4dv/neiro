# Longctx joint multi-format (cue + plain, full-token) — 2026-12-09

Scope: one explicit training run. No promotion, no canonical weight changes.
Base: `soup_g` (`kokan/weights/neiro-nano-1.5-lm-pass/best`).

## Hypothesis

The previous imprint run failed because cue-format training alone shifted the
output head away from plain core-dialog. Joint training — cue needle windows
**and** plain core replay in one full-token loss — should teach the cue→answer
mapping while keeping the plain format.

## Data

- Builder: `tools/build_longctx_joint_corpus.py (удалён)` (new).
- Corpus: `kokan/ru_v02/longctx_joint_d0_v1/`
  - 400 train windows (100 cue-needle windows, interleaved every 4th) + plain
    replay from `dialog.core.txt`, `enru.core.txt`, `mathanalysis.short.txt`.
  - 30 val windows. W=128.

## Run

- Dir: `kokan/runs/longctx_joint_d0_v1/`
- `tools/train_v4_long_fast.nr (удалён)`, `TRAIN_ONLY=Wh`, **full-token** (answer-only off),
  `LR_EFF=0.001`, W=128, 4 epochs, P-pool `0,2,4,6,8,10`, `NEIRO_NCPU=6`.
- Loss `9.69e6 → 6.09e6`; val_acc `0.137 → 0.167`; elapsed ~340s.

## Guard result — FAIL

longctx (`--distances 0,4,16,64 --gate-distances 0 --gate --no-v2`):

```
LONGCTX distance=0  exact=0 prefix=0 answer='имемаСкажи СеПривет!'
LONGCTX distance=4  exact=0 prefix=0 answer=', в них'
LONGCTX distance=16 exact=0 prefix=0 answer='Спращайся'
LONGCTX distance=64 exact=0 prefix=0 answer='и пониt.'
LONGCTX_GATE FAIL distances=0 missing=0
```

core gates (`eval_nano1.sh`, 1 CPU):

| gate | result | baseline |
|---|---|---|
| dialog | **65/118** | 118/118 |
| math | **18/38** | 38/38 |
| enru_lm | **13/214** | 214/214 |
| enru_tool | 214/214 | 214/214 |
| mathbench | 300/300 | 300/300 |

## Verdict

- **FAIL** on target and guard; severe core collapse. Not promotable.
- Fine-tuning `Wh` on longctx-format data (answer-only or joint full-token)
  is destructive to the output head. Another Wh fine-tune is not justified.

## Architectural finding (important)

- This model's `receptive_field = 4096` (see `tools/longctx_eval.py`); the
  release gate requires **8192**. Native 8192 is **architecturally impossible**
  without an architecture/KV change — no amount of fine-tuning fixes it.
- Therefore the gate conflates two things: exact-answer format learning (dist0)
  and >4k retrieval (8192). The latter needs external retrieval/KV, not SGD on
  the nano weights.

## Recommendation

- Stop longctx weight fine-tunes on `soup_g`.
- Product path: external retrieval/KV longctx controller (no training), analogous
  to the Layer A memory controller. Keep model-native longctx as a diagnostic
  FAIL with the 4096 limit documented.
- Any gate-contract change (model-native 8192 → retrieval controller) must be an
  explicit user decision, not silently moved.
