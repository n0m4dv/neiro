# Memory Layer A (external buffer) — статус

> **Исторический снапшот (аудит 17.12.2026):** часть упомянутых тулзов/путей удалена (cleanup ф.99, коммит bd12faf; переименование neiro-nano→neiromantik) — текст оставлен как есть; актуальные пути — doc/tools_reference.md и neiro_plan/.

Дата: 2026-12-07  
Модель для проверок: `kokan/weights/neiro-nano-1.5-lm-pass/best` (`soup_g`, 5 core gates PASS).  
Веса модели не менялись.

## Цель

Проверяемая долговременная память без catastrophic forgetting: внешний буфер фактов + контроллер.
Слой B (параметрическая память/адаптер, база заморожена) — отдельно и позже.

## Реализация (tools)

- `tools/memory_nll.py` — surprise/NLL текста через существующий `models/neiromantik/eval_v3.nr` (BPE, без обучения).
- `tools/memory_layer_a.py` — буфер `kokan/memory.tsv` (`key|age|score|text`).
  - запись: только при `surprise > threshold` и `--reliable` (или repeats>=min)
  - alias-ключи: `key;;alias`
  - вытеснение: `важность(score) * exp(-decay*age)` (при равенстве старше)
  - команды: `add/query/context/stats/compact`
- `tools/memory_run.py` — retrieval + ответ.
  - `--mode exact` — детерминированный ответ из памяти (контракт Слоя A)
  - `--mode model` — инъекция контекста в prompt и генерация `generate_v2.nr`
  - `--mode auto` — exact при сильном hit, иначе model
  - `--inject qa|fact|memory_block`
- `tools/memory_chat.py` — REPL (`/remember`, `/ask`, `/query`, `/context`, `/mode`, `/inject`).
- `tools/memory_probe.py` — протокол буфера (старение/дистракторы, median 3 seed).
- `tools/memory_accept.py` — приёмка retrieval + ответ с/без памяти.
- `tools/memory_model_probe.py` — диагностика форматов инъекции для model-mode.
- `tools/memory_consolidate.py` — подготовка Слоя B: экспорт memory.tsv в `Q\nA` корпус (опц. NRW1 ids). Без обучения.

## Команды

```bash
# записать факт (NLL surprise от neiro)
taskset -c 1 env NEIRO_NCPU=1 python3 tools/memory_layer_a.py --memory kokan/memory.tsv \
  add --key "код сейфа;;сейф" --text "код доступа к сейфу равен 7429" \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best --merges kokan/ru_v02/ids/merges.txt \
  --W 16 --max-wins 1 --threshold 50 --reliable

# ответ контроллера (надёжный)
taskset -c 1 env NEIRO_NCPU=1 python3 tools/memory_run.py \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --prompt $'Вопрос: Какой код доступа к сейфу?\nОтвет:' \
  --query "код сейфа" --memory kokan/memory.tsv --mode auto

# интерактивно
taskset -c 1 env NEIRO_NCPU=1 python3 tools/memory_chat.py \
  --model-dir kokan/weights/neiro-nano-1.5-lm-pass/best \
  --merges kokan/ru_v02/ids/merges.txt --memory kokan/memory.tsv --mode auto
```

## Результаты (честно)

### Буфер/поиск (Layer A contract)
- `memory_probe.py` (K=8, N=1000, seeds=1,2,3): exact/alias recall median = **1.0 / 1.0**, without memory = 0.0.
- `memory_accept.py --mode exact` (K=5, N=1000, seeds=1,2,3, threshold=50): retrieval **1.0**, with_memory **1.0**, without_memory **0.0**.
- `memory_accept.py --mode auto` (те же условия): retrieval **1.0**, with_memory **1.0**, without_memory **0.0**.

### Модель сама отвечает по памяти (model-mode) — FAIL
- `memory_accept.py --mode model`: retrieval **1.0**, но ответ модели with_memory **0.0**.
- `memory_model_probe.py` (5 фактов): `qa=0/5`, `fact=0/5`, `memory_block=0/5`.

Вывод: буфер работает; `soup_g` не использует injected context надёжно.

### Safe fine-tune попытка (1 run) — core сохранён, память не выучилась
- Корпус: `kokan/ru_v02/memory_qa_mix` (Q\A, 15 фактов ×4 + dialog core/replay, 1300 строк / 37774 BPE).
- Run: `kokan/runs/memory_qa_mix_b4wh_lr1e3_v1/` от `soup_g`, fast trainer, `TRAIN_ONLY=Wh,Wq_4,Wk_4,Wv_4,Wo_4,Wf4a,Wf4b`, `LR_EFF=0.001`, 4 эпохи, W=128.
- Core gates (epoch_4): **118/118, 38/38, 212/214, 214/214, 300/300**.
- Memory model probe (epoch_4): **0/5** на `qa|fact|memory_block`.

Вывод: деградации core нет, но модель факты не усвоила. Промоушена нет.

## Ограничение / следующий шаг

- Для реальной пользы сейчас использовать `--mode auto|exact` (контроллер Слой A).
- Для “модель сама помнит” нужен отдельный механизм (Слой B: малый адаптер/модуль памяти при замороженной базе, batch-дистилляция из `memory_consolidate.py`, guard на 5 core gates). Не full fine-tune.
