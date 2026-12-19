# M1c memory_chat scratchpad integration — 2026-12-08

Scope: no training, no weight updates. Tools/doc integration only.

## Change

- `tools/memory_chat.py (удалён)`
  - added mode `scratchpad` (`/mode scratchpad`)
  - added `/scratch <question>` command
  - plain input in `scratchpad` mode routes to `tools/scratchpad_run.py` (verified trace)
- `doc/memory_controller_usage.md` updated with scratchpad usage.

## Smoke

Commands:

```bash
python3 tools/memory_chat.py (удалён) --memory /tmp/opencode/m1_eval.tsv --mode scratchpad --once "Какой пароль от ноутбука?"
python3 tools/memory_chat.py (удалён) --memory /tmp/opencode/m1_eval.tsv --mode auto --once "/scratch Сколько будет 2+2?"
python3 tools/memory_chat.py (удалён) --memory /tmp/opencode/m1_eval.tsv --mode scratchpad --once "Сколько будет 15 / 3?"
```

Observed:
- memory question -> `SOURCE: memory_controller`, `FINAL: river-77` (PASS)
- `/scratch` math -> `SOURCE: math_controller`, `FINAL: 4` (PASS)
- scratchpad mode math -> `SOURCE: math_controller`, `FINAL: 5` (PASS)

## Notes

- This is controller integration, not model-side reasoning.
- Fallback behavior remains model-dependent for unsupported/unverified cases.
- No core gates rerun needed (no weight changes); M1b harness remained PASS (8/8).
