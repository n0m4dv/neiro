# LM-pass веса: durable-копия и пере-верификация (2026-12-04)

Пять базовых гейтов были впервые замкнуты 2026-12-02 на `soup_g` (см.
`doc/gates_snapshot.md`, `doc/release_check_0.7.0.5.md`). Веса и сырые
логи лежали в `/tmp/opencode`, который чистится, поэтому PASS зависел от
временного каталога. Шаг 0 — убрать эту зависимость.

## Durable-копия

- Источник: `/tmp/opencode/soup_g_release` (34 МБ, 29 файлов).
- Назначение: `kokan/weights/neiro-nano-1.5-lm-pass/best/`.
- Это **не** канон `kokan/weights/neiro-nano-1/best` и **не** промоушен:
  отдельное имя, канон не тронут.
- Контрольные суммы: `.../best/SHA256SUMS`, проверка `sha256sum -c` — OK.
- `meta.txt`: `name=neiro-nano-1`, `arch=4block-ffn`, `tok=bpe-ids`,
  `method=interp-0.50`, источники `allmix_finish3_ckpt/epoch_75` +
  `allmix_finish2_ckpt/epoch_375`.

## Пере-верификация

Команда (SMT, один поток, канонический matched-генератор):

```bash
taskset -c 1 env NEIRO_NCPU=1 NANO1_DIAG=0 NANO1_MATH_COUNT=300 \
  bash tools/eval_nano1.sh kokan/weights/neiro-nano-1.5-lm-pass/best \
  > kokan/runs/lm_pass_reverify_20261204/gates.log 2>&1
```

| Гейт | Результат | Статус |
|---|---:|---|
| dialog | 118/118 | PASS |
| math | 38/38 | PASS |
| enru LM | 214/214 | PASS |
| enru tool | 214/214 | PASS (детерминированная ветка) |
| mathbench | 300/300 | PASS (не зависит от весов) |

`NANO1_EVAL DONE`, rc=0. Лог:
`kokan/runs/lm_pass_reverify_20261204/gates.log`.

## Что это значит

- Пять базовых гейтов подтверждены на durable-весах заново, а не по
  памяти. Core-часть релизного контракта закрыта и больше не зависит
  от `/tmp`.
- Longctx по-прежнему `0/3 FAIL`; `release_check` остаётся NOT READY.
- Промоушена нет. Следующая цель — longctx 512 на этих весах, с
  обязательной проверкой, что пять гейтов выше остаются зелёными.
