# ТЗ: рабочая модель Neiromantik (2026-12-13)

## 1. Цель и определение «рабочей модели»

Рабочая модель = веса, проходящие **весь гейт-матрикс зелёным** с честными
замерами (культура «красивый лог без метрик не считается»):

| Гейт | Эталон (источник: unified_gate_soupg_20261209_postlc.md) |
|---|---|
| dialog | 118/118 |
| math | 38/38 |
| enru_lm | 214/214 |
| enru_tool | 214/214 (ветка v3 — инвентарная; capability-сигнал только LM-ветка) |
| mathbench | 300/300 |
| longctx controller (Layer A + scratchpad) | PASS (без весов: retrieval-контракт) |
| longctx native 512/1024/2048 | diagnostic-FAIL допустим (receptive_field=4096); нативный 8192 для 4k-модели НЕ цель (start.md, фаза про longctx-контроллер) |
| manifest | format=neiro-nano-frozen-1, SHA256SUMS |

Эталонные цифры уже достигнуты линейкой `neiro-nano-1.5-lm-pass/best`
(= soupg): dialog 118/118, math 38/38, enru_lm 214/214, enru_tool 214/214,
mathbench 300/300, Unified PASS. Задача — довести unified-линию (J1e и далее)
до тех же цифр, не потеряв controller-слой.

## 2. Текущий замер (J1e, unified_j1e_v1, 2026-12-13 00:40)

Прогон PID 2876522, эпоха 9/20, ~11ч. Core-гейты (tools/j1_core_watch.tsv (удалён),
SMT core 1, chainfix-matched генератор):

| epoch | dialog | math | enru_lm | enru_tool | mathbench |
|---|---|---|---|---|---|
| 1 | 5 | 21 | 192 | 214 | 300 |
| 5 | 11 | 21 | 214 | 214 | 300 |
| 8 | 22 | 21 | 211 | 214 | 300 |
| 9 | 25 | 23 | 210 | 214 | 300 |
| **эталон** | **118** | **38** | **214** | **214** | **300** |

Longctx native (j1e_gate_watch.tsv): exact=0 на 512/1024/2048 все эпохи;
prefix 0-2 на 512. Val_loss: 3.718M (ep7) → 3.702M (ep9), падает.
Train loss: 222k→185k→158k→111k (ep8 win1000), ep9 win400: 277k (шум окна).

## 3. Анализ результатов (честно)

1. **dialog 25/118 — главный разрыв (Δ93).** Растёт монотонно ~+3/эпоху:
   subset dialog в unified-миксе недообучен, не застрял. Гипотеза H1: малая
   доля dialog-пар в миксе J1e относительно рецепта lm-pass-линейки.
2. **math 23/38 (Δ15)** — растёт медленно (+1..2/эпоху); та же H1 или
   дефицит mathanalysis-доли.
3. **enru_lm 210/214 (Δ4)** — плато 210-214; нужны error-dump (какие 4 пары)
   и точечная дозаказка данных, а не общая эпоха.
4. **enru_tool 214/214** — инвентарная строка (ветка v3, детерминированная);
   capability-сигнал не несёт. Реальный тест enru — LM-ветка (dialog-стиль).
5. **longctx native = 0** — ожидаемо и НЕ является целью для 4k-модели:
   эталонный PASS даёт controller (Layer A retrieval + scratchpad), port
   контроллера на веса J1e — обязательная часть «рабочей модели».
6. **mathbench 300/300** — не зависит от весов, инвентарно зелёный.

## 4. Стратегия догона до эталона

1. **Диагностика ошибок (инструмент T1, этот ТЗ):** gate_matrix.sh прогоняет
   весь матрикс на весах и печатает delta к эталону + rc; error-dump пар
   (dialog/math/enru) — какие именно пары падают, для точечной дозаказки.
2. **H1 (доли микса):** замерить token-share subset'ов dialog/math в миксе
   J1e (meta/manifest корпуса) против рецепта lm-pass; при отставании —
   поднять долю в J2-миксе ИЛИ добить отдельной finetune-стадией на
   dialog+math поверх unified-весов (честно: отдельный прогон + gates).
3. **Эпохи/LR:** dialog растёт +3/эпоху — при фиксированном миксе дать
   больше эпох (финиш J1e ~03:30 13.12 → замер финала; если dialog < ~60 —
   H1 подтверждена, стадия дозаказки обязательна).
4. **enru_lm Δ4:** error-dump → 4 пары → дозаказка/фикс данных, не эпоха.
5. **Controller-порт:** перенести Layer A (auto-memory) + scratchpad-
   контроллер с soupg на финальные веса J1; гейт controller PASS — критерий
   «рабочей». Model-side Layer B (ответ с памятью весами) — research-трек,
   не блокирует ship.
6. **Stop-rule:** любой core-регресс между чекпоинтами = FAIL, откат к
   предыдущему best; вслепую эпохи не повторять.

## 5. Новый инструмент T1: tools/gate_matrix.sh

- Вход: каталог весов + tag.
- Шаги: eval_nano1.sh (core-матрикс) + longctx 512/1024 chainfix-генератором;
  парсит вывод в TSV; delta к эталонной таблице (§1); список упавших пар
  (dialog/math/enru) в файл; rc=0 только если все эталоны зелёные.
- Окружение: taskset -c 1, NEIRO_NCPU=1 (SMT; P-пул не трогает).
- Выход: /tmp/opencode/gate_matrix_<tag>.{tsv,md,errors.txt} + rc.

## 6. Запуск на тестирование

- Сейчас: матрикс на kokan/runs/unified_j1e_v1/best (эпоха 9) — SMT, фон,
  лог /tmp/opencode/gate_matrix_best.log.
- После финиша J1e (~03:30): матрикс на финальном best + controller-гейт.
- Решение по H1/стадии дозаказки — по цифрам финального матрикса.

## 7. Критерии приёмки «рабочей модели»

1. gate_matrix rc=0 на финальных весах (dialog 118, math 38, enru_lm 214,
   mathbench 300; enru_tool инвентарь отдельно).
2. Controller-гейт PASS на тех же весах (retrieval + scratchpad контракт).
3. Manifest frozen-1 + SHA256SUMS; коммит только sources/docs/tests.
4. Все утверждения — с ссылкой на TSV/лог замера (no beautiful logs).