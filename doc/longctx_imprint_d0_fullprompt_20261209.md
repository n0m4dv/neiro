# Longctx imprint dist0 (full prompt, answer-only) — 2026-12-09

Scope: one explicit training run. No promotion, no canonical weight changes.
Base: `soup_g` (`kokan/weights/neiro-nano-1.5-lm-pass/best`).

## Hypothesis

P2's dist0 corpus contained only `Ответ: <answer>` (no question prefix), so the
model never saw the real eval prompt (`Привет! Как дела?\n\nОтвет:`). Hypothesis:
adding the full prompt prefix at dist0 (answer-only, Wh-only) teaches the
cue→answer mapping without touching the rest of the model.

## Data

- Builder: `tools/prep_longctx_bpe.py --distances 0 --W 128 --eval-window`
  from `models/neiromantik/dialog.core.txt` (non-compact = exact eval format).
- Corpus: `kokan/ru_v02/longctx_imprint_d0_v1/` (107 train windows, 12 val).
- The needle pair is `dialog.core.txt` pair 0 (`Привет! Как дела?`), the exact
  longctx gate pair; it appears in train once per epoch via `--eval-window`.

## Run

- Dir: `kokan/runs/longctx_imprint_d0_fullprompt_v1/`
- `tools/train_v4_long_fast.nr (удалён)`, `TRAIN_ONLY=Wh`, `ANSWER_ONLY=1`,
  `LR_EFF=0.001`, W=128, 3 epochs, P-pool `0,2,4,6,8,10`, `NEIRO_NCPU=6`.
- Loss `5.36e6 → 3.75e6`; val_acc `0.30 → 0.37`; elapsed ~44s.

## Guard result — FAIL

longctx (`--distances 0,4,16,64 --gate-distances 0 --gate --no-v2`):

```
LONGCTX distance=0  exact=0 prefix=0 answer='имемаривет?'
LONGCTX distance=4  exact=0 prefix=1 answer='ППривет!'
LONGCTX distance=16 exact=0 prefix=0 answer='Спращайся'
LONGCTX distance=64 exact=0 prefix=0 answer='и пониt.'
LONGCTX_GATE FAIL distances=0 missing=0
```

core gates (`eval_nano1.sh`, 1 CPU):

| gate | result | baseline |
|---|---|---|
| dialog | **61/118** | 118/118 |
| math | 37/38 | 38/38 |
| enru_lm | 213/214 | 214/214 |
| enru_tool | 214/214 | 214/214 |
| mathbench | 300/300 | 300/300 |

## Verdict

- **FAIL** on both target and guard. Core dialog collapse = not promotable.
- Finding: answer-only training on the cue format (`Q\n\nОтвет:\nA`) shifts the
  output head away from the plain core-dialog format (`Q` → answer). The two
  formats conflict; training one alone breaks the other.
- Next mechanism (evidence-driven): **joint multi-format** training —
  cue-format needle windows **and** plain core replay in the same full-token
  loss (not answer-only), so the head keeps both formats. Guard unchanged.
