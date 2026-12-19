# neiro-product-v1 — двухмодельный продукт (option 2)

*(фаза 95, 2026-12-11. Решение пользователя фаза 94: option 2 — собрать
продукт из ДВУХ верифицированных источников без ретрейна. Principal'ный
путь: ни одна модель не переставляется, обе перемерены заново в день
сборки. Версия `ni` не менялась: 0.7.0.6 «autograd» — язык не трогали.)*

## Что это

Две модели семейства **neiromantik** (бренд-имя продукта; внутренние имена
весов и путей сохранены как есть: `kokan/weights/neiromantik-*`,
`models/neiromantik/`), каждая со своей ролью и своим рантаймом.
Переключение — `tools/neiro_product.sh core|longctx`.

| | **core** | **longctx** |
|---|---|---|
| веса | `kokan/weights/neiromantik-1.5-lm-pass/best` (soup_g) | `kokan/weights/neiromantik-longctx-s1/best` (копия S1/epoch_20) |
| архитектура | 4block-ffn (фактически живой подграф: блок 4 + голова + эмбеддинг — F1, `doc/f1_dead_blocks_resolution_20261210.md`) | 4block-ffn H-цепь (chainfix-трейнер; блоки 1–3 живы как H-цепь) |
| рантайм | `tools/generate_v2_matched.nr` (matched-протокол, токен 10 после BPE — канон с 2026-11-30) | `models/neiromantik/generate_kv_chainfix.nr` (H-цепь, stop_nl=0) |
| умее | dialog/math/enru: rote-пары + LM | native needle-retrieval 512/1024/2048 BPE-токенов |
| не уме | длинный контекст (0/3 — честная граница, продукт её не обещает) | core-задачи (стёрт: 1/118, 0/38, 0/214 — фаза 91) |
| формат промпта | свободный текст | иголка + filler + cue «Ответ:» (как `longctx_eval.py`); свободный чат не обучался |

## Гейты (ПЕРЕМЕРЕНЫ 2026-12-11 в день сборки, не унаследованы)

**core (soup_g), SMT-ядро 1, NEIRO_NCPU=1, `tools/eval_nano1.sh`:**

| гейт | результат |
|---|---|
| dialog 118 | **118/118** |
| math 38 | **38/38** |
| enru LM 214 | **214/214** |
| enru tool 214 | **214/214** |
| mathbench 300 | **300/300** |

Лог: `/tmp/opencode/option2_reverify_soupg.log` (артефакт сессии;
метрики зафиксированы здесь и в `start.md` фаза 95).

**longctx (S1/epoch_20), E-ядро 16, `tools/longctx_eval.py --script generate_kv_chainfix.nr`:**

| дистанция | exact | prefix | ответ |
|---|---|---|---|
| 512 | **1** | 38 | «Привет! Всё хорошо, спасибо. А у тебя?» |
| 1024 | **1** | 38 | полный ответ |
| 2048 | **1** | 38 | полный ответ |

`LONGCTX_GATE PASS distances=512,1024,2048` — на ПРОДУКТОВОЙ копии
(`neiromantik-longctx-s1/best`), не только на run-dir. Лог:
`/tmp/opencode/option2_reverify_s1.{log,tsv}`,
`/tmp/opencode/neiro_product_gates_longctx.tsv`.

## Как запускать

```bash
# core: свободная генерация (greedy, matched-протокол)
tools/neiro_product.sh core "Привет! Как дела?" [steps]

# longctx: промпт в обучающем формате (иголка + filler + «Ответ:»)
tools/neiro_product.sh longctx "$(cat needle.txt)" [steps]

# перемерка гейтов продукта
tools/neiro_product.sh gates core       # полный 5-гейт набор
tools/neiro_product.sh gates longctx    # exact@512/1024/2048 (--gate)
```

Порядок аргументов `./ni` верифицирован по `pair_eval_bpe.py` /
`longctx_eval.py`: `<gen.nr> <model_dir> <prompt> <steps> <temp> <topk>
<topp> <seed> <rep> <rep_window> <stop_nl>`; каноническое декодирование
greedy: temp=0, topk=0, topp=0, seed=-1, rep=0, rep_window=8.
Rаннер `./ni` не перезаписывает и в чужих прогонах не участвует.

## Целостность весов

- soup_g: `SHA256SUMS` в каталоге весов — проверен 2026-12-11 (все ЦЕЛ).
- longctx-s1: `SHA256SUMS` создан при копировании (56 файлов, 67 МБ),
  проверен; `meta.txt` — честные метаданные (источник, роль, вердикты).
- Источник longctx: `kokan/runs/longctx_c2048_s1_v1/epoch_20`
  (PICK=last; вотчер `/tmp/opencode/s1_gate_watch.tsv` — все 20 эпох,
  ep6–20 зелёные подряд).

## Ограничения (честно)

1. Это НЕ одна умная модель: capacity-трейдoff реален (фаза 91) — 4-блочная
   ёмкость разделилась между core и longctx. Один чекпоинт «512+ и 5 core
   гейтов» не достигнут; joint replay (option 1) провалился (фаза 93,
   stop-rule) — тем же не повторять.
2. core-модель на длинном контексте: exact 0/3 (известно с фазы 58/63).
   Для длинного контекста в продукте — только longctx-модель в её формате.
3. longctx-модель не ведёт свободный диалог: обучена на needle-формате.
   Свободный чат + длинный контекст = Слой A (retrieval-контроллер,
   `doc/memory_controller_usage.md`) поверх core-модели — отдельная линия.
4. 8192 не обещано: достигнутый предел — 2048 (линия N7 закрыта фазой 90).

## История решения

- Фаза 91: core-проба chainfix-линии — core стёрт, stop-rule ⇒ ship-кандидат
  FAIL; варианты на утро зафиксированы в
  `doc/n7_native_longctx_roadmap.md` («Варианты на утро»).
- Фаза 93: joint replay (option 1) — FAIL по stop-rule и цели longctx;
  option 1 закрыт.
- Фаза 94: решение пользователя — **option 2** (двухмодельный продукт);
  options 3/4/1' не выбраны.
- Фаза 95 (эта): инвентаризация + перемерка обоих источников + продуктовая
  структура + документация. Оба источника GREEN в день сборки.
