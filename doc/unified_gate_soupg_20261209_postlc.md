# Unified gate report (U1)

- date: 2026-12-09T09:54:54+02:00
- checkpoint: `kokan/weights/neiro-nano-1.5-lm-pass/best`
- merges: `kokan/ru_v02/ids/merges.txt`
- runner: `taskset -c 1 env NEIRO_NCPU=1 bash tools/unified_gate.sh ...`
- scope: diagnostic, no training, no weight updates

## Summary

| Gate | Status | Notes |
|---|---|---|
| 5 core gates | **PASS** | dialog/math/enru_lm/enru_tool/mathbench |
| Longctx native 512/2048/8192 | **FAIL** | diagnostic: native KV gate (receptive_field=4096) |
| Longctx controller (retrieval) | **PASS** | no-weight controller: retrieve needle, ask in native dialog format |
| Memory controller (Layer A, auto) | **PASS** | deterministic controller answer contract |
| Memory model-side (diagnostic) | **FAIL (diagnostic)** | expected FAIL on soup_g until Layer B; PASS only if model answers with-memory |
| Scratchpad/fantasy controller (M1) | **PASS** | verified memory/math/model-fallback, no weight updates |
| Unified (all green) | **PASS** | requires core + memory-controller + scratchpad + longctx-controller PASS (native longctx/memory-model diagnostic) |

## Core gates

- dialog: 118/118 (target 118/118)
- math: 38/38 (target 38/38)
- enru_lm: 214/214 (target 214/214)
- enru_tool: 214/214 (target 214/214)
- mathbench: 300/300 (target 300/300)
- eval_nano1.sh rc: 0

```text
NANO1_EVAL model=kokan/weights/neiro-nano-1.5-lm-pass/best merges=kokan/ru_v02/ids/merges.txt
PAIR_EVAL_BPE corpus=dialog.core.txt pairs=118 total=118 offset=0 exact=118
PAIR_EVAL_BPE corpus=mathanalysis.short.txt pairs=38 total=38 offset=0 exact=38
PAIR_EVAL_BPE corpus=enru.core.txt pairs=214 total=214 offset=0 exact=214
PAIR_EVAL_BPE corpus=enru.core.txt pairs=214 total=214 offset=0 exact=214
MATHBENCH accuracy= 1  right= 300  total= 300  seed= 777013  count= 300
NANO1_EVAL DONE
```

## Longctx gate

- rc: 1 (0=PASS)
- distances: 0,512,2048,8192; gate distances: 512,2048,8192; mode: kv only (--no-v2)

```text
LONGCTX distance=    0 gen=kv tokens=   14 t=   0.31s exact=0 prefix= 0 answer='oПривет!'
LONGCTX distance=  512 gen=kv tokens=  523 t=   4.58s exact=0 prefix= 0 answer='w'
LONGCTX distance= 2048 gen=kv tokens= 2058 t=  17.53s exact=0 prefix= 0 answer='и по d.'
LONGCTX distance= 8192 gen=kv tokens= 8192 t=  69.07s exact=0 prefix= 0 answer='.'
```

## Memory controller (Layer A)

- rc: 0 (0=PASS)
- mode: auto, inject: qa, facts=5, distractors=1000, seeds=1,2,3, threshold=50

```text
  "median_retrieval_recall": 1.0,
  "median_model_recall_without_memory": 0.0,
  "median_model_recall_with_memory": 1.0,
MEMORY_ACCEPT_GATE PASS
```

## Memory model-side (diagnostic)

- probe rc: 0
- accept(model) rc: 0
- note: this is diagnostic; controller gate above is the Layer A contract.

```text
PROBE qa: 0/5
PROBE fact: 0/5
PROBE memory_block: 0/5
  "median_retrieval_recall": 1.0,
  "median_model_recall_without_memory": 0.0,
  "median_model_recall_with_memory": 0.0,
```

## Scratchpad/fantasy controller (M1)

- rc: 0 (0=PASS)
- note: external verified controller (memory lookup + simple math + model fallback). No weight updates.

```text
SCRATCHPAD ok=9/9 memory=True math=True fallback=True
```

## Raw logs

- core: /tmp/opencode/unified_gate_20261209_094934_1882926/core_gates.log
- longctx: /tmp/opencode/unified_gate_20261209_094934_1882926/longctx_gate.log
- memory controller: /tmp/opencode/unified_gate_20261209_094934_1882926/memory_controller.log
- memory model: /tmp/opencode/unified_gate_20261209_094934_1882926/memory_model.log
- scratchpad: /tmp/opencode/unified_gate_20261209_094934_1882926/scratchpad_eval.log
- longctx tsv: /tmp/opencode/unified_gate_20261209_094934_1882926/longctx_gate.tsv
