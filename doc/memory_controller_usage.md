# Layer A memory controller — product usage (P1)

Status: **supported now** (no weight updates).  
Model-side memory (`--mode model`) is **diagnostic/FAIL** on `soup_g`; do not rely on it.

Use the controller modes (`auto`/`exact`) for reliable memory.

## What this is

- External memory buffer: `kokan/memory.tsv` (`key|age|score|text`).
- Surprise/NLL hook: `tools/memory_nll.py` (BPE eval, no training).
- Retrieval + deterministic answer path: `tools/memory_run.py --mode auto|exact`.
- Writes are gated by surprise + reliability (`--reliable` / repeats), not by one surprising token.

## Quick verify (1 CPU)

```bash
taskset -c 1 env NEIRO_NCPU=1 bash tools/memory_gate.sh (удалён) \
  kokan/weights/neiro-nano-1.5-lm-pass/best \
  kokan/ru_v02/ids/merges.txt
```

Expected: `MEMORY_GATE OK` and acceptance `median_retrieval_recall=1.0`, `median_model_recall_with_memory=1.0`.

## Store a fact (reliable)

```bash
taskset -c 1 env NEIRO_NCPU=1 python3 tools/memory_layer_a.py \
  --memory kokan/memory.tsv add \
  --key "код сейфа;;сейф" \
  --text "код доступа к сейфу равен 7429" \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --merges kokan/ru_v02/ids/merges.txt \
  --W 16 --max-wins 1 --threshold 50 --reliable
```

Notes:
- `--reliable` is an explicit reliability signal (or use repeats gate).
- Use aliases in `key` with `;;` for simple paraphrases.

## Ask with memory (recommended)

```bash
taskset -c 1 env NEIRO_NCPU=1 python3 tools/memory_run.py \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --merges kokan/ru_v02/ids/merges.txt \
  --memory kokan/memory.tsv \
  --prompt $'Вопрос: Какой код доступа к сейфу?\nОтвет:' \
  --query "код сейфа" \
  --mode auto --inject qa --topk 1 --steps 8
```

- `--mode auto`: deterministic exact answer when strong memory hit exists; otherwise falls back to model.
- `--mode exact`: always deterministic controller answer (best for factual recall contract).
- `--mode model`: diagnostic only (currently FAIL on soup_g).

## Interactive chat

```bash
taskset -c 1 env NEIRO_NCPU=1 python3 tools/memory_chat.py (удалён) \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --merges kokan/ru_v02/ids/merges.txt \
  --memory kokan/memory.tsv \
  --mode auto --inject qa
```

REPL commands:
- `/remember key = value` (uses NLL surprise gate)
- `/ask вопрос` (uses memory + selected mode)
- `/query ключ` (raw retrieval)
- `/context ключ` / `/list` / `/delete key` / `/mode auto|exact|model|scratchpad`
- `/scratch вопрос` (verified controller: memory lookup + simple math + model fallback)

`/mode scratchpad` makes plain input go through the same verified controller (no weight updates).

## Limits (honest)

- Not “model learned forever”: this is external controller memory.
- Exact/alias key recall is the supported contract; open paraphrase is not guaranteed.
- Model-side memory remains a separate research track (Layer B / new mechanism), guarded by core gates.
