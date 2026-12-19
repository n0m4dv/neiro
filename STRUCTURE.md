# STRUCTURE.md — каноническая структура проекта neiro / neiromantik

> Физический layout репозитория: что где лежит, что коммитится, что никогда.
> Глубокая архитектурная карта (язык/модель/обучение/гейты/инференс/данные) —
> в `neiro_plan/02_architecture_map.md`. Правила — `AGENTS.md`. Этот файл —
> про папки. Актуально на 16.12.2026.

## Как читать

- **КОММИТЯЩИЕСЯ** — исходники/докы/тесты, живут в git, переносимы при клоне.
- **НИКОГДА НЕ КОММИТЯТСЯ** — живые данные/веса/артефакты сборки/релизы;
  могут быть в рабочем дереве (dirty),но в индекс не попадают (см. `.gitignore`
  и `AGENTS.md` «Коммиты»).

---

##КОММИТЯЩИЕСЯ части (исходники и доки)

| Путь | Что | Назначение |
|---|---|---|
| `tools/` | скрипты (.nr/.py/.sh), 153 файла | обучение, гейты, данные, инференс, ресёрч. Канон-трейнер `train_v4_chainfix_rs.nr`, микс-билдеры `interleave_mix.nr`/`concat_book.nr`, гейт-обвязка `j1_core_watch.sh`/`eval_nano1.sh`/`unified_gate.sh`, `gates_candidate.py`, `longctx_eval.py` |
| `examples/` | демо-скрипты (.nr), 36 файлов | примеры на языке; `attn_builtins.nr` (демо builtin-ов 0.7.0.7-.8); `matmul_parallel_matrices/` (канон. тестовые матрицы + README) |
| `doc/` | техническая документация, 102 файла | `spec.md` (полная спецификация языка), `neiro_lang_ref.md` (шпаргалка + грабли), `tools_reference.md` (справочник тулзов), `t245760-design.md` (режим B sliding KV), `start-archive-*.md` (архив истории) |
| `plan/` | план-файлы этапов Babata, 6 файлов | `00_babata_identity_DONE`, `01_..._reshard_DONE`, `02_babata_curriculum`, `03_babata_acceptance`, `README` (реестр), `research_algorithms.md` |
| `neiro_plan/` | технологическая карта прогресса, 8 файлов | `README`, `MANIFEST.yaml` (машиночит. индекс), `01_mission_rules`, `02_architecture_map`, `03_progress_timeline`, `04_decisions_log`, `05_reproducibility`, `06_current_state` |
| `models/neiromantik/` | генераторы модели, 74 файла | `generate*.nr` (KV-кэш, tiled), `gradcheck.nr` (контракт backward), линейные веса-скрипты |
| `self/` | self-hosting компилятор | `nc.nr` (neiro→x86-64); требует `asm/rt_self.asm`; версионный контур |
| `Makefile` | сборка + регрессии | `make test` (интерпретатор+алго), `make test-algo`, `make release` |
| `AGENTS.md` | постоянные инструкции сессий | правила: гейт-культура, ресурсы, коммиты, версионный контур, .nr-политика |
| `start.md` | единая память проекта | трекер, фазы 33→118+, handoff, статус |
| `STRUCTURE.md` | этот файл | канон папочного layout |
| `LICENSE`, `NOTICE` | лицензии | юр. текст |
| `.gitignore` | игнор-политика (коммитящаяся, переносима) | never-commit + артефакты |
| `.opencode/` | конфиг opencode | настройки сессий/моделей |

## НИКОГДА НЕ КОММИТЯЩИЕСЯ части (живые данные / артефакты)

| Путь | Что | Почему не в git |
|---|---|---|
| `kokan/` | данные/веса/прогоны (92G): `books/`, `book_stream*/`, `runs/`, `weights/`, `ru_v02/`, `model/` | живые, огромные, in-flight; часть files исторически трекана (93), но ИЗМЕНЕНИЯ не коммитятся |
| `git-project/` | индекс релизов (280M): `neiro_<версия>._<ts>/`, аддоны, `INDEX.txt` | бинарные релизы; кладётся `make release`/`ni archive --release` |
| `archives/` | архивы старых прогонов (11G) | тяжёлые исторические данные |
| `tochka_sborki/` | сборочные точки (7.6M) | промежуточные сборки |
| `Qwen4/` | внешние веса/данные | never-commit (AGENTS.md) |
| `ni` | бинарник интерпретатора (0.7.0.8) | артефакт сборки; исторически трекан, но не перезаписывать в коммитах во время прогонов |
| `asm/ni.o`, `asm/ni.asm` | объектник/ассемблер `ni` | артефакты сборки `make` |
| `tmp/`, `dubli/` | временное / цель `ni archive --restore` | scratch; `dubli/` воссоздаётся `archive.sh` (`mkdir -p`) |
| `__pycache__/`, `*.pyc` | python cache | regenerable |
| `*.log` | логи | regenerable |

> Примечание: `asm/p1_head.asm`…`p5_io.asm`, `asm/rt_self.asm` — **коммитятся**
> (исходники интерпретатора/self-hosting), не игнорятся. Игнорятся только
> `ni.o`/`ni.asm`/`*.o`.

---

## Что куда класть (правила раскладки)

- **Новый скрипт обучения/гейта/данных** → `tools/`.
- **Демо новой возможности языка** → `examples/` (+ если новый builtin —
  версионный контур: tools/examples/doc/self синхронно, см. `AGENTS.md`).
- **Спецификация/справочник языка или тулзов** → `doc/`.
- **План нового этапа Babata** → `plan/NN_имя.md` (завершён → `_DONE` в имени).
- **Фиксация прогресса/решений/воспроизводимости** → `neiro_plan/`.
- **Генератор/контракт модели** → `models/neiromantik/`.
- **Данные/веса/прогон** → `kokan/` (не коммитить).
- **Релиз** → `git-project/` (не коммитить; `make release`).
- **Временные артефакты** → `/tmp/opencode/` (вне репо), не в корень.

## Инварианты раскладки

1. **Корень чист от данных.** Никаких `*.nrw`/матриц/логов в корне репо —
   только исходники/доки. Тестовые матрицы → `examples/matmul_parallel_matrices/`
   (кейс 16.12: `matmul_parallel.nr` без аргумента засорял корень; дефолт
   теперь ведёт в fixtures).
2. **Одна каноническая цель для инструмента.** Общие инструменты (прокси,
   обёртки) — в одном каталоге, не размазывать (AGENTS.md «Общие инструменты»).
3. **Never-commit — через `.gitignore` (переносимо) + правило «не коммитить
   изменения» для уже треканых** (`ni`, `README.md`, `asm/ni.o`, `asm/ni.asm`,
   часть `kokan/*`). `.git/info/exclude` — только локальные дополнения.
4. **Доки актуальны.** При смене layout/структуры — обновить `STRUCTURE.md`,
   `neiro_plan/`, `AGENTS.md` (коммит вместе с изменениями).

---

## Дерево (сводка)

```
neiro/
├── AGENTS.md            # правила сессий          [commit]
├── STRUCTURE.md         # этот файл               [commit]
├── start.md             # единая память           [commit]
├── Makefile             # сборка+тесты            [commit]
├── LICENSE NOTICE       # лицензии               [commit]
├── .gitignore           # never-commit политика  [commit]
├── .opencode/           # конфиг opencode         [commit]
├── tools/               # скрипты (153)           [commit]
├── examples/            # демо (36) + fixtures    [commit]
├── doc/                 # доки языка/тулзов(102)  [commit]
├── plan/                # план Babata (6)         [commit]
├── neiro_plan/          # тech-карта (8)          [commit]
├── models/neiromantik/ # генераторы (74)         [commit]
├── self/nc.nr           # self-hosting компилятор [commit]
├── asm/                 # p*.asm+rt_self.asm[commit]; ni.o/ni.asm[no]
├── kokan/               # данные/веса/прогоны     [NO commit, 92G]
├── git-project/         # релизы                  [NO commit, 280M]
├── archives/            # архивы                  [NO commit, 11G]
├── tochka_sborki/       # сборочные точки         [NO commit]
├── Qwen4/               # внешние данные          [NO commit]
├── ni                   # бинарник 0.7.0.8        [NO commit]
└── README.md            # продукт-v1 вариант (a)  [NO commit изменений]
```