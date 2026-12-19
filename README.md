# neiro — свободный язык для обучения нейросетей

**neiro** — маленький, прозрачный и полностью свободный язык для обучения
нейросетей на своём ПК: без тяжёлых зависимостей, без ущерба железу,
максимально близко к процессору. Цель проекта — стать **лучшим бесплатным
решением для обучения LLM**, доступным каждому, и довести алгоритмы
построения и обучения нейросетей до уровня, где это действительно так.

Статус на сегодня честный (чистые замеры 19.12.2026: страта OFF, f64,
min из 5, taskset-изоляция; детали — `neiro_vs_python.md`, `start.md`):
**matmul f64 single-core — neiro быстрее Python/NumPy в 2.5–2.9×**
(E-ядро 15.3 vs 5.3 GFLOPS, P-ядро 22.2 vs 8.7; numpy слинкован с
системным cblas 3.12.0), на 8 P-ядрах — паритет со здоровым OpenBLAS
(233 GFLOPS, КПД 0.88, spec R2); **elementwise numpy быстрее в 1.5–3.9×**
(честная слабость); реальные нагрузки: BPE-трен **139×** (побитово
идентичный вывод). neiro выигрывает в **независимости** (один статический
ELF без libc/Python), **детерминизме** (бит-в-бит при `NCPU=1/8/28`) и
**саморасширяемости** (self-hosting `nc.nr`, встроенный reverse-mode
autograd tape — у numpy его нет вовсе). Стратегия — гибрид (D12): neiro =
тренировочный compute-стек, python = eval/обвязка.

## Бенчмарки: neiro vs Python/NumPy (19.12.2026, чистые замеры)

Метод: f64, min из 5 прогонов, taskset-изоляция ядер, страта OFF;
numpy = системный cblas 3.12.0 (НЕ bundled OpenBLAS). Полный отчёт —
[`neiro_vs_python.md`](neiro_vs_python.md); лог и протокол — `start.md`.

| Режим | neiro | numpy | Вердикт |
|---|---|---|---|
| matmul single E-ядро, N=1024 | **15.33 GF** | 5.3 GF | **neiro 2.9×** |
| matmul single P-ядро, N=1024 | **22.15 GF** | 8.7 GF | **neiro 2.5×** |
| matmul 8-core P-pool, N=2048 | **70.1 GF** | 7.3 GF* | neiro 9.6×* |
| elementwise (addm, 3 режима) | 1.8-7.0 мс | **0.5-4.7 мс** | numpy 1.5-3.9× |
| BPE-трен K=512 (побитово идентично) | **2.0 с** | 278 с | **neiro 139×** |

\* numpy 8-core — дефект системной cblas на этой машине (отрицательный
scaling 8.7→7.3), а не потолок OpenBLAS: со здоровым OpenBLAS паритет
(spec R2: neiro 233 GFLOPS/8 P-ядер, КПД 0.88). Разброс neiro 8-core
70-130 GF (clone-per-call variance).

Неальные преимущества: встроенный autograd tape (у numpy нет — manual
backward или torch), zero-dep (один `./ni` приносит вычислительное ядро —
сломанный cblas живое предостережение), self-hosting (`self/nc.nr`
neiro→x86-64). Честные слабости: elementwise, экосистема
(torch/triton/профилеры), языковые западни.

**Текущая версия: `neiro 0.7.0.8 «autograd»`.** Продукт **neiro-product-v1**
(декабрь 2026) — текущий эталон весов **neiromantik-ep87** (core-гейты:
dialog 99/118, math 38/38, enru-LM 214; tool 214 / mathbench 300 — E-ветка
генератора, от весов не зависят) и **longctx**-аддон (S1, длинные контексты:
exact@512/1024/2048). Границы честные (вердикты 19.12): ep87 = MEMORIZER на
свободном тексте — book-val acc 4.97% ≈ униграмный уровень; core-гейты
зелены, но обобщение не выучено исходно; ретрейн по рецепту generalization
(full-window CE, free-text данные, гейт acc>20%) — следующий шаг (`start.md`,
«ПЛАН ДАЛЬНЕЙШЕЙ РАБОТЫ», фазы 0-3). Предшественник core: soup_g
(`neiromantik-1.5-lm-pass`, dialog 118/118 ALL GREEN). Имя семейства моделей —
**neiromantik** (бренд-имя продукта); внутренние имена чекпоинтов и путей
сохранены как есть (`kokan/weights/neiromantik-*`, `models/neiromantik/`).
Подробности — `doc/quickstart_external.md`
и `doc/neiro_product_two_model_v1.md`, цифры и история — `start.md`.

## Лицензия и авторство

Проект **neiro и все его элементы** (исходный код на ассемблере и `.nr`,
сборка, инструменты, документация, модели и скрипты семейства **neiromantik**
(внутренние пути — `neiromantik*`) распространяются
по **свободной лицензии GNU GPLv3** (полный текст — в [`LICENSE`](LICENSE),
<a href="https://www.gnu.org/licenses/gpl-3.0.html">https://www.gnu.org/licenses/gpl-3.0.html</a>).

Автор идеи и начальная разработка — **SenaxSYS, 2026**, при содействии
инструментов **OpenCode**. Атрибуция также приведена в [`NOTICE`](NOTICE).

- **Продукт neiro-product-v1 (запуск):**

  ```bash
  tools/neiro_product.sh core "Привет! Как дела?"   # свободная генерация (greedy)
  tools/neiro_product.sh longctx "$(cat needle.txt)" # игла + filler + cue «Ответ:»
  tools/neiro_product.sh gates core                 # перемерка 5 гейтов
  tools/neiro_product.sh gates longctx              # exact@512/1024/2048
  ```

  Веса (внутренние имена семейства **neiromantik** сохранены):
  `kokan/weights/neiromantik-1.5-lm-pass/best` (core, 34M) и
  `kokan/weights/neiromantik-longctx-s1/best` (longctx, 67M — отдельный
  аддон-бандл). Контракты и метрики — `doc/neiro_product_two_model_v1.md`.
- **v0.7.0.8 «autograd»** (текущая; ветка `v0.2`) — `attn_causal_tiled
  (q,k,v,sc)`: causal-native обучаемая тайловая attention (tape op=17,
  backward flash-пересчётом: T=16384 D=256 fwd+bwd = 0.64 ГБ RSS) —
  curriculum Babata ≥16384; `version()`. Линия 0.7.0.6–0.7.0.7:
  `rowslice(m,r0,n)` (op=15 — строки эмбеддингов, наконец, обучаются) и
  `attn_tiled(q,k,v,mask,sc)` (op=16, режим B кольцо `kv_stride`).
  Линия 0.7.0.0–0.7.0.5: long-context (`attn` tile 512, `matcap`, opt-in
  `gpumatmul` через CUDA-демон), KV-кэш (`generate_kv.nr`, пачки по 512),
  `relu`/`sigmoid` в ленте.
- **v0.6.7.2 «unified model»** (ветка `v0.6`) — фикс autograd-ленты:
  `relu`/`sigmoid` теперь записываются (op 12/13) и имеют backward;
  `gradcheck.nr` проходит в режимах relu и tanh (183/183).
- **v0.6.7.1 «unified model»** — актуализация 0.6.7: web-интерфейс `neiro_serve`, переименование neiro-инструментов (`ollama_*` → `neiro_*`), opt-in/offline GPU matmul daemon+client (F4.3), `examples/ui.nr`, профили/подсказки `profile_e` для гибридных P/E, правило P/E в `start.md`.
- **v0.6.7 «unified model»** (предыдущая в линейке 0.6.x) — бамп после существенных
  изменений 0.6.6 (`codepoints`/`read_text` O(n), Ollama-сервер своей модели,
  исправление `dec_put`) и сведения всех рабочих весов в **одну** модель
  `kokan/weights/neiromantik-max`. Линия: `-3600` (3600 эпох, V=115) →
  `code-3900` (+300 эпох, V=164); полная история сохранена, словарь-base —
  точный префикс нового. Смешанный `val_loss=2.911089`, retention на языковом
  корпусе `2.732749` (честно хуже, чем `2.082717` до продолжения).
  Дефолты `MODEL_SRC`/`freeze_model.sh`/`archive.sh`/Ollama указывают на max;
  `sh tools/merge_model.sh` проверяет преемственность и не усредняет матрицы
  разной формы.
- **v0.6.6 «native net tools»** (предыдущая; ветка `v0.6`) — интерпретатор на **чистом
  ассемблере x86-64** (NASM), без libc: только syscalls Linux, mmap,
  SSE2 и AVX2+FMA (matmul; при `ncpu()>1` — `clone` на N ядер). Ни одной
  внешней зависимости. v0.6.x: envp в `execve`, math/NN builtin (`abs/sqrt/log/floor/ceil/min/max`,
  `relu`/`sigmoid`/`argmax` — скаляр/матрица где применимо), `argmaxrow` (максимум строки), `codepoints(s)` (O(n): UTF-8 → матрица кодовых точек за один проход), `argc/arg/env/exit/pow/round`, текстовые
  примитивы и утилиты (`tostr/itos/tonum/chr`, `read_text` (весь файл, без лимита 1 МиБ) /`write_text/append_text`, `version/lang`);
  0.6.6: `tcp_listen`/`tcp_accept` (нативный сервер, `examples/http_srv.nr`) и
  `json_escape`/`json_get` — оба направления моста Ollama работают **без
  Python**: `emanations`/`upgrade` — neiro → внешняя LLM, а новый
  `tools/neiro_serve.nr` — внешние Ollama-клиенты → **наша** neiromantik
  (`/api/tags`, `/api/version`, `/api/generate`, `/api/chat`).
  Python остался только в сравнительных эталонах `examples/*.py`;
  развивается модель `neiromantik` (char-level LM, train/generate/info, resume, save-best, ingest, опциональный weight decay); подготовлен корпус из 4
   русскоязычных PD-книг (Гоголь, Достоевский, Тургенев, Пушкин; **2 312 389**
   символов; источники и лицензии — `models/neiromantik/BOOKS.md`). Полный перечень
  и контракты — в `doc/spec.md` (актуализация в работе, см. `start.md`).
- Язык создан для описания тензорной математики: матрицы — значения
  первого класса, `matmul`, `tanhm` и т.п. — встроенные слова.
- v0.2: пользовательские `func`/`return`/`break`, научная нотация
  (`1e-3`), строки-значения, `save`/`load` весов (NRW1), `exec`, `seed`.
- v0.2.1: **русский и английский алфавиты** — кириллические имена,
  русские псевдонимы операторов (`пусть`, `печать`, `пока`, `конец`…)
  и **NEIRO-азбука (NAZ)**: `нейро(s)` / `разнейро(s)` / `азбука()`,
  `алфавит_рус()` / `алфавит_англ()` — текст и сами алфавиты в
  собственном виде neiro (`doc/naz.md`).
- v0.4: UTF-8-строки (`slen`/`substr`/`strfind` считают
  кодовые точки, `blen`/`bchr` — байты); скоростная часть цели закрыта
  (matmul: худшая медиана 3.28× от NumPy/OpenBLAS на 2 потоках, цель ≤10×);
  reverse-mode autograd (`tape_start`/`backward`/`grad_of`) — XOR без ручного
  backprop; `softmax`/`crossentropy`/`sum(a,axis)` и broadcast `1×c`/`r×1`
  в `addm`/`subm`/`mulm`; три целевых примера (`examples/xor.nr`,
  `classify.nr`, `transformer.nr`) и таблица в `start.md`; эталоны на
  чистом Python без NumPy (`*_pure.py`) и счёт токенов (tiktoken).
  Итог: по скорости 2.5–5.5× медленнее (цель ≤10×) ✅ (исторический замер
  того этапа; актуальные бенчи — статус в шапке и `neiro_vs_python.md`);
  по краткости **цель не достигнута по обоим знаменателям** — против NumPy+OpenBLAS
  neiro длиннее в 1.5–2.2×, против чистого Python 0.86–1.15× (цель 2–3×
  короче), токенов больше NumPy в 1.22–1.52×.
- v0.3.0: **self-hosting** (`self/nc.nr`, `ni self`, fixed point),
  `naz_run`/`naz_exec`, `dump`/`restore` состояния (NRS1), `freem`/пул
  матриц, нативные `tcp_*`/`http_post`, блочный matmul и 2-way clone
  при `M≥96`.
- Задуман как **саморазвивающийся**: `hint`, `emanations` (мост к
  локальной LLM), `upgrade` (изолированная сборка/тесты/откат) и
  `archive` (самоархивация) — см. `doc/spec.md`.

## Быстрый старт

```bash
make            # собрать ./ni (nasm + ld)
./ni version
./ni examples/hello.nr     # приветствие + мини-бенчмарк
./ni examples/cpu.nr       # ncpu()/cpuinfo(): доступные ядра и ресурсы
./ni examples/functions.nr # func/return/break, рекурсия, строки, 1e-3
./ni examples/azbuka.nr    # русский/английский + NEIRO-азбука (NAZ)
./ni examples/weights.nr   # save/load весов (NRW1) + exec
./ni examples/xor.nr       # обучение 2-2-1 на XOR (autograd, без ручного backprop)
./ni examples/classify.nr  # MNIST-подобная синтетика: 10 классов, softmax + CE
./ni examples/transformer.nr # char-level трансформер (1 блок, 1 голова)
./ni examples/state.nr     # dump/restore состояния (NRS1)
./ni examples/net.nr       # tcp_* + http_post (сервер: ni examples/http_srv.nr 18080)
./ni examples/gc.nr        # freem + переиспользование матриц
./ni examples/train.nr     # обучение + METRIC для upgrade
./ni models/neiromantik/train.nr models/neiromantik/data.txt 500 kokan/weights/neiromantik  # neiromantik v0.002.0002
./ni models/neiromantik/train.nr models/neiromantik/data.txt 50 kokan/weights/neiromantik-x13 new 128 512 128  # ёмкость ×13 (см. make profile)
./ni models/neiromantik/train.nr models/neiromantik/data.txt 50 kokan/weights/neiromantik resume  # дообучение
./ni models/neiromantik/generate.nr kokan/weights/neiromantik "Привет " 80 0.8 16 0.9 42     # temp top_k top_p seed
./ni models/neiromantik/info.nr kokan/weights/neiromantik         # метрики/параметры
./models/neiromantik/auto_train.sh models/neiromantik/data.txt kokan/weights/neiromantik 50     # цикл; ёмкость по объёму корпуса+памяти, wd=0.001
./models/neiromantik/auto_train.sh --plan models/neiromantik/data.txt /tmp/nano 50            # только показать выбранный план
./models/neiromantik/auto_train.sh --chunks 3 models/neiromantik/data.txt kokan/weights/neiromantik 50  # 3 чанка и стоп
./models/neiromantik/pipeline.sh models/neiromantik/data.txt kokan/weights/neiromantik 50      # inbox→ingest→(опц. clean)→train→info
./models/neiromantik/pipeline.sh --clean --chunks 3 models/neiromantik/data.txt kokan/weights/neiromantik 50  # обучить на очищенной копии
./models/neiromantik/auto_train.sh --config models/neiromantik/run.conf.sample --plan   # параметры из KEY=VALUE файла
./models/neiromantik/pipeline.sh --config kokan/my-run.conf                              # то же для всего цикла
./ni bench                 # matmul 64..512 × N=1..ncpu, медиана 5 + [min..max], pool h/mi
NEIRO_NCPU=1 ./ni bench    # то же на одном ядре (проверка масштабирования)
./ni self                  # компилятор/self-hosting (fixed point)
make hw                    # отчёт о железе: модель, P/E, SMT, кэш, RAM, GPU, профили N
make profile               # советник: профили bench (p/physical/logical), ёмкость nano, GPU
make prof                  # профиль фаз обучения nano (data/fwd/bwd/norm/upd/metric/val)
make runs                  # таблица прогонов обучения nano (лучший val_loss первым)
make info                  # метрики/архитектура чекпоинта (NANO_OUT=... по умолчанию kokan/weights/neiromantik)
./ni models/neiromantik/eval.nr kokan/weights/neiromantik/best   # loss/ppl/acc без обучения (как val_loss)
make eval-cmp NANO_DIRS="DIR1 DIR2"   # сравнить чекпоинты: таблица, лучший loss первым
make eval-freeze                       # зафиксировать val-хвост корпуса в kokan/eval/ (+ manifest)
make eval-fixed NANO_OUT=.../best      # оценить на замороженном наборе (split=all)
make model-freeze          # собрать модель с замороженными весами в kokan/model/ (+ manifest sha256)
make model-verify          # сверить хэши весов с manifest без записи
make model-check           # verify + eval из замороженной модели (сверка с metric.txt)
sh tools/merge_model.sh    # пересобрать единую neiromantik-max из lines -3600 + code-3900
make gen                   # генерация: make gen NANO_PROMPT="Привет" NANO_STEPS=80 NANO_TEMP=0.8
make samples               # детерминированные примеры генерации по фиксированным промптам (сравнение чекпоинтов)
make plan                  # что выберет auto_train (ёмкость/wd/снимки) и выйти
make train                 # цикл auto_train: fresh/resume чанками, ёмкость по корпусу
make ingest                # забрать материалы из models/neiromantik/inbox в data.txt
make pipeline              # inbox→ingest→train (1 чанк)→info; повтор без изменений пропускается
make pipeline-clean        # то же, но обучение на очищенной копии kokan/data.clean.txt
make data-clean            # чистка/дедупликация корпуса → kokan/data.clean.txt
make corpus-stats          # замер насыщенности корпуса (chars/дубли/vocab), ничего не меняет
make gpu                   # CUDA-проба: f32/f64 GEMM (нужны nvcc + GPU NVIDIA)
make release               # чистый релиз: git-project/neiro_<ver>._<ts>/ (каталог на релиз: tar.gz + sha256)
make test                  # всё сразу
make test-algo             # алгоритмическая лаборатория: флаги ACCUM/OPT=adamw/LS/TIE/SCHED
# F2.4: проверка градиентов конечными разностями (tiny, без обучения):
#   ./ni models/neiromantik/gradcheck.nr tanh   # лента/backward end-to-end (OK)
#   ./ni models/neiromantik/gradcheck.nr        # боевой relu: известный пробел ленты
```

Своя LLM через Ollama-совместимый API (обратное направление моста):

```bash
NEIROMANTIK_MODEL_DIR=kokan/weights/neiromantik-pd/best \
  ./ni tools/neiro_serve.nr 11434
curl -s http://127.0.0.1:11434/api/tags
curl -s -X POST http://127.0.0.1:11434/api/generate \
  -H 'Content-Type: application/json' \
  -d '{"model":"neiromantik","prompt":"Привет","num_predict":40}'
curl -s -X POST http://127.0.0.1:11434/api/chat \
  -H 'Content-Type: application/json' \
  -d '{"model":"neiromantik","messages":[{"role":"user","content":"Привет"}]}'
```

Переменные: `NEIROMANTIK_MODEL_DIR` (каталог с `vocab.txt` и `*.nrw`),
`NEIRO_SERVE_AUTO`, `NEIRO_NI`, `NEIRO_OLLAMA_MODEL`, `NEIRO_OLLAMA_PORT`,
`NEIROMANTIK_STEPS`, `NEIROMANTIK_TEMP`, `NEIROMANTIK_TOP_K`, `NEIROMANTIK_TOP_P`,
`NEIROMANTIK_SEED`.
Сервер loopback, один запрос на соединение, генерация синхронная;
`stream:true` принимается, но ответ приходит одним JSON с `done:true`.
Проверка: `./ni tools/neiro_probe.nr 11434` (входит в `make test`).

Без `NEIROMANTIK_MODEL_DIR` и `NEIRO_SERVE_AUTO=1` сервер стартует в режиме
**выбора модели**: `GET /` — страница выбора (`tools/neiro_select.html`),
`GET /api/models` — найденные чекпоинты, `POST /api/select {"path":"..."}`
включает модель; до выбора `/api/tags`/`/api/generate`/`/api/chat` → `503`.
После выбора `GET /` — веб-чат (`tools/neiro_chat.html`), `/tools` — страницы
инструментов, `POST /api/tools/run` — быстрые запуски с таймаутом 120 с,
`/api/sessions` — хранение сессий чата. Контракты — `doc/spec.md` §7.

Инструменты саморазвития (локально, без сети):

```bash
./ni upgrade               # снапшот + изолированная сборка/тесты + откат
./ni upgrade "добавь relu" # + запрос патча у Ollama (если запущена)
./ni emanations "обучить xor"  # мост к локальной LLM + fallback hint
./ni archive               # archives/neiro_<ts>.tar.gz (+ sha256)
./ni archive --restore archives/neiro_<ts>.tar.gz
./ni archive --release     # релиз для внешнего пользователя: артефакты в
                           # каталог на релиз $NEIRO_GIT_PROJECT/neiro_<ver>._<ts>/
                           # (NEIRO_GIT_PROJECT — другая папка, NEIRO_RELEASE_MODEL —
                           #  другой чекпоинт с best/): исходники, примеры, инструменты,
                           # доки (README/start.md), лицензия, agent-заметки, ni,
                           # лучшая модель с открытыми весами (best/ + kokan/model);
                           # без promt.txt, бэкапов, снапшотов и *.o
```

## Пример: обучение на XOR

```text
# neiro: обучение 2-2-1 на XOR через reverse-mode autograd
let X = mat(4, 2,  0,0,  0,1,  1,0,  1,1)
let Y = mat(4, 1,  0, 1, 1, 0)
let W1 = random(2, 2, 1.0)
let W2 = random(2, 1, 1.0)
...
while epoch < max_epoch
    tape_start()
    let Z1 = addm(matmul(X, W1), matmul(ones(4, 1), B1))
    let H1 = tanhm(Z1)
    ...
    backward(L, ones(4, 1))
    let W1 = subm(W1, scalem(grad_of(W1), eta))
    ...
end
```

## Структура репозитория

```
start.md        трекер задач: решено / в работе / план на сессию
doc/spec.md     спецификация языка neiro (главный документ)
doc/naz.md      NEIRO-азбука (NAZ): русский + английский алфавиты
asm/            исходники ассемблерной реализации (NASM)
examples/       примеры программ на neiro
models/         neiromantik (char-level LM: train/generate/info, clean, auto_train, data)
tools/          upgrade.sh, llm_patch.nr, emanations.sh/emanations.nr (мост
                neiro -> внешняя LLM), neiro_serve.nr/neiro_probe.nr
                (внешние клиенты -> своя neiromantik), fetch_books.py,
                archive.sh, self.sh,
                hw.sh (CPU/RAM/GPU), profile.sh (профили+ёмкость),
                prof.sh (фазы обучения nano), runs.sh (реестр прогонов), gpu.sh/gpu_probe.cu
kokan/          снапшоты состояния/весов при upgrade
tochka_sborki/  изолированные сборки (build + tests)
dubli/          проверенные артефакты и восстановленные архивы
archives/       самоархивы neiro_<ts>.tar.gz
Makefile        сборка и тесты
```

## Дорожная карта

- **v0.2 ✅** — `func`/`return`/`break`, `1e-3`, строки-значения,
  `save/load` (NRW1), `exec`, `seed`, AVX2+FMA matmul, `bench`,
  каркасы `upgrade`/`emanations`/`archive`.
- **v0.2.1 ✅** — русский и английский алфавиты, кириллические имена,
  русские псевдонимы операторов, NEIRO-азбука (NAZ).
- **v0.3 ✅** — компилятор `self/nc.nr` + self-hosting, `naz_run`/`naz_exec`,
  `dump`/`restore`, `freem`/пул, `tcp_*`/`http_post`, блочный matmul + clone.
- **v0.4** — цель: обучение в 2–3 раза короче чистого Python (без NumPy)
  и не медленнее 10× от NumPy; дополнительно — меньше токенов, чем у
  NumPy. UTF-8 строки ✅, скоростная часть (matmul) ✅ (медиана до 3.28× от
  NumPy на 2 потоках), autograd ✅, G3 ✅ (`softmax`/`crossentropy`/
  `sum(a,axis)`, broadcast), G4 ✅ по замерам: три примера, NumPy- и
  pure-Python-эталоны, токены.
  **Итог: скорость 2.5–5.5× < 10× ✅; краткость ❌ по обоим знаменателям**
  (против чистого Python 0.86–1.15×, токенов в 1.22–1.52× больше).
  v0.4 закрыт как есть (`start.md` §3, шаг 6).
- **v0.5 ✅ «resources, N-way matmul, honest denominator»** — ресурсы машины
  (`ncpu()`/`cpuinfo()`), параллелизм `matmul` на `N` эффективно доступных
  ядер, честный знаменатель OpenBLAS при том же `N`, `bench` печатает
  `eff=speedup/N`. На однородных P-ядрах i7-14700K критерий выполнен:
  M=512, N=8 — 7.03×, КПД **0.88** (медиана 3 прогонов). На полном
  28-поточном гибриде (16 SMT + 12 E-ядер) масштабирование падает:
  N=28 — КПД ~0.35; это **ограничение железа**, критерий не менялся.
  Краткость v0.4 не пересматривается.
- **v0.6 ✅ «фактическое железо и ёмкость»** — ветка `v0.6`; диагностика
  CPU/RAM/GPU (`make hw`), советник по профилям и ёмкости (`make profile`),
  CUDA-проба (`make gpu`), единая модель `neiromantik-max`, `neiro_serve` —
  Ollama-совместимый API для своей модели (`/api/generate`, `/api/chat`,
  выбор модели на лету).
- **v0.7.0 ✅ «long-context» + продукт** — ветка `v0.2`: tiled `attn`
  (память O(T) вместо O(T²)), `matcap`-преflight, opt-in `gpumatmul`
  (CUDA-демон, tape op=1), KV-кэш-генерация, `rowslice` (0.7.0.6, op=15),
  `attn_tiled` (0.7.0.7, op=16), `attn_causal_tiled` (0.7.0.8, op=17
  flash-backward T≥16384); **neiro-product-v1** — модели (core +
  longctx S1), полные гейты, релиз с продуктовой моделью.
- **v1.0** — self-hosting, `upgrade` с обучением весов, нативный
  LLM-клиент, профилировщик.

Подробнее — в `doc/spec.md` и `start.md` (что делать следующей сессией).

Примечание: `ni ui [ru|en] [once|watch] [target_epochs]` запускает `examples/ui.nr` (скрипт включён в репозиторий; по умолчанию `once`, `target_epochs` — цель эпох чанка для темп/ETA).

## Разработка

Проект развивается итеративно: приоритет — neiro-native реализация (`.nr` и `asm/` без libc), честные замеры на фактическом железе (`make hw`) и малые проверяемые шаги с фиксацией в `start.md`.

Разработка ведётся с использованием [opencode](https://opencode.ai) (AI-ассистент для работы с кодом) в рамках сессий по улучшению языка, рантайма и модели `neiromantik`.
