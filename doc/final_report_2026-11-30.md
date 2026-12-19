# Финальный отчёт 2026-11-30

> **Исторический снапшот (аудит 17.12.2026):** часть упомянутых тулзов/путей удалена (cleanup ф.99, коммит bd12faf; переименование neiro-nano→neiromantik) — текст оставлен как есть; актуальные пути — doc/tools_reference.md и neiro_plan/.

Проверка перед возвращением пользователя: **2026-11-30 08:01–08:30 EET**, только SMT (`taskset -c 1`, `NEIRO_NCPU=1`). Ничего не запускалось и не останавливалось вручную; промоушен **не выполнялся**.

## Что запускалось

- `tools/verify_checkpoint.py` — официальные gates.
- `tools/verify_matched.py` — тот же набор, но LM-ветка через `tools/generate_v2_matched.nr` (`doc/generate_mismatch.md`); tool и mathbench остаются каноническими.
- `tools/longctx_eval.py MODEL --compact --gate --gate-distances 512,2048,8192`.

Модели: `all118/epoch_1000`, `all38_x2/epoch_650`, `allmix_run/epoch_150`. Longctx: лучший сохранённый longctx-чекпоинт `kokan/weights/neiro-nano-1.5-longctx2/best`.

## Финальные замеры

| checkpoint | режим | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---|---:|---:|---:|---:|---:|---|
| `all118/epoch_1000` | канонический | 95/118 | 0/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `all118/epoch_1000` | matched | **118/118** | 0/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `all38_x2/epoch_650` | канонический | 0/118 | **34/38** | 0/214 | 214/214 | 300/300 | **FAIL** |
| `all38_x2/epoch_650` | matched | 0/118 | **34/38** | 0/214 | 214/214 | 300/300 | **FAIL** |
| `allmix_run/epoch_150` | канонический | 69/118 | 16/38 | 32/214 | 214/214 | 300/300 | **FAIL** |
| `allmix_run/epoch_150` | matched | 86/118 | 16/38 | 43/214 | 214/214 | 300/300 | **FAIL** |

`ALL_GATES=FAIL` и `MATCHED_ALL_GATES=FAIL` фиксируются как FAIL; `ALL_STAGES_DONE` успехом не считается.

Longctx, `--compact`, `512,2048,8192`: `kv exact=0/3`, `missing=512,2048,8192`, `LONGCTX_GATE FAIL`. На полном наборе расстояний 0…8192: `kv exact=1/12` (только distance 0), `v2 exact=1/7`. Ответы на 512/2048 — `До вместе.`, на 6144/8192 — `Пере.`.

## Что зелёное

- `enru tool` — **214/214** на всех трёх проверенных чекпоинтах.
- `mathbench` — **300/300** на всех трёх проверенных чекпоинтах.
- `dialog` в matched-протоколе — **118/118** на `all118/epoch_1000` (канонический генератор даёт 95/118).
- `math` — **34/38** на `all38_x2/epoch_650` в обоих протоколах; 34 обучающие пары верны, 4 held-out пары не выучены.
- `enru LM` в matched-протоколе — **191/214** на `all214/epoch_700` (более ранний замер 2026-11-29; x2 не запускался, 23 промаха — held-out пары).

## Что FAIL

- Ни один чекпоинт не держит `dialog 118/118`, `math 38/38`, `enru LM 214/214` одновременно.
- Официальные gates и matched-гейты — **FAIL** на всех кандидатах.
- Mixed `allmix_run/epoch_150` усилил math/enru против task-специалистов, но не замкнул цели: matched `86/118`, `16/38`, `43/214`.
- Longctx gate — **FAIL** на всех трёх целевых расстояниях.
- Longctx E1/E2 цепочки упали до первой эпохи (`ni: строка 715/820: размеры матриц не совпадают`); маркеры `e1_done`/`e2_done` не означают успех.

## Лучшие exact по задачам

| задача | лучший канонический | лучший matched | чекпоинт |
|---|---:|---:|---|
| dialog | 95/118 | **118/118** | `all118/epoch_1000` |
| math | **34/38** | **34/38** | `all38_x2/epoch_650` |
| enru LM | 133/214 | **191/214** | `all214/epoch_700` |

Mixed-чекпоинт `allmix_run/epoch_150`: канонический `69/118`, `16/38`, `32/214`; matched `86/118`, `16/38`, `43/214`.

## Статус цепи

- `tools/extend_math_enru.sh`: маркеры `base_done`, `math_done`, `enru_done`, `math_started`, `sources`; финал — math x2 до epoch 1000, источник по exact `epoch_650`; enru x2 пропущен по matched-результату; dialog не продлевался.
- `tools/post_x2_chain.sh` под `flock`: завершена 2026-11-29 14:56 EET. Маркеры `mixed_pilot_done`, `mixed_done`, `mixed_full_done`, `e1_done`, `e2_done` присутствуют. Pilot — epoch 30, full — epoch 150. E1/E2 — FAIL до epoch 1; `e1_done`/`e2_done` не являются признаком успеха.
- Активен только `tools/matched_exact_watch.sh` (PID `1354385` на момент проверки); training-раннеров нет, дубликатов нет.

## Кандидаты

1. `all118/epoch_1000` — единственный с matched dialog `118/118`, но math/enru LM = 0.
2. `all38_x2/epoch_650` — лучше всего по math (`34/38`), остальные LM-задачи = 0.
3. `all214/epoch_700` — лучше всего по enru LM (matched `191/214`), в финальную тройку не входил по запросу проверки; enru x2 не запускался.
4. `allmix_run/epoch_150` — компромисс между задачами, но все LM-гейты красные.
5. `kokan/weights/neiro-nano-1.5-longctx2/best` — отрицательный якорь longctx: `0/3` на целевом гейте.
6. `/tmp/opencode/base_long_mixed_fixed` — исправленная база с `Pp`/`VPp` `12288×256`, подготовлена, но не дообучалась; как кандидат не измерялся.

## Сырые логи

- `/tmp/opencode/final_gates_run.log`
- `/tmp/opencode/final_verify_all118_canonical.log`, `_matched.log`
- `/tmp/opencode/final_verify_all38x2_canonical.log`, `_matched.log`
- `/tmp/opencode/final_verify_allmix_canonical.log`, `_matched.log`
- `/tmp/opencode/final_longctx_gate.txt`, `/tmp/opencode/final_longctx_gate.tsv`
- `/tmp/opencode/extend_math_enru.log`, `/tmp/opencode/post_x2_chain.log`
- `/tmp/opencode/all38_x2_train.log`, `allmix_pilot.log`, `allmix_full.log`, `longctx_e1.log`, `longctx_e2.log`, `matched_exact_watch.log`

## Промоушен

Не выполнялся и не должен выполняться ни при каких цифрах без прямого слова пользователя. Ядро/версия `0.7.0.5`, `ni`, `asm/ni.o`, `kokan/weights/neiro-nano-1/best` не перезаписывались; `kokan/`, `README.md`, `ni`, `asm/ni.o` в коммит не брались. Коммит создан не был.

## Постскриптум 2026-11-30 11:14–11:25 EET

Пользователь дал прямое разрешение на эксперименты и на канонизацию нужного. Каноническим сделан **только LM-генератор инференса**: `tools/eval_nano1.sh` теперь по умолчанию создаёт и использует `tools/generate_v2_matched.nr` (токен `10` после BPE, как при обучении); старый протокол доступен через `NANO1_LM_GEN=models/neiromantik/generate_v2.nr`. Tool/mathbench не менялись. Это исправление рассинхрона, не промоушен модели.

Новые канонические замеры (`taskset -c 1`, `NEIRO_NCPU=1`):

| checkpoint | dialog | math | enru LM | enru tool | mathbench | verdict |
|---|---:|---:|---:|---:|---:|---|
| `all118/epoch_1000` | **118/118** | 0/38 | 0/214 | 214/214 | 300/300 | **FAIL** |
| `all38_x2/epoch_650` | 0/118 | **34/38** | 0/214 | 214/214 | 300/300 | **FAIL** |
| `all214/epoch_700` | 0/118 | 0/38 | **191/214** | 214/214 | 300/300 | **FAIL** |
| `allmix_run/epoch_150` | 86/118 | 16/38 | 43/214 | 214/214 | 300/300 | **FAIL** |

Сырые логи: `/tmp/opencode/canon_20261130_*.log`. Спот-проверка старого генератора на `all118`: `95/118` — подтверждает, что число изменилось именно из-за протокола. Общие gates по-прежнему **FAIL**: единого чекпоинта нет. Подробности — `doc/gates_snapshot.md` и `doc/generate_mismatch.md`.
