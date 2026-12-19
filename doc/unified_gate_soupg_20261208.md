# Unified gate report (U1)

- date: 2026-12-08T05:37:15+02:00
- checkpoint: `kokan/weights/neiro-nano-1.5-lm-pass/best` (`soup_g`)
- merges: `kokan/ru_v02/ids/merges.txt`
- runner: `taskset -c 1 env NEIRO_NCPU=1 bash tools/unified_gate.sh ...`
- scope: diagnostic, no training, no weight updates, no promotion

## Summary

| Gate | Status | Notes |
|---|---|---|
| 5 core gates | **PASS** | dialog/math/enru_lm/enru_tool/mathbench |
| Longctx 512/2048/8192 | **FAIL** | KV gate via `longctx_eval.py --no-v2` |
| Memory controller (Layer A, auto) | **PASS** | deterministic controller answer contract |
| Memory model-side (diagnostic) | **FAIL (diagnostic)** | expected on soup_g until Layer B; model does not use injected memory |
| Unified (all green) | **FAIL** | requires all 4 above PASS |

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
- distances: 0,512,2048,8192; gate distances: 512,2048,8192; mode: kv only (`--no-v2`)

```text
LONGCTX distance=    0 gen=kv tokens=   14 t=   0.32s exact=0 prefix= 0 answer='имемаривет солнечно и тСжуse t learine?'
LONGCTX distance=  512 gen=kv tokens=  525 t=   4.61s exact=0 prefix= 0 answer='и по d.'
LONGCTX distance= 2048 gen=kv tokens= 2061 t=  17.62s exact=0 prefix= 0 answer='и по d.'
LONGCTX distance= 8192 gen=kv tokens= 8205 t=  69.11s exact=0 prefix= 0 answer='и по d.'
LONGCTX_GATE FAIL distances=512,2048,8192 missing=512,2048,8192
```

## Memory controller (Layer A)

- rc: 0 (0=PASS)
- mode: `auto`, inject: `qa`, facts=5, distractors=1000, seeds=1,2,3, threshold=50

```text
  "median_retrieval_recall": 1.0,
  "median_model_recall_without_memory": 0.0,
  "median_model_recall_with_memory": 1.0,
MEMORY_ACCEPT_GATE PASS
```

## Memory model-side (diagnostic)

- probe rc: 0 (ran)
- accept(model) rc: 0 (ran; no threshold pass criteria used)
- result: FAIL as memory-model capability (expected on soup_g)

```text
PROBE qa: 0/5
PROBE fact: 0/5
PROBE memory_block: 0/5
  "median_retrieval_recall": 1.0,
  "median_model_recall_without_memory": 0.0,
  "median_model_recall_with_memory": 0.0,
```

## Interpretation / next

- Unified gate is **not green**: core and Layer A controller are green, but longctx and model-side memory are red.
- This confirms the current blocker split: longctx needs a safe 512+core training path; model-side memory needs Layer B (frozen base + small adapter/module), not prompt injection.
- No promotion. No weights changed.
- Raw logs were produced under `/tmp/opencode/unified_gate_20261208_053209_4604/` during this run.
