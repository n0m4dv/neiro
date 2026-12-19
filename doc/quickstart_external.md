# neiro — быстрый старт для внешнего пользователя

**neiro 0.7.0.6 «autograd»** · продукт **neiro-product-v1** (двухмодельный;
имя семейства моделей — **neiromantik**) · лицензия **GPLv3** (бесплатно для
всех) · авторство: SenaxSYS, при содействии OpenCode (NOTICE).

neiro — маленький свободный язык для обучения нейросетей на своём ПК:
один статический ELF-бинарник **без libc, без Python, без рантаймов**;
детерминизм (результаты побитово воспроизводимы); self-hosting (компилятор
`self/nc.nr` написан на neiro). Честная цена: по скорости матричных операций
neiro уступает Python/NumPy в 1.3–5.5× — ценность проекта в независимости,
прозрачности и обучаемости на своём железе без чужих зависимостей.

---

## 1. Установка и запуск (2 минуты)

Распакуйте релиз (если он разбит на части — см. §6):

```bash
tar -xzf neiro_0.7.0.6._<ts>.tar.gz   # или: cat neiro_*part* > release.tar.gz
cd neiro
```

Бинарник `./ni` уже собран и лежит в корне. Проверка контракта (рекомендуется):

```bash
make test    # версия, корпус-гейты, примеры, eval — зелёный = всё живо
```

Пересборка из исходников (нужны только `nasm` и `ld`, libc не нужна):

```bash
make         # cat asm/p*.asm > asm/ni.asm && nasm && ld -o ni
./ni version # neiro 0.7.0.6
```

## 2. Продукт: две модели (neiro-product-v1)

Продукт — **две отдельные верифицированные модели** семейства **neiromantik**;
у каждой своя ниша и своя цена (честные метрики, перемерены 2026-12-11
канон-генератором). Внутренние пути чекпоинтов сохранены:
`kokan/weights/neiromantik-*`:

### core — свободная генерация (чат, ответы, math/LM-задачи)

- Веса: `kokan/weights/neiromantik-1.5-lm-pass/best` (soup_g, ~34 МБ).
- Запуск:

```bash
tools/neiro_product.sh core "Привет! Как дела?"        # [steps], дефолт 64
```

- Гейты: dialog **118/118**, math **38/38**, enru-LM **214/214**,
  enru-tool **214/214**, mathbench **300/300** — ALL GREEN.
- Граница (не обещаем): длинный контекст — **0/3 FAIL**; для длинного
  контекста есть вторая модель (ниже). Свободный чат — её ниша, не её.
- Декодирование каноническое greedy: temp=0, topk=0, topp=0, seed=-1.

### longctx — длинные контексты (иголка в стоге сена)

- Веса: `kokan/weights/neiromantik-longctx-s1/best` (S1/epoch_20, ~67 МБ) —
  отдельный аддон-бандл (запросите у поставщика или соберите из репозитория).
- Запуск — промпт **в обучающем формате**: иголка (факт для поиска) +
  filler-текст + cue «Ответ:»:

```bash
tools/neiro_product.sh longctx "$(cat needle.txt)"    # промпт с «Ответ:\" в конце
```

- Гейты: exact@512/1024/2048 = **1/1/1** (prefix 38), LONGCTX_GATE PASS
  на продуктовой копии весов.
- Граница (честно): свободный чат модель **не обучалась** (core-гейты на ней
  стёрты: 1/118, 0/38, 0/214) — не используйте её для диалога; используйте
  core-модель для диалога, longctx — только для формата «найти иголку».

Обе модели — BPE-токенизация (ру + англ), merges: `kokan/ru_v02/ids/merges.txt`
(в релизе лежит и по дефолтному пути `kokan/bpe.merges.v2`).

## 3. Сервер для других приложений (Ollama-совместимый API)

```bash
NEIROMANTIK_MODEL_DIR=kokan/weights/neiromantik-1.5-lm-pass/best \
  ./ni tools/neiro_serve.nr 11434
# API: /api/tags /api/generate /api/chat /api/current /api/select
# веб-чат и выбор модели: http://127.0.0.1:11434/
```

Чистый neiro (tcp/http/json builtin'ы), без Python; клиенты: `ollama`,
Open WebUI, curl.

## 4. Язык neiro: писать и обучать

- **Компактный справочник**: `doc/neiro_lang_ref.md` — синтаксис, канон
  autograd-рецепта, builtin-таблицы, 14 граблей из lineage. Начните с него.
- **Полная спецификация**: `doc/spec.md` (контракты, форматы NRW1/NRS1, NAZ).
- **Канон-примеры**: `examples/xor.nr` (обучение сети через autograd),
  `examples/train.nr`, `examples/transformer.nr`, `examples/classify.nr`.
- Мини-рецепт обучения:

```
tape_start()                      # прямой проход пишется в ленту
  let H = tanhm(addm(matmul(X,W), B))
  let L = scalem(mulm(subm(H,Y), subm(H,Y)), 1/n)
backward(L, ones(n,1))            # обратный проход
let W = subm(W, scalem(grad_of(W), eta))   # шаг градиента
```

- Обучение: `./ni examples/xor.nr` — работает на любом CPU; `NEIRO_NCPU=8`
  ограничивает ядра; детерминизм через `seed(n)`.

## 5. Железо и честные ожидания

- Тренинг CPU-only (P-ядра; на гибридных CPU ограничивайте пул через
  `NEIRO_NCPU` и taskset). GPU-путь opt-in (CUDA-демон, `make gpu-daemon`).
- Модели — нано-масштаба (~34/67 МБ весов): это демонстраторы зрелости
  языка и методики (гейты, честный лог, lineage), а не GPT-претензии.
- Скорость: matmul 1.3–5.5× медленнее NumPy/OpenBLAS; зато ноль зависимостей
  и побитовый детерминизм. Подробности — README.md и start.md.

## 6. Если релиз разбит на части

Канал доставки мог разбить архив на части <10 МБ. Сборка:

```bash
cat neiro_0.7.0.6._<ts>.tar.gz.part* > neiro_release.tar.gz
sha256sum -c neiro_release.tar.gz.sha256   # или сверьте с .sha256 рядом
tar -xzf neiro_release.tar.gz
```

Порядок частей важен (суффиксы .part00, .part01, …). Целостность каждой
части — её `.sha256` рядом.

## 7. Куда смотреть дальше

| Вопрос | Документ |
|---|---|
| Как писать на neiro | `doc/neiro_lang_ref.md`, `doc/spec.md` |
| Что верифицировано и чем | `start.md` (фазы), `doc/neiro_product_two_model_v1.md` |
| Метрики продукта | `doc/neiro_product_two_model_v1.md`, фаза 95 start.md |
| Процесс релиза | `doc/release-process.md` |
| История языка | `doc/algorithm-evolution-v07.md` |

**Честный принцип проекта**: FAIL остаётся FAIL, PASS доказывается гейтами,
красивый лог без метрики не считается. Все цифры выше — перемеренные,
с логами и SHA256.