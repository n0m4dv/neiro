# Отдельная архитектурная ветка v2: BPE + D=256 + 4 блока + T=2048 (2026-11-21)

Статус: **эксперимент, запущен по рекомендации из `start.md`**. Каноническая
модель `kokan/weights/neiro-nano-v0.11/best` и активные `train.nr/generate.nr`
**не изменены**; новые веса промотируются только если не регрессируют
диалог 117/118, анализ 15/38, перевод 214/214, mathbench 300/300.

## 1. Что именно проверяется

Гипотеза из F5.2 («BPE хуже char» при D=128/T=128) была измерена на
малом масштабе. Здесь проверяется другой режим:

| Параметр | Значение |
|---|---|
| Токенизация | byte-level BPE, K=2048 merge, V=256+K=2304 |
| Архитектура | 4 блока attn+FFN(ReLU), 1 голова, без layer norm |
| Размеры | D=256, Dff=512, T=2048 |
| Корпус | 2 000 000 символов `kokan/data.books.next.txt`, start=200000 |
| Train/val | merges обучаются только на первых 1.8M симв.; val — последние 10% окон (34 окна) |
| Оптимизатор | AdamW, lr=3e-4, warmup=1 epoch, cosine, wd=0.01, clip=1.0 |
| Сид | 1337 (детерминированно, без best-of-N) |

Почему BPE-ID готовятся заранее: `train_bpe.nr` кодирует текст прямым
проходом по K merge; при K=2048 и ~700k токенов это дало бы ~1.4 млрд
интерпретируемых операций. `tools/build_bpe_merges.py` считает те же merge
через кучу и воспроизводит `bpe_train.nr` побитово (K=512 → 2.0 c вместо
278 c, файл `cmp`-совпадает). `tools/prep_arch_v2.py` кодирует корпус в
NRW1-файл ID и проверяет побайтовый roundtrip.

## 2. Файлы ветки

| Файл | Роль |
|---|---|
| `tools/build_bpe_merges.py` | быстрый merge-тренер + encode/decode, совместимый с `bpe_train.nr`/`bpe_codec.nr` |
| `tools/prep_arch_v2.py` | срез 2M симв., merge только по train-части, IDs → NRW1, meta.json |
| `tools/gen_arch_v2.py` | генератор `train_v2.nr` / `generate_v2.nr` (4 развёрнутых блока, 27 матриц) |
| `models/neiromantik/train_v2.nr` | обучение из ID-файла, AdamW/cosine, честный val, best by val_loss |
| `models/neiromantik/generate_v2.nr` | генерация с BPE encode промпта и decode ответа |
| `tools/pair_eval_bpe.py` | точность на question/answer корпусах через generate_v2.nr |
| `tools/test_arch_v2.py` | регрессия генератора и BPE-билдера (входит в `make test`) |

## 3. Воспроизведение

```sh
# 1) подготовка данных (runtime-артефакты в kokan/, не коммитятся)
python3 tools/prep_arch_v2.py --chars 2000000 --K 2048 --out-dir kokan/arch_v2

# 2) обучение
NEIRO_NCPU=8 NEIRO_NANO_METRIC_RESET=1 NEIRO_NANO_SEED=1337 \
NEIRO_NANO_OPT=adamw NEIRO_NANO_SCHED=cosine NEIRO_NANO_WARMUP=1 \
NEIRO_NANO_WD=0.01 NEIRO_NANO_CLIP=1.0 \
./ni models/neiromantik/train_v2.nr kokan/arch_v2/ids.nrw 3 \
  kokan/weights/neiro-v2-bpe-d256x4 fresh 256 512 2048 0.0003

# 3) генерация
NEIRO_NCPU=4 NEIRO_NANO_BPE_MERGES=kokan/arch_v2/merges.txt \
./ni models/neiromantik/generate_v2.nr \
  kokan/weights/neiro-v2-bpe-d256x4/best "Привет" 64 0 0 0 -1 0 8 1

# 4) quality gates (только после обучения)
for c in dialog.core.txt mathanalysis.short.txt enru.core.txt; do \
  python3 tools/pair_eval_bpe.py \
    kokan/weights/neiro-v2-bpe-d256x4/best \
    models/neiro-nano/$c kokan/arch_v2/merges.txt; \
done
# mathbench использует нативный tool из generate.nr; в generate_v2.nr tools
# намеренно отсутствуют, поэтому этот gate для experimental-модели ожидаемо
# не проходится и является причиной НЕ-промоушена.
```

## 4. Результаты

Прогон завершён 2026-11-21: 3 эпохи, 302 train + 33 val окон,
`seed=1337`, `AdamW+cosine`, `NEIRO_NCPU=8`, `gpu=0`. Best — epoch 3.

| Метрика | Значение |
|---|---|
| val_loss / ppl | **6.003039 / 404.656664** |
| train_loss / acc | 6.481497 / 0.012905 |
| val_acc | 0.013997 |
| wall time | 6555.15 с (~109 мин) |
| диалог 117/118 | **0/118** |
| анализ 15/38 | **0/38** |
| перевод 214/214 | **0/214** |
| mathbench 300/300 | **не пройден**: `generate_v2.nr` намеренно без tool-веток; канонический `make mathbench MATH_BENCH_COUNT=300` = 300/300 |
| Вердикт | **не промотировать**: три из четырёх gates дали 0/n, experimental-ветка не заменяет каноническую. Веса `kokan/weights/neiro-v2-bpe-d256x4/best` остаются отдельным артефактом; активная модель — `kokan/weights/neiro-nano-v0.11/best`, `/api/current` = v0.11. Условие промоушена (117/118, 15/38, 214/214, 300/300) не выполнено |

## 5. Ограничения

* В inference BPE-ID уже 0-based: `BPE_OFFSET=4096` применяется только при
  записи ID в NRW1 для обучения. При повторном смещении в `generate_v2.nr`
  все токены контекста становились 0, а ответ — NUL-байтами; баг пойман
  смоук-генерацией и закрыт statically в `tools/test_arch_v2.py`.
  Дополнительно декодируются только **новые** токены — иначе промпт
  печатался дважды. Инференс считает attention на реальном контексте
  `ctxn`, а не на всех `T` (иначе 128 шагов гейтов заняли бы часы).
* 1 attention head, dense O(T²) backward; tiled backward и streaming K/V
  пока не реализованы (это отдельный следующий шаг к `T=20480`).
* `gpumatmul` на этих размерах **медленнее** CPU (замер: 23–51 мс против
  2–17 мс из-за NRW1-файлов на хосте), поэтому GPU-флаг по умолчанию выключен.
* Больший словарь V=2304 увеличивает матрицы эмбеддингов/softmax; в
  F5.2 именно размер словаря объяснял часть отставания BPE от char. Здесь
  это компенсируется только масштабом/architecture — проверяется замером.
* Quality gates используют tool-ветки канонической модели; BPE-модель
  проходит те же core-корпуса напрямую, без tool. Это строже, чем у v0.11.
