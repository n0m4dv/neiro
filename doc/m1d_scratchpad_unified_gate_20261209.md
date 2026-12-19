# M1d + unified gate v2 (+ scratchpad/fantasy) — 2026-12-09

Scope: no training, no weight updates. Tools/doc only.

## Change

- `tools/scratchpad_eval.py`
  - added case `math_parens` (`(10 - 3) * 2` → `14`).
  - M1d fixed set is now 9 cases (memory 3, math 4, fallback 2).
- `tools/scratchpad_run.py`
  - bugfix in `try_math`: the leading `[\s()]*` in the fullmatch regex consumed the
    opening parenthesis, leaving an unbalanced expression (`(10 - 3) * 2` → eval
    error → model fallback). Both regexes now keep parentheses in the captured group.
- `tools/unified_gate.sh`
  - added stage 5: scratchpad/fantasy controller eval (`scratchpad_eval.py`, no weights).
  - summary table has a `Scratchpad/fantasy controller (M1)` row.
  - `ALL_GREEN` now requires core + longctx + memory-controller + scratchpad PASS.
    Memory-model remains diagnostic (does not block).

## Results (1 CPU, `soup_g`)

Scratchpad eval (M1d):

```bash
taskset -c 1 env NEIRO_NCPU=1 python3 tools/scratchpad_eval.py \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --merges kokan/ru_v02/ids/merges.txt --steps 4 \
  --json-out /tmp/opencode/m1d_scratchpad_eval.json
```

- **PASS 9/9** (`memory 3/3`, `math 4/4`, `fallback behavior 2/2`), rc=0.

Unified gate v2:

```bash
taskset -c 1 env NEIRO_NCPU=1 bash tools/unified_gate.sh \
  kokan/weights/neiro-nano-1.5-lm-pass/best \
  kokan/ru_v02/ids/merges.txt \
  doc/unified_gate_soupg_20261209.md
```

Report: `doc/unified_gate_soupg_20261209.md`.

| Gate | Status |
|---|---|
| 5 core gates | **PASS** (`118/118, 38/38, 214/214, 214/214, 300/300`) |
| Longctx 512/2048/8192 | **FAIL** (KV exact `0/4`) |
| Memory controller (Layer A, auto) | **PASS** (retrieval `1.0`, with_memory `1.0`, without_memory `0.0`) |
| Memory model-side (diagnostic) | **FAIL** |
| Scratchpad/fantasy controller (M1) | **PASS** (`9/9`) |
| Unified (all green) | **FAIL** (blocked by longctx) |

## Notes

- The unified gate is now a single command that reports core + longctx + memory +
  scratchpad/fantasy in one place, honestly (`FAIL` stays `FAIL`).
- Scratchpad is controller-level only; it does not change model weights and does not
  solve longctx or model-side memory.
- No promotion; canonical `ni`/`asm/ni.o`/`kokan/weights/neiro-nano-1/best` untouched.
