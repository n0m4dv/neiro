# Memory B1 minimal attempt (Wh-only) + dist0 follow-up — 2026-12-08

Scope: one explicit stage at a time, no promotion, no canonical weight changes.

## Context

- U1 (`doc/unified_gate_soupg_20261208.md`): core PASS, longctx FAIL, Layer A controller PASS, model-side memory FAIL (`0/5`).
- Layer B plan existed (`doc/memory_layer_b_plan.md`) but no adapter trainer and no real consolidated run from `kokan/memory.tsv` (file absent). B0 tool smoke passed (`memory_consolidate.py` builds Q/A corpus from memory rows).

## Stage 1 (B1-minimal, done): Wh-only safe fine-tune on memory QA mix

- Hypothesis: smallest train surface (`TRAIN_ONLY=Wh`) on format-compatible `Q\nA` memory mix might teach model-side memory with minimal core risk.
- Run: `kokan/runs/memory_qa_whonly_lr1e3_v1/`
- Base: `kokan/weights/neiro-nano-1.5-lm-pass/best`
- Data: `kokan/ru_v02/memory_qa_mix/ids.nrw` (format-compatible memory QA + replay), `W=128`, 4 epochs
- Train: `tools/train_v4_long_fast.nr (удалён)`, `TRAIN_ONLY=Wh`, `LR_EFF=0.001`, P-pool `0,2,4,6,8,10`, `NEIRO_NCPU=6`
- Result (posttrain gate, epoch_4):
  - core: `dialog 118/118, math 38/38, enru_lm 211/214, enru_tool 214/214, mathbench 300/300` (**small enru_lm regression** vs 214/214 baseline)
  - memory model probe: `qa/fact/memory_block = 0/5` (**FAIL**, no positive)
  - Layer A controller acceptance: PASS (`retrieval 1.0, with_memory 1.0, without_memory 0.0`)
- Verdict: **no positive** for model-side memory; also not fully core-neutral (enru_lm -3).

## Stage 2 (immediate, because Stage 1 no positive): dist0 longctx needle Wh-only

- Hypothesis: format-compatible longctx-eval dist0 needle (`needle + "\n" + filler + "\nОтвет:" + answer`, dist0) + replay, Wh-only safe LR, might learn dist0 without core collapse.
- Data: `kokan/ru_v02/longctx_needle_compat_d0/` (20 needle repeats + 400 replay lines, 4917 BPE tokens)
- Run: `kokan/runs/longctx_d0_whonly_lr1e3_v1/`
- Train: `tools/train_v4_long_fast.nr (удалён)`, `TRAIN_ONLY=Wh`, `LR_EFF=0.001`, 2 epochs, `W=128`, P-pool `0,2,4,6,8,10`
- Result:
  - longctx dist0 (`tools/longctx_eval.py --distances 0 --gate-distances 0 --gate --no-v2`): **FAIL** (`exact 0/1`, prefix 0)
  - core gates: **PASS** (`118/118, 38/38, 214/214, 214/214, 300/300`)
- Verdict: **no positive** for dist0; core preserved.

## Notes

- `val_loss=nan` in stage 2 because prepared val was too small for W=128 windowing (`val_wins=0`); not used as decision metric.
- No promotion. No canonical weight changes. No `ni/asm`/version changes.
- This does **not** complete Layer B as designed (no real adapter module/trainer; no memory.tsv consolidation run). It only rules out a cheap Wh-only shortcut.
