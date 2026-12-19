# M1 external scratchpad/"fantasy" controller (prototype) — 2026-12-08

Scope: tools-only prototype, no training, no weight updates.

## Idea

"Фантазия" as an external, verifiable scratchpad loop (not model weights):

`question -> draft/checks -> verified final`

- Draft/check 1: memory lookup (`memory_layer_a.py` buffer) with keyword/stem fallback.
- Draft/check 2: simple arithmetic evaluator (restricted `eval` on arithmetic expression).
- Draft/check 3: model fallback (`memory_run.py --no-memory --mode model`) when no verified answer.

This gives a controllable "inner draft + verification" path without changing model weights.

## Tool

- `tools/scratchpad_run.py`

Example:

```bash
python3 tools/scratchpad_run.py --question "Сколько будет 15 / 3?" --json
python3 tools/scratchpad_run.py --question "Какой код доступа к сейфу?" --memory kokan/memory.tsv --json
```

## Smoke (controlled)

Local smoke on `/tmp` memory buffer (3 stored facts) + 3 arithmetic questions:

- memory hits: `3/3` (after keyword/stem fallback fix; exact question lookup missed Russian inflection case)
- math checks: `3/3`
- total controlled cases: `6/6` returned expected verified answer (`memory_controller` or `math_controller`)

This is **not** a general benchmark. It only shows the controller mechanism works for supported cases.

## Limits

- Not model-side imagination/reasoning; no weights learned.
- Math supports only simple explicit arithmetic expressions.
- Memory relies on Layer A buffer quality/keys (exact/alias contract); open paraphrase still limited.
- Fallback to model inherits current model weaknesses.

## Verdict

- **Prototype PASS (smoke)** for the external scratchpad mechanism.
- Useful product direction now: controller-first verified answers (memory/math/tool), with model as fallback.
- Does not solve model-side memory or longctx.
