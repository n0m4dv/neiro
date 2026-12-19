# Context-watch plugin (OpenCode V2) — реализация и вердикт (2026-12-11)

Миссия преемника (фаза 96 start.md): OpenCode-плагин монитора контекста,
живущий в сервере (harness), а не в контекстном окне модели.

## Что построено

`.opencode/plugins/context-watch/` (авто-загрузка сервером):

- `package.json` — зависимость `@opencode/plugin` 2.5.0 (точная версия локального
  opencode v2.5.0); `package-lock.json` закоммичен (воспроизводимость).
- `index.ts` — плагин `neiro.context-watch`:
  - Хук `ctx.session.hook("context", ...)` — каждый модельный вызов agent-loop.
  - Мера занятости: `tokens.input + tokens.cache.read` ПОСЛЕДНЕГО
    assistant-сообщения сессии (`ctx.session.context()`), знаменатель —
    `Model.Info.limit.context` модели (кэш; фолбэк — конфиг, 262144).
  - `>= warnPct` (92%) -> `ctx.session.synthetic()` — сообщение прямо в сессию:
    «зафиксируй состояние в start.md, закоммить».
  - `>= handoffPct` (94%) -> native handoff: `ctx.session.create()` +
    `ctx.session.prompt()` с самовосстанавливающимся текстом
    (`/tmp/opencode/handoff_auto_prompt.txt`, общий с bash-вотчером),
    модель преемника — strata; ПЕРЕД этим `touch /tmp/opencode/handoff.lock`
    (координация с bash-вотчером, TTL 1800 с).
  - Компактоустойчивость: при падении занятого % ниже порога флаги WARN/HANDOFF
    сбрасываются (урок фазы 96: harness-компакция 219K->30K). Флаги персистятся
    в `ctx.storage` по сессиям (`state/<sessionID>`).
  - DRY-RUN режим (`dryRun`): только лог «вызвал бы WARN/HANDOFF», без действий.
  - Сабагентские сессии (parentID != null) не мониторятся (handoff из них —
    ошибка, WARN — шум).
  - Ошибка монитора никогда не ломает модельный вызов (всё в try/catch, лог ERROR).
- `config.json` — пороги/пути/режим (приоритет: ctx.options > config.json > дефолты).
  Боевое состояние: `dryRun=false, warnPct=92, handoffPct=94`.
- Лог: `/tmp/opencode/context_watch_plugin.log` (+ console в серверный лог),
  хартбит ALIVE каждые 10 наблюдений.

## Сверка полей с живой схемой (принцип фазы 96: не доверять доке одна)

Сверено по `node_modules/@opencode/plugin@2.5.0/dist/*.d.ts` и
`@opencode/schema`, `@opencode/client`:

- `TokenUsage.Info = { input, output, reasoning, cache: { read, write } }` —
  assistant-сообщение несут `tokens?` именно в такой форме; метрика
  input+cache.read = /status prompt_tokens движка (верифицировано фазой 96).
- `SessionContext` (хук "context"): `{ sessionID, model: Model.Ref, system,
  messages, options, agent, tools }`; `messages` — AI SDK-формат БЕЗ токенов,
  поэтому токены берутся из `ctx.session.context({sessionID})` (stored-сообщения).
- `SessionCreateInput` {title?, model?: {id, providerID}}, `SessionPromptInput`
  {sessionID, text}, `SessionSyntheticInput` {sessionID, text},
  `SessionInfo.parentID?`, `ModelInfo.limit.context` — формы подтверждены.
- Хук асинхронный разрешён (`Promise<void> | void`); регистрация возвращает
  `Registration.dispose()`.

## Тесты (порядок по миссии: dry-run первый)

Песочница: `/tmp/opencode/plugin-test/` (отдельная локация, свои пороги/лог/lock,
чтобы не трогать боевые артефакты).

1. **Пороги 10%/11% при maxCtx=50000 (5K/5.5K токенов):** замер 4866 = 9.73% —
   НЕ дотянуло до 10% на 134 токена (честно: хук работал, порог был выше пробы).
   Понижено до 5%/6%.
2. **Dry-run 5%/6%:** PASS — ALIVE + «DRY-RUN: вызвал бы WARN» + «вызвал бы
   HANDOFF» в логе; хук реально ловит токены (4866/50000).
3. **Live 5%/6% (боевые действия):** PASS —
   - WARN: synthetic отправлен в сессию; модель REАГИРОВАЛА (сделала git init +
     start.md + коммит в тест-директории — цикл WARN->действие доказан);
   - HANDOFF: создан преемник `ses_d9b31dcb7ffeHsfoC19FMJL2dm` (title TEST
     handoff, strata-модель, получил тестовый prompt, idle=succeeded);
   - lock `/tmp/opencode/test_handoff.lock` touch'нут (mtime свежий);
   - повторных срабатываний нет: pct рос 9.7%->11.5%, флаги держатся.
4. **Прод (боевые пороги 92/94):** плагин загружен живым сервером
   (location=/home/sen4x/neiro), хук срабатывает на текущей сессии:
   замер 146991/262144 = 56.1% против /status 147848 = 56.4% — метрики
   сходятся (расхождение = свежесть последней assistant-записи).

Баг, найденный и исправленный в тестах: dry-run не персистил `seen` ->
хартбит никогда не срабатывал. Исправление: dry-run персистит seen/lastPct,
флаги — только в live.

## Вердикт: плагин РАБОТАЕТ (PASS)

Боевой режим включён: dryRun=false, WARN 92% (synthetic в сессию),
HANDOFF 94% (native create+prompt+lock).

## Решение по bash-вотчеру (tools/context_watch.sh): ОСТАВИТЬ как fallback

Основания:
- Плагин доказан в песочнице, но не в долгом проде; вотчер проверен тестами
  пользователя (фаза 96).
- Вотчер глобален (/status движка покрывает ЛЮБУЮ сессию/локацию), плагин —
  только сессии этой локации (проектный .opencode/plugins).
- Координация через общий lock `/tmp/opencode/handoff.lock` (TTL 1800 с):
  кто первый touch'нул — второй defer'ится. Плагин touch'ит lock ПЕРЕД
  созданием преемника; вотчер — перед спавном. Двойной спавн исключён штатно.
- Ручной handoff (opencode run по уставу) тоже должен touch'ить lock.
- Цена вотчера мала (опрос раз в 30 с, 1 SMT-ядро).

Остановка вотчера — отдельное решение пользователя после боевой проверки
плагина на нескольких сессиях.

## Ограничения (честно)

- Тестовый преемник ответил content=[] (output 2 токена) — квирк модели на
  одно слово промпта, не дефект плагина (сессия succeeded, prompt доставлен).
- Гонка «плагин и вотчер одновременно видят старый lock» — окно миллисекунд,
  вероятностно мала; последствие (два преемника) не фатально, оба читают start.md.
- Компактоустойчивость реализована по проверенному паттерну вотчера (сброс
  флагов при падении %), но на реальной компакции здесь не пере-тестирована.
- Плагин мониторит только root-сессии этой локации.
