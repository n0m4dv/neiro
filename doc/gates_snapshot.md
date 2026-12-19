# Официальные gates: честный снимок

> **Исторический снапшот (аудит 17.12.2026):** часть упомянутых тулзов/путей удалена (cleanup ф.99, коммит bd12faf; переименование neiro-nano→neiromantik) — текст оставлен как есть; актуальные пути — doc/tools_reference.md и neiro_plan/.

`tools/verify_checkpoint.py` → `tools/gates_candidate.verify()` → `tools/eval_nano1.sh`, `NEIRO_NCPU=1`. FAIL фиксируется как FAIL, `ALL_STAGES_DONE` успехом не считается.

**С 2026-11-30 11:14 EET канонический LM-генератор — `tools/generate_v2_matched.nr`.** Он добавляет токен `10` после BPE, повторяя `tools/prep_task_bpe.py`; причина — `doc/generate_mismatch.md`. Старый протокол доступен как `NANO1_LM_GEN=models/neiromantik/generate_v2.nr`. Tool (`generate_v3.nr`) и mathbench не менялись. Изменение сделано по прямому разрешению пользователя; промоушен модели не выполнялся.

## Канонические гейты после смены протокола (2026-11-30 11:13–11:25 EET)

| checkpoint | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---:|---:|---:|---:|---:|---|
| `/tmp/opencode/all118_ckpt/epoch_1000` | **118/118** | 0/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/all38_x2_ckpt/epoch_650` | 0/118 | **34/38** | 0/214 | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/all214_ckpt/epoch_700` | 0/118 | 0/38 | **191/214** | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/allmix_run_ckpt/epoch_150` | 86/118 | 16/38 | 43/214 | 214/214 | 300/300 | **FAIL** |

Сырые логи: `/tmp/opencode/canon_20261130_{all118,all38x2,all214,allmix}.log`. Спот-проверка старого генератора на `all118/epoch_1000`: `dialog=95/118`, `ALL_GATES=FAIL` — лог `/tmp/opencode/canon_20261130_all118_oldgen.log`. Все четыре кандидата остаются **FAIL**: ни один не держит три LM-задачи одновременно.

## Исторические замеры до смены протокола (2026-11-28/29)

| checkpoint | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---:|---:|---:|---:|---:|---|
| `/tmp/opencode/all118_ckpt/epoch_500` | 95/118 | 0/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/all118_ckpt/epoch_1000` | 95/118 | 0/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/all38_ckpt/epoch_700` | 0/118 | 33/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/all214_ckpt/epoch_550` | 0/118 | 0/38 | 133/214 | 214/214 | 300/300 | **FAIL** |
| `/tmp/opencode/all214_ckpt/epoch_700` | 0/118 | 0/38 | 133/214 | 214/214 | 300/300 | **FAIL** |

Тогда же matched-протокол (сейчас ставший каноническим) давал `all118/epoch_1000` dialog **118/118** и `all214/epoch_700` enru LM **191/214**. Enru x2 не запускался: 23 промаха — held-out пары, которые x2 снова не обучал.

## Mixed-прогон 150 эпох (2026-11-29 15:18 EET)

| протокол | dialog | math | enru LM |
|---|---:|---:|---:|
| старый канонический | 69/118 | 16/38 | 32/214 |
| matched / новый канонический | 86/118 | 16/38 | 43/214 |

Tool `214/214` и mathbench `300/300` сохраняются. Общие gates остаются **FAIL**. Пилот — epoch 30, полный прогон — epoch 150; `LR_EFF=0.1` оказался слишком большим и стёр часть dialog-imprint.

## Продолжение mixed при LR 0.1 (2026-12-01 02:52 EET)

Первое продолжение (`/tmp/opencode/allmix_finish_ckpt`, 400 эпох из
`allmix_run/epoch_150`) завершилось 2026-11-30 23:51 EET без ошибок.
Лучший совместный чекпоинт за всё время — `epoch_400`. Полные канонические
gates (matched-генератор; `taskset -c 1`, `NEIRO_NCPU=1`):

| checkpoint | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---:|---:|---:|---:|---:|---|
| `allmix_finish_ckpt/epoch_400` | **117/118** | 30/38 | 160/214 | 214/214 | 300/300 | **FAIL** |

Сырой лог: `/tmp/opencode/verify_finish_ep400.log`. Tool и mathbench
сохранены полностью; не хватает math 8 пар и enru LM 54 пары. Exact-тренд
по эпохам 300→375→400: dialog `118→118→117`, math `27→29→30`,
enru `127→151→160`, то есть math/enru ещё растут. Запущено второе
продолжение из `epoch_400` (400 эпох, тот же `LR_EFF=0.1`) —
`tools/mixed_finish2_chain.sh`; промоушен не выполнялся.

## Второе продолжение: почти полный PASS (2026-12-02 03:20 EET)

`tools/mixed_finish2_chain.sh` завершился 2026-12-01 10:20 EET: 400 эпох из
`allmix_finish_ckpt/epoch_400`, `LR_EFF=0.1`, ошибок 0. Лучший чекпоинт за
всё время — `allmix_finish2_ckpt/epoch_375`. Полные канонические gates
(matched-генератор; `taskset -c 1`, `NEIRO_NCPU=1`):

| checkpoint | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---:|---:|---:|---:|---:|---|
| `allmix_finish2_ckpt/epoch_375` | **118/118** | **38/38** | 211/214 | **214/214** | **300/300** | **FAIL** |

Сырой лог: `/tmp/opencode/verify_finish2_ep375.log`. Четыре из пяти гейтов
замкнуты полностью; не хватает ровно **3 пар enru LM**. Exact-тренд эпох
300→350→375→400: dialog `118→118→118→118`, math `34→37→38→37`,
enru `202→204→211→205`. Enru колеблется ±6, поэтому для полировки запущено
третье продолжение из `epoch_375` при пониженном `LR_EFF=0.03`.
Промоушен не выполнялся.

## ПЕРВЫЙ ПОЛНЫЙ PASS LM-гейтов (2026-12-02 03:55 EET)

`tools/mixed_continue_chain.sh` (база `epoch_375`, `LR_EFF=0.03`) на
`best_epoch=5` дал `enru 213/214`, math 38/38, dialog 118/118. Оставалась
одна пара: «Ряд - сумма бесконечной последовательности.» Аудит данных
показал, что она корректно закодирована в `allmix/ids.nrw` (окно 283), то
есть это недобор оптимизации, а не порча корпуса.

Усреднение весов (`tools/soup_weights.py --alpha 0.5`) двух чекпоинтов
одного бассейна — `finish3_best_snap` (epoch 5 после `epoch_375`) и
`allmix_finish2_ckpt/epoch_375` — дало `/tmp/opencode/soup_fin_d`.
Полные канонические gates (SMT, matched-генератор):

| checkpoint | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---:|---:|---:|---:|---:|---|
| `/tmp/opencode/soup_fin_d` | **118/118** | **38/38** | **214/214** | **214/214** | **300/300** | **PASS** |

Сырой лог: `/tmp/opencode/verify_soup_fin_d.log`.
`ALL_GATES=PASS` — впервые все пять LM-гейтов замкнуты одновременно.
Промоушен **не** выполнялся: нет прямого слова пользователя.

Longctx на этом же чекпоинте (SMT, `--compact --gate --distances
512,2048,8192`): `kv exact=0/3`, `v2 exact=0/1`, **LONGCTX_GATE FAIL**,
`missing=512,2048,8192`; лог `/tmp/opencode/longctx_gate_soup_fin_d.txt`.
Модель не проходила longctx-обучение, поэтому это ожидаемо. Замер сделан
до фикса протокола (см. ниже): новые longctx-замеры используют формат
`needle + filler + " " + "\nОтвет:"`, где пробел гарантирует cue-токен 511.

## Longctx

Лучший сохранённый longctx-чекпоинт — `kokan/weights/neiro-nano-1.5-longctx2/best` (compact-обучение, `best_epoch=7`). Замер 2026-11-30 08:30 EET: `kv exact=0/3` на 512/2048/8192, `missing=512,2048,8192`, `LONGCTX_GATE FAIL`; на полном наборе 0…8192 `kv exact=1/12` (только distance 0), `v2 exact=1/7`. Сырой лог — `/tmp/opencode/final_longctx_gate.txt`, таблица — `/tmp/opencode/final_longctx_gate.tsv`.

Новые E1/E2 из исправленной базы `/tmp/opencode/base_long_mixed_fixed`
(`Pp`/`VPp` `12288×256`) дообучились 2026-11-30: E1 — 10 эпох, W=2176,
`val_loss 17.24 → 6.88`; E2 — 3 эпохи, W=8320, sparse-query, `val_loss 33.24 → 32.81`.
Ошибок размеров матриц нет. Final gate на E2 epoch 3 (SMT, `--compact --gate
--distances 512,2048,8192`): `kv exact=0/3`, `v2 exact=0/1`,
**LONGCTX_GATE FAIL**, `missing=512,2048,8192`; лог
`/tmp/opencode/longctx_gate_e2_ep3.tsv`.

### Аудит протокола longctx (2026-12-02)

Найдены и устранены три расхождения train/eval, из-за которых прежние
E1/E2 не могли выучить gate-пару:

1. `--val-every 10` отправлял пару 0 (`Привет! Как дела?` — ровно needle
   гейта) в val; исправлено `--val-offset 1` (val при `i % 10 == 1`).
2. Filler в train брался со сдвигом `(idx*7919 + d*104729)`, а gate —
   `book_ids[:d]`; добавлен `--eval-window`, кладущий в train окна ровно
   в формате гейта. Проверено: eval-окна лежат в `ids.nrw` побайтово.
3. Если filler кончался на `.`/`,`, BPE склеивал `\n` с предыдущим
   символом, cue-токен 511 исчезал. Теперь перед `\nОтвет:` всегда стоит
   пробел (пары `(32,10)` нет в merges), и `longctx_eval` использует тот
   же формат.

Дополнительно: `PAD_ID=2301` — реальный токен книжного корпуса, поэтому
эвристика «первый PAD» обрезала окна раньше cue; проверка переписана по
хвосту из подряд идущих PAD. После фикса во **всех** окнах ровно один 511.
Отчётный `loss=1.45M` — это asm-sentinel `ln(0)=-1e9` при underflow
softmax, а не расходимость; после фикса первый epoch даёт `loss≈55.6`.

Текущий Stage A (2026-12-02 05:31 EET): `/tmp/opencode/soup_g` → W=2176,
distances 0,8,64,256,512,1024,2048, 203 train / 28 val окон, `LR_EFF=0.05`,
15 эпох, `NEIRO_NANO_CLIP=1.0`, `/tmp/opencode/longctx_A_train.log`.

## Статус цепи

`tools/extend_math_enru.sh`: math x2 до epoch 1000, источник по exact `epoch_650`; enru x2 пропущен; dialog не продлевался. `tools/post_x2_chain.sh` под `flock` завершена 2026-11-29 14:56 EET: mixed pilot → mixed full → longctx E1/E2 (FAIL до первой эпохи). На момент снимка активен только `tools/matched_exact_watch.sh`.

## Промоушен

Модель не промотировалась. Каноническим сделан только генератор инференса — по прямому разрешению пользователя от 2026-11-30. Коммит не создавался; `kokan/`, `README.md`, `ni`, `asm/ni.o` в коммит не брались.
