# neiromantik: корпус языков программирования

Задача (запрос пользователя 2026-11-17): обучить модель языкам
программирования — C, C++, C#, ассемблер, Python, bash, Perl и другим
востребованным сейчас и в будущем.

## 1. Источники и лицензионная чистота

Корпус кода собран **без сторонних дампов**:

- **Курированные сниппеты** — оригинальный контент проекта (SenaxSYS Team,
  GPLv3, как и весь neiro): идиоматичные примеры по каждому языку
  (строки/коллекции/циклы/функции/классы/ошибки/async — где применимо).
- **Выдержки из кода самого проекта** (`code_project.txt`): NASM
  (`asm/p4_builtin.asm`), bash (`tools/hw.sh`), CUDA C++
  (`tools/gpu_probe.cu`), Python-эталон (`examples/xor.py`), Makefile —
 bounded-фрагменты с заголовками.

Это позволяет класть корпус в релизный архив (`make release`) без
лицензионных ограничений. Языки (14 + сам neiro):

| Файл | Язык | Примеры идиом |
|---|---|---|
| code_c.txt | C (C11) | строки, malloc/realloc, struct, битовые операции |
| code_cpp.txt | C++17 | шаблоны, STL, RAII, unique_ptr, move, лямбды |
| code_csharp.txt | C# | record, interface, LINQ, async/await, yield |
| code_asm_nasm.txt | NASM x86-64 | syscalls без libc, циклы, SSE2 (стиль neiro) |
| code_python.txt | Python 3 | type hints, Counter, pathlib, argparse, dataclass-стиль |
| code_bash.txt | bash / POSIX sh | set -euo pipefail, trap, конвейеры, ротация |
| code_perl.txt | Perl | strict/warnings, regex, хэши, ссылки, подпрограммы |
| code_rust.txt | Rust | владение, Option/Result, HashMap, потоки, mpsc |
| code_go.txt | Go | срезы, карты, ошибки %w, горутины, WaitGroup |
| code_js.txt | JavaScript | классы, #private, Map, промисы, async, модули |
| code_ts.txt | TypeScript | интерфейсы, дженерики, union/never, export type |
| code_sql.txt | SQL (SQLite) | DDL, индексы, JOIN, GROUP BY, оконные функции |
| code_lua.txt | Lua | таблицы, метатаблицы, корутины, итераторы |
| code_neiro.txt | neiro (.nr) | mat/matmul, автоград, XOR, строки UTF-8 |
| code_project.txt | mixed | реальный код проекта (asm/sh/cu/py/Makefile) |

## 2. Замеры корпуса (до/после ingest)

| Метрика | До (языковой) | После (mixed) |
|---|---|---|
| chars | 37 059 | **77 087** |
| lines | 1 696 | 3 206 |
| vocab | 115 | **164** (+49) |
| dup_ratio | 2.35% | 9.48% |
| type_token_ratio | 0.003103 | 0.002127 |

- Код: **40 013 символов** (15 файлов, `wc -c` 42 507 байт — кириллица
  в комментариях 2 байта/символ).
- Новые символы (+49): код-пунктуация `{ } < > [ ] ( ) # $ & | ^ ~ \` \ " ; = + * / @ %`,
  цифры `0-9`, заглавные кириллические `Ё Ь Й Щ Ъ Ы Ю` и др.
  Расширение словаря при resume — штатный путь F1.3 (тестирован).
- **dup_ratio 9.5% — естественно для кода** (`}`, `return 0;`, `#include`).
  `clean.nr` (построчная дедупликация) к коду **не применяется**: она
  удали бы легитимные повторяющиеся строки и сломала бы структуру.
- Языковой корпус сохранён: `kokan/data.lang-37k.txt` (копия до ingest) —
  для eval-retention языка.

## 3. Обучение и метрики (честные линии)

- Продолжение лучшей линии x1 (D=32/Dff=128/T=32): `resume` от лучшего
  чекпоинта, `wd=0.001` наследуется, словарь расширяется F1.3.
- **val_loss на mixed-корпусе — новая линия метрики**: другой корпус и
  другая нарезка окон, напрямую с 2.092816/2.0899 (языковые) не сравнима.
- **Retention языка**: `eval.nr <ckpt>/best kokan/data.lang-37k.txt val` —
  тот же корпус и те же окна, что у языковой линии → сравнимо напрямую.
- **Факт 3900 эпох:** mixed `val_loss=2.911089` (V=164, ppl 18.38),
  retention `2.732749` против `2.082717` до продолжения — честное ухудшение
  языковой линии при обучении на коде (замер: `models/neiromantik/retention_lang.txt`).
- **Каноническая модель:** `kokan/weights/neiromantik-max` — единственная
  активная; `-3600`/`code-3900` остались историей. `lineage.txt` доказывает,
  что словарь (174 байт) и история (335 189 байт) базового чекпоинта — точные
  префиксы продолжения, поэтому веса не усреднялись, а продолжились с V=115
  до V=164.
- Ожидания честные: 33k-параметровая char-LM с T=32 учит **стиль и
  структуру** кода (токены, отступы, парность скобок, идиомы), а не
  «программирование». Утверждения о качестве — только по замерам
  (val_loss, retention, примеры генерации), без заявлений о понимании.

## 4. Команды

```sh
make corpus-stats                     # насыщенность mixed-корпуса
make pipeline                         # inbox→ingest→train→info (если появятся новые материалы)
./ni models/neiromantik/eval.nr <ckpt>/best kokan/data.lang-37k.txt val   # retention языка
./ni models/neiromantik/generate.nr <ckpt> "#include" 80 0.8 0 0 42 0 8   # пример генерации кода
make samples NANO_OUT=<ckpt> NANO_SAMPLES='#include|def |fn main|SELECT|let '
```

**Важно:** метрика языковой заморозки (`kokan/model`, линия x1-wd1e-3)
привязана к языковому корпусу 37 059 chars: `make model-check
NANO_DATA=kokan/data.lang-37k.txt`. Mixed `data.txt` даёт другую нарезку
окон — val на нём у языковой модели будет другим (это не регресс весов).

## 5. Результаты прогонов

(заполняется по завершении чанков — числа, знаменатели, способы замера)

## 6. Алгоритмическая лаборатория (`train_lab.nr`)

`models/neiromantik/train_lab.nr` — копия `train.nr` (от коммита `69dc953`)
для экспериментов с алгоритмом обучения. Она **не используется** книжным
долгим прогоном, `make pipeline` или заморозкой модели. Все новые режимы
опциональны: без флагов лаборатория даёт побитово тот же `val_loss`, что и
`train.nr` (проверяется `make test-algo` сравнением metric на одном корпусе).

| Env | Действие | По умолчанию |
|---|---|---|
| `NEIROMANTIK_SEED=n` | seed инициализации весов | 1337 |
| `NEIROMANTIK_ACCUM=B` | накопление B окон на один optimiser step | 1 |
| `NEIROMANTIK_OPT=adamw` | AdamW: первый момент в `V*.nrw`, второй в `S*.nrw`, decoupled `wd`, bias correction; `opt_step` пишется в meta | SGD+momentum |
| `NEIROMANTIK_LS=a` | label smoothing: цель `a/V` для не-целевых классов, `1-a+a/V` для целевого. val считается по жёсткой разметке | 0 |
| `NEIROMANTIK_TIE=1` | `Z = matmul(H, transpose(We))`, отдельный `Wh` не обновляется; в чекпоинт пишется `Wh = transpose(We)` | 0 |
| `NEIROMANTIK_SCHED=cosine` | линейный warmup `NEIROMANTIK_WARMUP=n` эпох, затем half-cosine до `1e-7` (cos считается рядом Тейлора — нативного `cos` в neiro нет) | линейный decay |
| `NEIROMANTIK_ETA=x` | начальный lr (CLI-аргумент имеет приоритет) | 0.05 |

Важно для честности:
- AdamW требует другого порядка lr: с унаследованным от SGD `eta0=0.05`
  модель расходится; рабочий диапазон на тестовом корпусе — ~0.003…0.005.
- Первая реализация AdamW считает `sqrt(v)`/деление построчно через
  `at`/`setat` (в neiro нет elementwise `sqrtm`/`divm`). Это ~30× медленнее
  SGD на том же числе шагов; с `ACCUM=8` число шагов падает в 8 раз.
  Перенос этого цикла в asm-builtin — отдельная задача, не сделанная здесь.
- `relu` в текущем ядре **не записывает узел ленты** (`asm/p4_builtin.asm`,
  `b_relu`), поэтому градиент на `Wf1a/Wf2a` через FFN обнуляется. Это
  предшествующий баг; в этом спринте он не исправлялся, чтобы не менять
  метрики всех существующих линий. Исправление — отдельная задача с
  обязательным пересчётом baseline.

## 7. Экспериментальный GPU helper (opt-in/offline, F4.3)

- `tools/gpu_matmul_daemon.cu` — постоянный CUDA TCP-демон (loopback,
  `127.0.0.1:19777` по умолчанию): инициализирует CUDA один раз (`cudaFree(0)`)
  и обслуживает `NMM1 (M,K,N,A,B:f64) -> NMR1 (ok,kernel_ms,C:f64)` /
  `NME1`. Снимает ~110–160 мс init на вызов по сравнению с per-exec helper
  `tools/gpu_matmul.cu`.
- `tools/gpu_matmul_client.c` — CPU-клиент NRW1↔демон (без CUDA). Сборка:
  `make gpu-daemon`, `make gpu-client`.
- **Не интегрировано** в `train.nr`/`generate.nr`, дефолтный CPU-путь и
  текущие прогоны не меняются. На nano-размерах (`M≈512`) критерий
  `>=1.5×` end-to-end к CPU-f64 с передачами **не выполнен** (CPU ~1.17 мс,
  NEIRO_NCPU=8, профиль p; IPC/копирования/ядро на малых M дороже). Оставлено
  как opt-in/offline инструмент для крупных/пакетных матмулов; ускорение nano
  требует крупноблочного offload с резидентностью данных на GPU. Подробности и
  замеры — `start.md` (2026-11-18).
- Сравнение алгоритмов — только на одних данных/токенах/сиде: `make test-algo`
  проверяет механику, а не качество; качественные выводы — по
  `/tmp/opencode/lab_bench/compare.txt` и журналу `start.md`.
