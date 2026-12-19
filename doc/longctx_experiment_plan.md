# План longctx-эксперимента (разрешение пользователя от 09:00 EET)

> **Исторический снапшот (аудит 17.12.2026):** часть упомянутых тулзов/путей удалена (cleanup ф.99, коммит bd12faf; переименование neiro-nano→neiromantik) — текст оставлен как есть; актуальные пути — doc/tools_reference.md и neiro_plan/.

Пользователь ушёл на 24 часа и разрешил ставить опыты с архитектурой/алгоритмом. Канонические `0.7.0.5`, `kokan/weights/neiro-nano-1/best`, `ni`, `asm/ni.o` не трогаются; все файлы опытов — в `/tmp/opencode` и в `tools/`. Промоушен — только после зелёных gates и прямого слова пользователя.

## Что выяснено

1. **Не хватает не `matcap()`.** Фактическое значение `matcap() = 2^32 = 4 294 967 296`; `8192² = 67 108 864`, запас ×64. Узкое место — позиции: `Pp.nrw` имеет 4096 строк, а `generate_kv.nr` берёт `pidx = (s+ii) % Tpos`. На distance 8192 prompt имеет 8205 BPE-токенов, ответ ещё ~20; при `Tpos=8192` cue/answer попадают в уже использованные позиции 0…34 — это aliasing, а не длинный контекст. Нужно `T ≥ 8230`, практично **T=12288**.
2. **В compact-формате сломана маска ответа.** `\nОтвет:` кодируется одним BPE-токеном **511**, а `train_v4.nr` ждёт `nl_id=10` (отдельный перевод строки). В подготовленном окне токен 10 стоит после ответа, поэтому `ANSWER_ONLY=1` маскирует почти всё. Лечение: клон скрипта `tools/train_v4_long.nr` с `nl_id=511`; в логе обучения проверять `loss`, а не только `val_acc`.
3. **Held-out val снова мешает gate.** `prep_longctx_bpe.py` по умолчанию держит каждую 10-ю пару вне train; gate проверяет все пары. После подготовки `ids.nrw` дополнен `ids_val.nrw`, а `ids_val.nrw` заменён копией одного обучающего окна (только для лога).
4. **Gate — ровно три расстояния** `512, 2048, 8192`, только KV-ветка, `exact=1` на каждом (`tools/gate_report.py:37`, `tools/release_check.py:51-53`). `--compact` должен совпадать в обучении и замере.

## Подготовлено

| Артефакт | Описание |
|---|---|
| `/tmp/opencode/base_t12288` | копия `all118/epoch_1000` с `Pp.nrw` 12288×256 (новые строки — tiling старых, подлежат дообучению) |
| `/tmp/opencode/longctx_w2176` | 224 окна, distance 0…2048, W=2176, `--compact`, все пары в train |
| `/tmp/opencode/longctx_w8320` | 288 окон, distance 0…8192, W=8320, `--compact`, все пары в train |
| `tools/train_v4_long.nr` | клон `train_v4.nr` с `nl_id=511` |
| `tools/train_long_resume.sh` | раннер с P-пулом, `ANSWER_ONLY=1`, `PICK=last`, `SAVE_EVERY=1` |

## Порядок экспериментов (после освобождения P-пула от x2)

Цепочка уже запущена: `tools/post_x2_chain.sh` (PID в `/tmp/opencode/post_x2_chain.log`), один экземпляр под `/tmp/opencode/post_x2_chain.lock`. Она ждёт маркер `enru_done` от x2-вотчера (enru x2 пропущен по matched-результату, маркер выставляется сразу после math x2), затем последовательно выполняет mixed pilot → mixed full (150 эпох) → E1 → E2, не останавливая чужие раннеры. Дубликаты не запускать.

**E1 — W=2176, T=12288, плотный attention.** 224 окна × 6–10 эпох. Цель: `exact=1` на 512 и 2048, честный FAIL на 8192. Команда:

```
taskset -c 0,2,4,6,8,10 env NEIRO_NCPU=6 P_CPUS=0,2,4,6,8,10 \
  tools/train_long_resume.sh /tmp/opencode/longctx_e1_ckpt \
  /tmp/opencode/longctx_w2176/ids.nrw /tmp/opencode/longctx_w2176/ids_val.nrw \
  10 /tmp/opencode/base_t12288 2176 0.02 0.9
```

**E2 — W=8320, T=12288.** Продолжить из лучшего чекпоинта E1 на 96 окнах `longctx_w8320_small` с distance 512/2048/8192. Сразу выбран sparse-query вариант `tools/train_v4_kvquery.nr` (генератор `tools/gen_kvquery_train.py`): K/V всего окна обычным `matmul`, query только answer-строк (~20–40), scores `a×8320`. Это убирает риск 512 MiB на матрицу оценок плотного attention; `ni`/`asm` не меняются. Цель — `LONGCTX_GATE PASS` на 512/2048/8192. Окна всех longctx-корпусов перемешаны `tools/interleave_corpus.py`.

**Фактический результат 14:56 EET — честный FAIL.** Оба запуска упали сразу:
`LONG RESUME ... 10 /tmp/opencode/base_long_mixed` → `ni: строка 715: размеры матриц не совпадают` (E1) и `ni: строка 820: размеры матриц не совпадают` (E2). Причина найдена: `tools/extend_pp.py` удлинял только `Pp.nrw` 4096→12288, а momentum-состояние `VPp.nrw` оставил 4096×256; обновление `Pp - VPp` несовместимо. Исправлено: генератор удлиняет обе матрицы; проверочный каталог `/tmp/opencode/base_long_mixed_fixed` имеет `Pp`/`VPp` по 12288×256. `tools/post_x2_chain.sh` теперь проверяет, что этап действительно произвёл epoch, до выставления `*_done`. Раннеры вручную не перезапускались.

**Замер** (только SMT):

```
taskset -c 1 env NEIRO_NCPU=1 python3 tools/longctx_eval.py \
  /tmp/opencode/longctx_e2_ckpt/epoch_N --compact \
  --gate --gate-distances 512,2048,8192 \
  --out /tmp/opencode/longctx_e2_gate.tsv
```

## Что не делать

- Не запускать `make gpu` (dGPU нет), не править `asm/`, не bump'ить версию.
- Не останавливать вручную чужие раннеры; новый прогон — только после освобождения P-пула и под `flock`.
- Не считать `ALL_STAGES_DONE` успехом; один longctx gate не делает модель релизной, пока FAIL базовые gates.
