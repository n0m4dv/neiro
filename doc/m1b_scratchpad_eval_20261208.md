# M1b scratchpad eval harness — 2026-12-08

Scope: no training, no weight updates. Controlled smoke eval for `tools/scratchpad_run.py`.

## Command

```bash
taskset -c 1 env NEIRO_NCPU=1 python3 tools/scratchpad_eval.py \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --merges kokan/ru_v02/ids/merges.txt \
  --steps 4 --json-out /tmp/opencode/m1b_scratchpad_eval.json
```

## Result

- **PASS**: `ok=8/8`, `passed=true`
- `memory_ok=true` (3/3: exact key, stem/keyword question, password)
- `math_ok=true` (3/3: add/div/mul-words)
- `fallback_behavior_ok=true` (2/2: source=`model`, non-empty output when no verified memory/math answer)

## Cases

| Case | Expected source | Expected final | Got | Status |
|---|---|---|---|---|
| memory_exact_key (`код сейфа`) | memory_controller | 7429 | 7429 | PASS |
| memory_question_stem (`В каком городе родилась Анна?`) | memory_controller | Рига | Рига | PASS |
| memory_password (`Какой пароль от ноутбука?`) | memory_controller | river-77 | river-77 | PASS |
| math_add (`2+2`) | math_controller | 4 | 4 | PASS |
| math_div (`15 / 3`) | math_controller | 5 | 5 | PASS |
| math_mul_words (`7 умножить на 8`) | math_controller | 56 | 56 | PASS |
| fallback_greeting (`Привет! Как дела?`) | model | non-empty | non-empty model output | PASS |
| fallback_unknown (`Кто такой неизвестный персонаж Зорбл?`) | model | non-empty | non-empty model output | PASS |

## Notes / honesty

- Controlled smoke only; **not** a general reasoning benchmark.
- Fallback cases validate routing/behavior (falls back to model) but **not** answer quality.
- This does not change model weights and does not solve longctx/model-side memory.
