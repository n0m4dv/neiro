# Промоушен soup_g в канонические веса (2026-12-09, OldLab)

**Решение:** пользователь явно промоутит `soup_g`
(`kokan/weights/neiro-nano-1.5-lm-pass/best`) в каноническую модель
`kokan/weights/neiro-nano-1/best` — «отталкиваться от лучшего».

## Основание

Старый канон `neiro-nano-1/best` (`method=interp-0.7`, эпохи 250/275 от
v0.2-ru) **проваливал** core-гейты (doc/baseline.md, раздел A): dialog
**0/118**, math 0/38, enru LM 0/214 — «инкумбент не проходит наши базовые
критерии». Soup_g проходит все пять core-гейтов и unified ALL_GREEN.
Промоушен заменяет проваливающий канон на реально проходящий.

## Доказательства (свежие, 2026-12-09)

- **5 core-гейтов** (`tools/eval_nano1.sh`, 1 SMT-ядро, `NEIRO_NCPU=1`,
  лог `/tmp/opencode/soupg_promo_gates.log`, RC=0, `NANO1_EVAL DONE`):
  dialog **118/118**, math **38/38**, enru LM **214/214**,
  enru tool **214/214**, mathbench **300/300**.
- **Gate report** (`tools/gate_report.py`): `core=PASS`, `longctx=FAIL`,
  `ready=NO` (артефакт `/tmp/opencode/soupg_promo_report.{json,md}`).
- **Smoke-тест** канона после копирования: `pair_eval_bpe.py
  neiro-nano-1/best dialog.core.txt --limit 3` → exact 3/3 (модель грузится
  и генерит).
- **Целостность:** `diff -r neiro-nano-1.5-lm-pass/best neiro-nano-1/best`
  → побитово идентично (30 файлов).
- **Регрессий нет:** `make test` после промоушена зелёный (RC=0, `test OK`,
  лог `/tmp/opencode/post_promo_test.log`) — все цели, ссылающиеся на
  канонический путь (pair-diag и др.), прошли на новых весах.

## Честные ограничения (не выдаваем желаемое за действительное)

1. **Native long-context FAIL.** Soup_g не обучен на длинный контекст:
   native exact=0 на 512/2048/8192 (research-трек N1–N3 закрыт с FAIL,
   4k receptive field). Продуктовый long-context закрывает
   **retrieval-контроллер Layer A** (unified ALL_GREEN, 0/512/2048/8192/
   12000 exact=1, фаза 73).
2. **Публичный релиз 0.8 остаётся заблокирован.** `make release-check`
   требует native longctx green (`ready = core_ok AND longctx_ok`);
   отчёт = NOT READY. Это **канонический промоушен рабочей базы**, а не
   публичный релиз: версия ядра 0.7.0.5, тег не ставился.
3. **Архитектура не изменилась.** Soup_g и старый канон — обе
   `arch=4block-ffn` (D=256, V=2304), `name=neiro-nano-1`. Формулировка
   «архитектурно устарела» неточна: устарела **линия обучения/весов**
   (interp-0.7 проваливал гейты), а не архитектура. Soup_g = `interp-0.50`
   (интерполяция epoch_75 + epoch_375 двух allmix-чекпоинтов).
4. **Версия 0.7.0.5** — ядро (`ni`, `asm/`) не менялось, bump не требуется.

## Provenance

Soup_g собан из `interp-0.50` чекпоинтов
`/tmp/opencode/allmix_finish3_ckpt/epoch_75` +
`/tmp/opencode/allmix_finish2_ckpt/epoch_375` (источники были в `/tmp` —
эфемерны, уже отсутствуют). **Веса сохранены** в `*.nrw` канонического
каталога (34 МБ, 30 файлов), оптимизатор-state не переносился (по
прецеденту ru_v02). История обучения — в `start.md` (линия allmix / 1.5).

## Действия промоушена

1. Бэкап старого канона: `kokan/weights/neiro-nano-1/best` →
   `kokan/weights/neiro-nano-1_prev_interp07_20261209/` (interp-0.7, 29
   файлов — сохранён как исторический якорь).
2. Копирование весов soup_g → `kokan/weights/neiro-nano-1/best/` (30
   файлов, побитово идентично source).
3. Ссылки не менялись: Makefile (`MODEL_SRC`/`DIAG_MODEL`/`LONGCTX_MODEL`),
   `tools/list_neiro_models.py` (`CANONICAL`), `tools/neiro_probe.nr`,
   `doc/spec.md` уже указывают на путь `kokan/weights/neiro-nano-1/best`
   (путь прежний, содержимое теперь soup_g). `doc/spec.md` критерий
   промоушена (118/38/214/214/300) soup_g соответствует.
4. `doc/baseline.md` обновлён: инкумбент = soup_g (core 5/5 PASS),
   interp-0.7 перенесён в исторические якоря.

## Что НЕ делалось

- Веса в `kokan/` **не коммитятся** (рантайм-каталог, правило проекта).
  Закоммичены только доки/исходники: этот отчёт, `doc/baseline.md`,
  `start.md`.
- Тег/версия не ставились (ядро не менялось; публичный релиз заблокирован
  native longctx).
- Канонический путь `neiro-nano-1/best` не переименовывался.

## Сервер

Если поднят `neiro_serve` с `NEIRO_NANO_MODEL_DIR=kokan/weights/neiro-nano-1/best`
— перечитать веса нельзя на лету без рестарта; при необходимости перезапуск
с тем же `NEIRO_NANO_MODEL_DIR` (путь не изменился).