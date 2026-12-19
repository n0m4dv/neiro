# Memory B2 minimal LoRA(Wh) attempt — 2026-12-08

Scope: one explicit run, no promotion, no canonical weight changes.

## Why

After B1 Wh-only full fine-tune showed no model-side memory gain (`0/5`) and slight core regression, tested a smaller mechanism: Wh LoRA adapter with frozen base.

## Implementation (tools only)

- New trainer: `tools/train_v4_memory_lora_wh.nr (удалён)` (based on `train_v4_long_fast.nr`).
- Mechanism: `Wh_eff = Wh + lora_scale * (transpose(loraA) @ loraB)`, `lora_r=8`, `lora_scale=0.01`.
- `NEIRO_NANO_LORA_ONLY=1` zeros gradients for all base weights and updates only `loraA/loraB`.
- Checkpoint saves merged `Wh` (for existing `generate_v2.nr` compatibility) plus `Wh_base.nrw`, `loraA.nrw`, `loraB.nrw`.
- Smoke: 1-epoch tiny run completed (`/tmp` smoke), trainer executes.

## Run

- Run dir: `kokan/runs/memory_qa_lora_wh_lr1e3_v1/`
- Base: `kokan/weights/neiro-nano-1.5-lm-pass/best` (`soup_g`)
- Data: `kokan/ru_v02/memory_qa_mix/ids.nrw` + `ids_val.nrw` (format-compatible memory QA + replay)
- Config: `NEIRO_NANO_LORA_ONLY=1`, `LR_EFF=0.001`, `W=128`, epochs=2, P-pool `0,2,4,6,8,10`, `NEIRO_NCPU=6`
- Train result: epoch2 `loss=381500.003776`, `val_loss=5208444.531560` (sentinel/inf ppl), elapsed ~75s

## Eval (1 CPU)

- Posttrain gate (`tools/memory_posttrain_gate.sh (удалён)`, epoch_2):
  - core: `dialog 45/118, math 22/38, enru_lm 154/214, enru_tool 214/214, mathbench 300/300` (**FAIL, severe core collapse**)
  - memory model probe: `qa/fact/memory_block = 0/5` (**FAIL**, no positive)
  - Layer A controller acceptance (`auto`): PASS (`retrieval 1.0`, `with_memory 1.0`, `without_memory 0.0`)

## Verdict

- **Negative.** This Wh-LoRA setup did not teach model-side memory and catastrophically damaged core gates.
- Not promotable. Do not use as next direction without redesign.
- Evidence suggests the problem is not just "too many params trained"; the training signal/target/objective is mismatched for this tiny model. Next work should reconsider mechanism/objective (e.g. external-controller memory product path, or a different adapter target with strict guard), not just another blind fine-tune.
