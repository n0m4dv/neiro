# Пользовательский релиз-кандидат 0.7.0.5

Дата: 2026-12-03. Версия ядра: `neiro 0.7.0.5 «long-context»`.

Это **релиз-кандидат**, а не финальный PASS-релиз. Он подготовлен потому,
что в `git-project/` лежали только архивы `0.7.0.0`. Канонические веса
`kokan/weights/neiro-nano-1/best` и версия ядра не перезаписывались.

## Что в архиве

Архив: `git-project/neiro_0.7.0.5._*.tar.gz` + `.sha256` (36 МБ).

- Исходники: `asm/`, `self/`, `examples/`, `tools/`, `models/`, `doc/`,
  `Makefile`, `README.md`, `start.md`, `LICENSE`, `NOTICE`, собранный `ni`.
- Заморозка `kokan/model/` и `kokan/weights/progression.txt`.
- BPE-словарь `kokan/ru_v02/ids/merges.txt` и его копия по дефолтному
  пути `kokan/bpe.merges.v2`, иначе `generate_v2.nr` не может кодировать
  текст без ручного `NEIRO_NANO_BPE_MERGES`.
- Модель с открытыми весами:
  `kokan/weights/neiro-nano-1.5-lm-pass/best/` — это `soup_g`
  (усреднение `finish3/epoch_75` и `finish2/epoch_375`, α=0.5).
- Контрольная сумма `.sha256` рядом с архивом.

## Честные гейты модели

| гейт | результат |
|---|---:|
| dialog | **118/118** |
| math | **38/38** |
| enru LM | **214/214** |
| enru tool | 214/214 |
| mathbench | 300/300 |
| longctx 512/2048/8192 | **0/3, FAIL** |

LM-гейты у этой модели впервые замкнулись одновременно (лог
`/tmp/opencode/verify_soup_g.log`). Long-context retrieval не пройден:
модель не проходила длинное обучение. Замер `soup_g` на
`512/2048/8192` — `exact=0/3`, `LONGCTX_GATE FAIL`
(`/tmp/opencode/longctx_gate_soup_g.tsv`). Поэтому `release_check` по
контракту проекта остаётся **FAIL**, а не PASS:
`/tmp/opencode/release_check_0.7.0.5.md`.

## Почему это не промоушен

`soup_g` остаётся в `/tmp/opencode`; каноническая
`kokan/weights/neiro-nano-1/best` не тронута. Архив — локальный
релиз-кандидат для просмотра и ручной проверки, не push и не замена
канонической модели. Промоушен — только отдельным явным решением
пользователя после зелёного longctx-гейта.

## Как запустить из архива

```bash
tar -xzf neiro_0.7.0.5._*.tar.gz
cd neiro
make
./ni version
./ni models/neiromantik/generate_v2.nr \
  kokan/weights/neiro-nano-1.5-lm-pass/best "Привет" 20 0.7 40 0.95 42 1.1 3
```

## Статус v5

Архитектура v5 (реальная глубина + ALiBi) проверена диагностикой на одном
longctx-окне, но 250-эпоховый ретрейн ещё идёт. Веса v5 в релиз-кандидат
не включены. Их результат будет отдельным кандидатом, а не заменой этого
архива.
