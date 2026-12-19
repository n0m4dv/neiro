# Longctx P2 (answer-only dist0) — 2026-12-08

Scope: one explicit training run. No promotion. No canonical weight changes.

## Hypothesis

P2 (from roadmap): previous dist0 attempts trained on full prompt and conflicted with format/distribution. Using `NEIRO_NANO_ANSWER_ONLY=1` with a dist0 longctx_eval-format needle corpus + replay, Wh-only, safe LR, may teach dist0 answer without damaging core gates.

## Data / Run

- Data: `kokan/ru_v02/longctx_needle_compat_d0_ans/` (local, not committed)
  - 60x dist0 needle in longctx_eval format (`Привет! Как дела?` + `\n` + empty filler + `\nОтвет:` + answer) + 500 replay lines
  - ids: 7281 train BPE tokens, 34 val
- Run: `kokan/runs/longctx_d0_whonly_ansonly_v1/`
- Base: `kokan/weights/neiro-nano-1.5-lm-pass/best` (`soup_g`)
- Train: `tools/train_v4_long_fast.nr (удалён)`, `TRAIN_ONLY=Wh`, `NEIRO_NANO_ANSWER_ONLY=1`, `LR_EFF=0.001`, `W=128`, epochs=2, P-pool `0,2,4,6,8,10`, `NEIRO_NCPU=6`
- Train log: loss `6535938 -> 5890362` (sentinel scale), `val_loss=nan` (val too small for W windowing), elapsed ~33s

## Eval

- Longctx dist0 (`longctx_eval.py --distances 0 --gate-distances 0 --gate --no-v2`): **FAIL**
  - `exact 0/1`, `prefix 0`, answer garbage (`'имемаривет колиn! he hhe?'`)
- Core gates (`eval_nano1.sh`, 1 CPU): **near-pass / small dialog regression**
  - dialog `116/118` (baseline 118/118)
  - math `38/38`
  - enru_lm `214/214`
  - enru_tool `214/214`
  - mathbench `300/300`

## Verdict

- **FAIL** for P2 goal (dist0 not learned).
- Core mostly preserved but dialog regressed by 2; not promotable.
- Confirms roadmap stop rule: P3/P4 curriculum not started.
- Next stage should not be another blind dist0 fine-tune; move to M1 (external scratchpad/controller, no weight updates) or redesign longctx training mechanism separately.
