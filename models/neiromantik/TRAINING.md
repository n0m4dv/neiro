# neiromantik: как обучать модель

Памятка по обучению символьной языковой модели `neiromantik` (v0.002.0002: 2-блочный трансформер, масштабируемый,
1 голова внимания, FFN ReLU, reverse-mode autograd) в среде neiro. Поддерживает русский и английский
в одном корпусе.

## 1. Быстрый старт

```bash
# из корня репозитория (корпус по умолчанию: models/neiromantik/data.txt, RU/EN)
./ni models/neiromantik/train.nr
```

По умолчанию: эпох `500`, каталог весов: `kokan/weights/neiromantik`.

Явный запуск:

```bash
./ni models/neiromantik/train.nr <data_path> <epochs> <out_dir> [resume|best|new] [D] [Dff] [T]
# пример (с нуля, базовый)
./ni models/neiromantik/train.nr models/neiromantik/data.txt 500 kokan/weights/neiromantik
# пример (увеличенная ёмкость, fresh train)
./ni models/neiromantik/train.nr models/neiromantik/data.txt 500 kokan/weights/neiromantik new 128 512 128

# дообучение с последних/лучших весов
./ni models/neiromantik/train.nr models/neiromantik/data.txt 500 kokan/weights/neiromantik resume
./ni models/neiromantik/train.nr models/neiromantik/data.txt 500 kokan/weights/neiromantik best
```

Перед выбором `D/Dff/T` снимите фактическое железо (не по спецификации):

```bash
make hw        # CPU/кэш/RAM/GPU и профили N
make profile   # готовые профили bench, nano_safe/nano_max и команды запуска
make prof      # разбивка времени эпохи: data/fwd/bwd/norm/upd/metric/val
make runs      # таблица прогонов из kokan/weights/progression.txt (лучший val_loss первым)
make gpu       # CUDA-проба f32/f64 (если есть NVIDIA + nvcc)
```

`resume`/`1` — загрузить из `out_dir`; `best`/`resume-best` — из `out_dir/best`.
При `resume` гиперпараметры оптимизатора **`wd`, `momentum`, `grad_clip` наследуются из `meta.txt`** чекпоинта (вместе с сохранённым состоянием `V*.nrw`), чтобы не менять обученную модель молча. Явные `NEIROMANTIK_WD` / `NEIROMANTIK_MOMENTUM` / `NEIROMANTIK_CLIP` (и позиционный `[momentum]`) всегда переопределяют наследование. `eta0` **намеренно не наследуется**: каждый чанк — новая фаза аннелинга (зафиксированное решение). Явные `momentum`/`clip` задаются так:

```sh
NEIROMANTIK_MOMENTUM=0 ./ni models/neiromantik/train.nr ...  # без импульса
NEIROMANTIK_CLIP=0.1 ./ni models/neiromantik/train.nr ...    # клип градиента
./ni models/neiromantik/train.nr <data> <epochs> <out> new D Dff T eta0 momentum  # позиционный momentum
```
`NEIROMANTIK_SNAP=<n>` — при улучшении сохранять снимок `out_dir/ckpt_<epoch>` не чаще, чем раз в `n` эпох (`0`/не задано — выключено); `NEIROMANTIK_KEEP=<k>` — сколько последних снимков хранить (по умолчанию `3`). `best/` пишется на **каждом** улучшении (crash-safe: падение длинного прогона не теряет лучший снимок), но только если прогон реально бьёт `metric.txt` — иначе хороший чекпоинт не затирается.

**Новая линия метрик.** Если чекпоинт копируется в новый `out_dir` и на нём обучаются на **другом корпусе** (например, язык → код с расширением словаря), `metric.txt` скопированного чекпоинта относится к старой линии: `val_loss` новой линии численно больше (другие окна/словарь), поэтому без явного флага прогон никогда не «улучшит» старую метрику и **веса не сохраняются** (в истории прогон есть, а веса остаются старыми — реальный случай с `neiromantik-code-3900`). Для старта новой линии задайте `NEIROMANTIK_METRIC_RESET=1`:

```sh
# одна активная модель: сначала собрать/проверить neiromantik-max из линии чекпоинтов
sh tools/merge_model.sh --version 0.6.7.2
NEIROMANTIK_METRIC_RESET=1 NEIRO_NCPU=8 ./ni models/neiromantik/train.nr \
  models/neiromantik/data.txt 300 kokan/weights/neiromantik-max resume 300 128
```

Исторический прогон выше (`-3600 → code-3900`) делался тем же путём, но теперь
такие линии не плодятся: `merge_model.sh` переносит продолжение в
`neiromantik-max`, а старые каталоги остаются только историей.

Флаг печатает `metric reset: prev=...`, обнуляет сравнение только для этого прогона и позволяет `best/`/`metric.txt`/`progression.txt` записать новую линию. Обычный `resume` без флага сохраняет прежнюю crash-safe защиту (проверено позитивным и негативным тестом в `make test`). **Метрики разных линий не сравниваются напрямую** — для оценки языка после code-обучения используйте `eval.nr ... kokan/data.lang-37k.txt val` (те же окна, что у языковой линии).

Совместимы чекпоинты архитектуры v0.002.0002 (`Wf1a.nrw`, 2-block+FFN); `D/Dff/T` берутся из чекпоинта. Чекпоинты 0.001.xxxx несовместимы — обучайте с нуля.

Генерация:

```bash
# greedy
./ni models/neiromantik/generate.nr kokan/weights/neiromantik "Hello " 80
./ni models/neiromantik/generate.nr kokan/weights/neiromantik "Привет " 80
# sampling: temp top_k top_p seed
./ni models/neiromantik/generate.nr kokan/weights/neiromantik "Hello " 80 0.8 16 0.9 42
./ni models/neiromantik/generate.nr kokan/weights/neiromantik "Привет " 80 0.8 16 0.9 42
```

## 2. Подготовка данных (русский + английский)

- Формат: текстовый файл (UTF-8). Модель **посимвольная**: словарь — уникальные символы корпуса.
- В `data.txt` уже есть стартовый двуязычный корпус (RU/EN). Для связной генерации на двух языках
  нужны существенно больший и разнообразный корпус и много эпох (итеративно, с save-best/resume).
- Добавление данных: положить `.txt/.md` в `models/neiromantik/inbox/` и выполнить
  `sh models/neiromantik/ingest.sh` (допишет в `data.txt`), затем `resume` — словарь новых символов
  расширится автоматически (B1/F1.3).
- **Чистка/дедупликация (F1.4):** `make data-clean` (или
  `./ni models/neiromantik/clean.nr models/neiromantik/data.txt kokan/data.clean.txt`)
  режет корпус на строки, обрезает пробелы/табы/CR, сворачивает пустые строки
  и убирает точные дубликаты (сравнение по целой строке). Это важно, потому что
  `val` — хвост корпуса: дубликаты из train попадают в val и завышают метрику.
  Исходный `data.txt` не меняется; обучение на `kokan/data.clean.txt` —
  осознанный выбор (метрика становится честнее, но не сравнима со старыми прогонами).
  Для текущего `data.txt`: 1696 строк → 1582 уникальных, 38 дубликатов, 76 пустых.
- Скрипт v0.002.0002 обучает **скользящими окнами**: контекст `T<=cfg_T` (при обучении с нуля, задаётся аргументом, по умолчанию 64);
  при `resume` берётся из чекпоинта), шаг `stride=T`. Окна делятся на train/val (~90/10, если окон > 1);
  `val_loss/val_acc` считаются без backward. Длина текста должна быть ≥ `T+1`.

## 3. Что происходит при обучении

1. **Чтение корпуса** и построение словаря `vocab` (уникальные символы, RU/EN).
2. **Примеры**: one-hot `X,Y` размера `T × V` по скользящим окнам.
3. **Инициализация** (детерминированно, `seed(1337)`): `We(V×D)`, `Pp(T×D)`,
   для каждого из 2 блоков — `Wq,Wk,Wv,Wo(D×D)`, `Wf_a(D×Dff)`, `Wf_b(Dff×D)`, `Wh(D×V)`.
   Гиперпараметры (fresh): `D,Dff,T` задаются аргументами (по умолчанию `32,64,64`), `eta0=0.05` (linear decay), `momentum=0.9` (аргумент `[momentum]` или `NEIROMANTIK_MOMENTUM`), `grad_clip=1.0` (`NEIROMANTIK_CLIP`), `wd` (L2 weight decay) — из `NEIROMANTIK_WD`, по умолчанию `0` (выключен). Ёмкость (число параметров) растёт с `D,Dff,T,V` — подбирайте под `make profile`: на этой машине (62.6 GiB RAM, RTX 4070 12 GiB) безопасный по RAM старт `D=128/Dff=512/T=128` (439 040 параметров), максимум по RAM `D=256/Dff=1024/T=256` (1 697 280). **Это лимит памяти, а не рекомендация по качеству:** на текущем корпусе 37 059 символов лучший `val_loss` даёт малая модель `D=32/Dff=128/T=32` (см. §4).
4. **Цикл по эпохам** (train-окна + val). При улучшении `val_loss` на эпохе:
   снимок весов и состояния оптимизатора в памяти, строка в `history.txt`;
   после цикла — атомарное сохранение лучшего снимка в `out_dir` и `best/`.
   Итоговые (`RESULT`) и лучшие (`BEST`) метрики печатаются отдельно.
   - прямой проход: эмбеддинг+позиции → 2×(attention+residual + FFN ReLU+residual) → head → softmax → crossentropy
   - обратный проход: `tape_start()` / `backward(...)`
   - обновление: `eta_t` по линейному расписанию `eta0*(1 - 0.9*(prev_epochs+epoch)/(prev_epochs+max_epoch))` (к концу — 10% от `eta0`), global grad clip, **SGD+momentum** для всех весов; при `NEIROMANTIK_WD>0` — L2 weight decay (`g += wd*W` до клипа). При `resume` расписание пересчитывается на **новую** суммарную длину, т.е. LR частично перезапускается (например, 300+300: старт второго этапа ≈55% от `eta0`); поэтому save-best обязателен — неудачный рестарт не испортит сохранённый лучший снимок.
5. **Артефакты** в `out_dir`: `*.nrw` (веса и `V*.nrw` состояния оптимизатора), `vocab.txt`,
   `meta.txt` (полный набор: `v`,`arch`,`ni_version`,`T,D,Dff,V`,`epoch_run`,`best_epoch`,`resume`,`load_dir`,`loss/val_loss/acc/val_acc/ppl`,`eta0`,`momentum`,`grad_clip`,`wd`,`train_windows`,`val_windows`), `metric.txt` (лучший `val_loss`), `best/` (обновляется на каждом улучшении, `NEIROMANTIK_SNAP` добавляет `ckpt_<epoch>` с ротацией), `history.txt` (строка на каждое улучшение); в `<out_dir>/../progression.txt` дописывается строка прогона (`dir|time_s|val_loss|ppl|acc|val_acc|best_epoch|epochs|T|D|Dff|V|ni_version|wd|chars`) — сводка: `make runs` (старые 13-полевые строки показываются с `-` в `wd`/`chars`).

## 4. Интерпретация метрик

- `loss`/`acc` — train-окна; `val_loss`/`val_acc` — валидация. `metric.txt` хранит лучший `val_loss`.
- Для маленького/двуязычного корпуса метрики нестабильны: ориентируйтесь на тренд `val_loss` на серии запусков.
- **Ёмкость на текущем корпусе (37 059 символов):** 50 эпох, `NCPU=8`, честный save-best, сравнение через `make runs`:

  | прогон | D/Dff/T | параметров | best epoch | val_loss | ppl |
  |--------|---------|-----------:|-----------:|---------:|----:|
  | x1  | 32/128/32   | 32 960  | 41 | **2.288979** | 9.865 |
  | x3  | 64/256/64   | ~66 400 | 15 | 2.423712 | 11.288 |
  | x7  | 96/384/96   | ~243 000 | 20 | 2.520878 | 12.440 |
  | x13 | 128/512/128 | 439 040 | 6  | 2.599137 | 13.452 |

  Вывод: на этом корпусе **чем меньше модель, тем лучше**; большая ёмкость переобучается раньше (best epoch 6–20) и даёт худший `val_loss`. Сначала расширяйте/чистите корпус, затем увеличивайте `D`; для текущих данных используйте `32/128/32`.
- **Weight decay (`NEIROMANTIK_WD`, `NCPU=8`):** на малой модели помогает, слишком большой — вредит:

  | прогон | эпох | wd | best epoch | val_loss | ppl |
  |--------|-----:|---:|-----------:|---------:|----:|
  | x1 | 50 | 0      | 41 | 2.288979 | 9.865 |
  | x1 | 50 | 0.001  | 50 | 2.195865 | 8.988 |
  | x1 | 150 | 0.001 | 150 | 2.182077 | 8.865 |
  | x1 | 300 | 0.001 | **300** | **2.163405** | **8.701** |
  | x1 | 600 | 0.001 | **600** | **2.156016** | **8.637** |
  | x1 | 900 | 0.001 | **900** | **2.146886** | **8.558** |
  | x1 | 1800 | 0.001 | **1800** | **2.122762** | **8.354** |
  | x1 | 2700 | 0.001 | **2700** | **2.092816** | **8.108** |
  | x1 | 50 | 0.01   | 50 | 2.836308 | 17.053 |
  | x3 | 100 | 0.001 | 100 | 2.197798 | 9.005 |
  | x13 | 50 | 0.01  | 1 | 3.017791 | 20.446 |

  `0.001` улучшает `val_loss` на **0.093** уже к 50-й эпохе и продолжает улучшать дальше: 300 эпох — **2.163405** (ppl 8.70), 600 (resume +300) — **2.156016** (8.64), 900 (ещё +300) — **2.146886** (8.558), 1800 (один длинный resume-чанк +900) — **2.122762** (ppl 8.354, val_acc 0.371), 2700 (ещё один +900-чанк) — **2.092816** (ppl 8.108, val_acc 0.370, 1465.5 с, 900/900 эпох улучшали). Каждый чанк улучшал почти **все** эпохи (888 из 900 в чанке до 1800, 900 из 900 в последнем), т.е. при 37k символов упор в ёмкость/регуляризацию ещё не достигнут — LR-рестарт при `resume` работает как новая аннелинг-фаза, а выигрыш убывает медленно (~0.030 `val_loss` за последние 900 эпох). x3 с тем же `wd` за 100 эпох доходит до 2.197798 (примерно как x1 за 50) — большая модель не окупается. `0.01` на x1 недообучает, а на x13 (439k параметров) сразу подавляет обучение. Рабочий старт — `NEIROMANTIK_WD=0.001` для малых конфигураций; для больших подбирайте меньшее значение. По умолчанию `0` — поведение побитово прежнее.
- **Эффект дедупликации корпуса (50 эпох, x1, `NCPU=8`):** тот же прогон на `kokan/data.clean.txt` (1696 → 1582 строк) даёт `wd=0.001` **2.207649** вместо 2.195865 и `wd=0` **2.305355** вместо 2.288979. То есть дубликаты завышали `val_loss` всего на **0.012–0.016**: в хвосте (val) 4 из 162 непустых строк (≈73 из 3624 символов) повторяют train-строки. Метрики на разных корпусах **не сравнимы напрямую** (меняется нарезка окон и сам val-хвост), но порядок величины утечки виден. Вывод: чистить корпус всё равно нужно (честная оценка, гигиена), но это не главный рычаг; основной — объём/разнообразие данных.
- **Скорость на текущей машине** (i7-14700K, 20 физ./28 лог. CPU), корпус 37 059 символов: рекомендуемый x1 `32/128/32` даёт 1043 train-окна и **~1.7 с/эпоху** при `NCPU=1` (2 эпохи — 3.33 с) и столько же при `NCPU=8` (3.51 с). Причина: все матмулы идут с `M=T=32`, а `matmul_parallel` включается только с `M>=96`; снижение порога до 16 делает **хуже** (5.9 с за 2 эпохи) — spawn на каждую мелкую операцию не окупается. На `T=128` (`M=128`) параллельность даёт ~**11%** (6.26 → 5.59 с/эпоху). Т.е. `NEIRO_NCPU` полезен только для конфигураций с `T>=96` (большой корпус); малая модель упирается в интерпретатор/ленту и мелкие матрицы, а не в ядра. По `make prof` время в matmul/ленте (fwd ~45%, bwd ~23%, upd ~8%), интерпретируемые циклы убраны (`ids`/`argmaxrow`). Для скорости сначала увеличивайте эпохи/ёмкость, а не `NEIRO_NCPU`; подробности — `start.md` §0.0.

## 5. Рекомендации

Подробные рекомендации по насыщению данными (с числами, знаменателями и способами замера) — в `DATA.md`. Кратко:

- **Больше/чище данных** (отдельные блоки RU/EN, повторяемые паттерны) — главный рычаг качества. Текущий корпус 37 059 символов / 1 620 непустых строк / 38 дублей (2.35%) / vocab 115 — измеримо через `make corpus-stats` (`corpus_stats.nr`). На 37k символов x1 лучше x3/x7/x13; упор в ёмкость не достигнут (2700 эпох ещё улучшают `val_loss`).
- **Дольше обучать** с `resume`/`best`, следить за `val_loss` и `history.txt`.
- **Состояние оптимизатора** сохраняется/восстанавливается (`V*.nrw`, A5); при расширении словаря/сжатии `T` оно доресайзится.
- Версионирование nano: `X.YYY.ZZZZ` (текущее `v0.002.0002`, напр. `0.002.0002`). Весовые артефакты в `kokan/weights` не коммитятся.


## Автообучение (адаптация под железо)

`models/neiromantik/auto_train.sh [--plan] [--chunks N|--once] [data] [out_dir] [chunk_epochs]` — определяет ресурсы (CPU/память, cgroup-aware) и объём корпуса, выбирает `D/Dff/T` для fresh-обучения, при наличии совместимого чекпоинта делает `resume`, и циклически дообучает чанками (`chunk` эпох). По умолчанию цикл бесконечный (остановка — Ctrl-C); `--chunks N` останавливается после `N` успешных чанков, `--once` = `--chunks 1`, `--plan` только печатает выбор и выходит. Ёмкость берётся как **меньшая** из «по памяти» и «по корпусу» (`<60k` символов → `32/128/32`, `<200k` → `64/256/64`, `<500k` → `96/384/96`), потому что память — лимит, а не рекомендация: на 37k символов большая модель проигрывает (см. §4). `NEIROMANTIK_WD` по умолчанию `0.001`, снимки `ckpt_<epoch>` — `SNAP=50`/`KEEP=3`, если не заданы явно. Скрипт переносим между машинами (4c/4GB … i7-14700K/62GiB+RTX 4070); при росте корпуса ёмкость пересчитается, проверяйте `make plan` и `make runs`. Короткие обёртки: `make plan` (показать план), `make train` (бесконечный цикл), `make ingest` и `make pipeline`.

```sh
nohup ./models/neiromantik/auto_train.sh models/neiromantik/data.txt kokan/weights/neiromantik 50 >> kokan/weights/neiromantik/auto_train.log 2>&1 &
tail -f kokan/weights/neiromantik/auto_train.log
```

## Пайплайн данных (inbox → корпус → обучение)

`models/neiromantik/pipeline.sh [--no-ingest] [--clean] [--force] [--plan] [--chunks N] [data] [out_dir] [chunk_epochs]` — один запуск делает весь рутинный цикл:

1. если в `models/neiromantik/inbox` есть `*.txt|*.md|*.text` — дописывает их в корпус и переносит в `processed/` (`ingest.sh`);
2. с `--clean` — очищает корпус в `kokan/data.clean.txt` (`clean.nr`, исходник не меняется) и обучает уже на очищенной копии;
3. запускает `auto_train.sh --chunks N` (по умолчанию 1 чанк) на выбранном корпусе;
4. печатает `info.nr` и таблицу `make runs`.

Хэш корпуса (`sha256`, fallback `shasum`/`cksum`) хранится в `<out_dir>/pipeline.sha`: если корпус не менялся и чекпоинт есть, обучение **пропускается** (`--force` — обучить принудительно). Это делает `make pipeline` безопасным для cron/повторных запусков: новые материалы попадут в корпус и вызовут дообучение, а пустой запуск ничего не испортит. `--no-ingest` — только обучение; `--plan` — показать, что было бы сделано. Каталоги можно переопределить через `NEIROMANTIK_INBOX`, `NEIROMANTIK_PROCESSED`, `NEIROMANTIK_DATA`, `NEIROMANTIK_CLEAN` (используется в `make test`).

Пример расписания (cron, раз в час; лог рядом с весами):

```sh
# crontab -e   (путь к репозиторию подставьте свой)
17 * * * * cd /path/to/Neiro && sh models/neiromantik/pipeline.sh --clean --chunks 1 >> kokan/weights/pipeline.log 2>&1
```

Первый запуск обучит с нуля/дообучит, последующие без новых файлов в `inbox/` и без изменений корпуса завершатся за секунды (`corpus unchanged`). Для непрерывного длинного обучения без ingest используйте `auto_train.sh`/`make train`.

## Оценка чекпоинта (eval)

`models/neiromantik/eval.nr [out_dir] [data] [split] [max_wins]` считает loss/perplexity/next-char accuracy **без обучения**, тем же forward-проходом и тем же детерминированным разбиением окон, что и `train.nr`:

- `split=val` (по умолчанию) — последние ~10% окон, ровно тот `val_loss`, по которому `train.nr` выбирает `best/`;
- `split=train` — первые ~90% окон; `split=all` — все окна (удобно для произвольного held-out файла);
- `max_wins=N` — ограничить число окон (быстрая проверка).

Оценка `<dir>/best` на том же корпусе воспроизводит `metric.txt` чекпоинта (проверено: `x1-wd1e-3-2700/best` → `val_loss=2.092816`, ровно как в `metric.txt`; ранее `-1800/best` → 2.122762). Если в корпусе есть символы вне `vocab.txt`, eval печатает `oov=` и такие символы идут в индекс 0 — метрика в этом случае будет завышенной/нечестной. Для произвольного текста используйте `split=all` и проверяйте `oov= 0`.

```sh
./ni models/neiromantik/eval.nr kokan/weights/neiromantik/best                 # val_loss/best
./ni models/neiromantik/eval.nr kokan/weights/neiromantik/best models/neiromantik/data.txt all
sh tools/eval.sh kokan/weights/neiromantik-x1-wd1e-3-{900,1800,2700}/best    # таблица, лучший первым
make eval NANO_OUT=kokan/weights/neiromantik/best                            # короткая обёртка
make eval-cmp NANO_DIRS="kokan/weights/neiromantik-x1-wd1e-3-900/best kokan/weights/neiromantik-x1-wd1e-3-1800/best"
```

`tools/eval.sh` принимает `--split val|train|all`, `--max N`, `--data FILE` и сортирует чекпоинты по loss. Это инструмент для сравнения прогонов/архитектур на одном корпусе; сами веса и корпус не меняются.

**Фиксированный eval-набор.** `models/neiromantik/evalset.nr` и обёртка `tools/freeze_eval.sh` (`make eval-freeze`) вырезают val-хвост **уже существующего** корпуса ровно с того окна, с которого `train.nr` начинает val-сплит, и пишут `kokan/eval/eval.txt` + `eval.manifest` (исходный путь, sha256 корпуса, `T`, `chars`, `windows`, `train/val`, `offset`, `eval_sha256`). Новые тексты не создаются — это подмножество корпуса. Окна выровнены по `T`, поэтому оценка замороженного файла с `split=all` даёт **ровно** val-метрику исходного прогона (проверено: `-2700/best` → 2.092816 и на корпусе, и на заморозке). Это и есть фиксированный eval-набор для сравнения прогонов: даже если корпус позже вырастет, старый `eval.txt` останется тем же, а манифест показывает его происхождение.

```sh
make eval-freeze                                    # kokan/eval/{eval.txt,eval.manifest}
make eval-fixed NANO_OUT=kokan/weights/neiromantik-x1-wd1e-3-2700/best
sh tools/freeze_eval.sh --data models/neiromantik/data.txt --out /tmp/eval --T 32
./ni models/neiromantik/eval.nr DIR /tmp/eval/eval.txt all
```

`EVAL_OUT`/`EVAL_T` (по умолчанию `kokan/eval` и `32`) переопределяются; `T` должен совпадать с архитектурой чекпоинта. Заморозка дешёвая и не меняет веса/корпус.

**Собранная модель с замороженными весами.** `tools/freeze_model.sh` (`make model-freeze`) копирует только inference-файлы из `<src>/best` в отдельный каталог (по умолчанию `kokan/model`): 14 матриц `W*`, `Pp`, `vocab.txt`, `meta.txt`, `metric.txt`. Состояние оптимизатора `V*.nrw` **не** копируется — модель предназначена только для чтения/инференса/оценки и не может быть дообучена из этого каталога. В `model.manifest` пишутся `format`, `source`, `source_sha256`, `files` и sha256 каждого файла. Два режима проверки: `make model-verify` (только чтение, сверка hэшей; подмена любого файла ловится) и `make model-check` (verify + `eval.nr ... val`, сверка `val_loss` с `metric.txt`). Пути переопределяются `MODEL_SRC`/`MODEL_OUT`/`NANO_DATA`. Готовая заморозка лучшего чекпоинта лежит в `kokan/model` (332K, не коммитится); `make model-check` на ней даёт `val_loss=2.092816 = metric`. Инференс из замороженной модели: `./ni models/neiromantik/generate.nr kokan/model "Привет" ...`.

```sh
make model-freeze                        # kokan/model/{*.nrw,vocab.txt,meta.txt,metric.txt,model.manifest}
make model-verify                        # только сверка sha256 (read-only)
make model-check                         # verify + eval, val_loss == metric.txt
sh tools/freeze_model.sh --src DIR --out DIR --check --data FILE
```

Качественная проверка: `tools/samples.sh` (или `make samples`) прогоняет **фиксированный** набор RU/EN промптов с одним seed и печатает продолжения — так видно, как меняется связность между чекпоинтами. Параметры те же, что у `generate.nr` (`--steps/--temp/--topk/--topp/--rep/--win/--seed`), набор промптов переопределяется `--prompts "a|b|c"`; в `make` — переменной `NANO_SAMPLES`. Ничего не обучает и не меняет данные.

```sh
sh tools/samples.sh --out kokan/weights/neiromantik-x1-wd1e-3-1800/best
make samples NANO_OUT=kokan/weights/neiromantik-x1-wd1e-3-1800/best NANO_STEPS=40
```

## Конфиг запуска (run.conf)

Для воспроизводимых прогонов параметры можно держать в файле `KEY=VALUE`, а не в длинной командной строке. Парсер — `models/neiromantik/conf.sh` (source из обоих скриптов), пример — `models/neiromantik/run.conf.sample`.

```sh
cp models/neiromantik/run.conf.sample kokan/my-run.conf
# отредактируйте DATA/OUT/D/DFF/T/WD/... и запускайте:
sh models/neiromantik/auto_train.sh --config kokan/my-run.conf --chunks 1
sh models/neiromantik/pipeline.sh   --config kokan/my-run.conf
```

`--config` должен идти **первым** аргументом. Поддерживаемые ключи: `DATA`, `OUT`, `CHUNK`, `CHUNKS`, `D`, `DFF`, `T`, `WD`, `SNAP`, `KEEP`, `NCPU`, `CLEAN`, `INGEST`, `FORCE`, `PLAN`. Комментарии — `#`, пробелы по краям значений обрезаются, кавычки не нужны. Неизвестный ключ — ошибка (опечатка не игнорируется молча).

Приоритет: **аргументы командной строки > конфиг > переменные окружения > значения по умолчанию**. Например, `WD=0` в конфиге перекрывает `NEIROMANTIK_WD=0.001` из окружения, а `--D 24` перекрывает `D=16` из конфига. Если ключа в конфиге нет, соответствующее значение берётся из окружения, затем из встроенных значений (`WD=0.001`, `SNAP=50`, `KEEP=3`, ёмкость — по памяти и объёму корпуса).

`auto_train.sh` принимает также явную ёмкость `--D N --Dff N --T N` (без конфига) — это удобно для быстрых экспериментов. `pipeline.sh` прокидывает `D/DFF/T` в `auto_train` как явные флаги, а `WD/SNAP/KEEP/NCPU` — через окружение; `DATA/OUT/CHUNK/CHUNKS/CLEAN/INGEST/FORCE/PLAN` применяет сам. Все эти комбинации проверяются в `make test`.

## Алгоритмическая лаборатория (`train_lab.nr`)

Отдельная копия `train.nr` для экспериментов с алгоритмом обучения. Не трогает
боевой `train.nr`, поэтому долгие прогоны и `make pipeline` продолжают работать
по прежней арифметике. Без env-флагов результат побитово совпадает с `train.nr`
(проверяется `make test-algo`). Полный список флагов и оговорки — в `CODE.md`,
раздел 6. Быстрый пример:

```sh
make test-algo                         # механика всех режимов + AdamW resume

# один и тот же corpus/seed/ёмкость: baseline против AdamW+накопления
NEIRO_NCPU=4 ./ni models/neiromantik/train_lab.nr \
  kokan/data.lang-37k.txt 10 kokan/weights/lab_base new 32 128 32
NEIRO_NCPU=4 NEIROMANTIK_OPT=adamw NEIROMANTIK_ACCUM=8 \
  NEIROMANTIK_ETA=0.003 NEIROMANTIK_WD=0.01 ./ni models/neiromantik/train_lab.nr \
  kokan/data.lang-37k.txt 10 kokan/weights/lab_adamw new 32 128 32
```

Не сравнивайте `val_loss` разных корпусов/нарезок окон. Для AdamW используйте
lr на порядок меньше SGD (0.003 вместо 0.05) и не забывайте замерять wall time:
сейчас `sqrt(v)` считается построчно через `at`/`setat`, это заметно
медленнее SGD; `NEIROMANTIK_ACCUM=8` уменьшает число шагов и отчасти сглаживает
эту разницу.

## Экспериментальный GPU helper (opt-in/offline, F4.3)

Для офлайн-экспериментов добавлены постоянный CUDA-демон и NRW1-клиент:
`tools/gpu_matmul_daemon.cu`, `tools/gpu_matmul_client.c` (сборка:
`make gpu-daemon`, `make gpu-client`, артефакты в `tochka_sborki/`). Демон
один раз инициализирует CUDA и обслуживает умножение матриц f64 по loopback
TCP (`NRW1 -> NMM1/NMR1 -> NRW1`), снимая стоимость повторного `cudaFree(0)`
на каждый `exec`-вызов.

**Статус:** opt-in/offline, **не подключён** к `train.nr`/`generate.nr` и не
меняет дефолтное обучение. На nano-размерах (`M≈512`) критерий F4.3
(`>=1.5×` end-to-end к CPU-f64 с передачами) **не достигнут** (CPU ~1.17 мс на
M=512 при NEIRO_NCPU=8, профиль p; kernel/IPC/копирования демона дают
существенно больше на этом размере). Использовать для крупных/пакетных
офлайн-умножений; для ускорения nano нужен крупноблочный offload с
резидентностью данных на GPU (вне текущего per-op подхода). Честные замеры и
подробности — в `start.md` (сессия 2026-11-18).
