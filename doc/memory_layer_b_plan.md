# Layer B (parametric memory) — план следующего этапа

Дата: 2026-12-07  
Статус: **не запускалось** (только план). Слой A уже работает как внешний контроллер (`auto/exact`).

## Почему не Слой A/model-prompt

Факты (1 CPU, `soup_g`):
- Слой A retrieval: PASS (`1.0`, K=5/8, N=1000, median 3 seed).
- `memory_run.py --mode auto|exact`: PASS (`with_memory=1.0`, `without_memory=0.0`).
- `memory_run.py --mode model` / `memory_model_probe.py`: FAIL (`0/5` для `qa|fact|memory_block`).
- Safe fine-tune `memory_qa_mix_b4wh_lr1e3_v1` (Q\A mix, block4+Wh, `LR_EFF=0.001`, 4 эпохи): core gates сохранены (`118/118, 38/38, 212/214, 214/214, 300/300`), но memory-model probe всё ещё `0/5`.

Вывод: prompt-инъекция и малый LM-fine-tune не дали “модель сама помнит”. Нужен отдельный механизм.

## Ограничения

- Не трогать `ni/asm`, canonical `kokan/weights/neiro-nano-1/best`, версию.
- Не ломать 5 core gates.
- Один явный run за раз, без watcher/autorestart.
- Коммиты только `doc/ docs/ tools/ start.md`.

## Минимальный безопасный дизайн

### B0. Контракт (уже есть)
- Память-факты живут в `kokan/memory.tsv` (Слой A).
- Консолидация в обучающий корпус: `tools/memory_consolidate.py (удалён)` -> `train.txt/val.txt/ids*.nrw`.

### B1. Малый memory-адаптер (предпочтительно)
- База `soup_g` заморожена полностью.
- Добавить только малый модуль (LoRA/adapter/residual) в `tools/`-тренере (новый `.nr`/генератор в `tools/`, не в `ni/asm`).
- Обучать модуль батчами на консолидированных фактах + большой replay (`dialog_core_only`/`tasks_all15`) в `Q\nA` формате.
- Surprise для отбора фактов: NLL (`memory_nll.py`), как в Слое A. Для параметрической памяти — норма градиента адаптера (не базы).

### B2. Guard / gate
PASS только если одновременно:
- memory-model gate: `tools/memory_accept.py --mode model` median recall с памятью > 0 (цель поднять постепенно; стартовый порог согласовать), без памяти = 0.
- 5 core gates без регрессии: `118/118, 38/38, 214/214, 214/214, 300/300` (или не хуже baseline).
- longctx gate не обязателен для этого этапа, но не ломать существующий статус.

### B3. Порядок (один этап за раз)
1. Реализовать adapter-trainer в `tools/` (без обучения) + smoke на 1 CPU.
2. Собрать корпус: `memory_consolidate.py` + replay.
3. Один короткий run (safe LR), сохранить run.meta/log.
4. Оценить memory-model gate + 5 core gates.
5. Записать PASS/FAIL в `doc/` и `start.md`. При FAIL — не промоутить.

## Риск

Главный риск — forgetting при любом обучении LM. Поэтому база заморожена, учится только адаптер, и есть обязательный core-gate guard.
