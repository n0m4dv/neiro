# Исследование: алгоритмы обучения neiromantik (2026-12-11)

> Standing-инструкция (AGENTS.md): анализ/разработка алгоритмов,
> самостоятельные исследования и эксперименты приветствуются — цель
> «нейромантик самый прогрессивный». Источники: интернет, github/gitlab,
> облачные модели, эксперименты на SMT/E-ядрах.

## Источники (проверены живьём 2026-12-11)

1. **KellerJordan/modded-nanogpt** (github) — NanoGPT-спидранн, 92 рекорда;
   список техник с фактическими замерами (45 мин → 1.27 мин на FineWeb).
2. **Kowd-PauUh/encoders-context-extension** (github, Danylenko 2025,
   DOI 10.5281/zenodo.17807059) — «Zero-Training Context Extension via
   Nonlinear Absolute PE Interpolation»: cubic spline > linear для
   абсолютных PE-таблиц; найден по github-поиску.
3. **arXiv:2306.15595** (Chen et al. 2023) — Position Interpolation:
   интерполяция координат в обученный диапазон вместо экстраполяции.
4. **big-pickle** (облако, `opencode run`) — ранжирование под наш сетап.

## Ранжирование big-pickle (value/complexity для notre сетапа: 4 блока,
D=512, dense causal, learned PE 4096×512, V=2304, CPU 8 ядер, 34M)

**(a) hybrid sliding-window > (b) EMA > (c) QK-norm > (f) data-quality >
(d) MTP > (e) RetNet/linear**

- **(a) Hybrid SWA**: на 8192 стоимость attention падает в ~2-3× (локальные
  окна 1024-2048 в большинстве слоёв + 1-2 глобальных). Снимает узкое место
  W=8704. ~200-400 строк NR (полосовая маска + KV-cache на существующих
  matmul). Риск для needle@8192 умерен при ≥1 глобальном слое; короткие
  гейты не страдают при окне ≥1024. Prerequisite: PE 4096→8192.
- **(b) EMA весов**: почти бесплатно (копия весов + обновление после шага),
  +0-2%, меньше шума при выборе чекпоинта. Риск нулевой. «Делать сразу».
- **(c) QK-norm + logit softcap**: стабилизация длинного контекста, ~50-100
  строк NR. Softcap может вредить exact-math — cap ≥30 или только QK-norm.
- **(f) data-quality/dedup**: дешёвый фон; не менять стоимость attention.
- **(d) MTP**: +1-2% sample efficiency ценой +20-30% compute — bottleneck не
  лечит, низкий приоритет.
- **(e) RetNet/linear**: недели работы в NR + риск численной устойчивости —
  не трогать.

## Кросс-сверка с modded-nanogpt (что сообщество замерило)

| Техника | Рекорд/замер | У нас |
|---|---|---|
| Long-short SWA (паттерн Gemma 2) + FA3 | #29, #33 | = (a), ядро J2 |
| Attention window warmup | #13, track2 #8 (cubic schedule) | J2: расписание окон корот→.long |
| YaRN dynamic during training | #31 | кандидат (наш PE — learned abs, не RoPE; аналог = интерполяция) |
| Max seq length schedule | #72 | у нас уже частично (сетка distances) |
| EMA tail weight averaging + raised LR floor | список техник | = (b), J2 |
| QK-Norm (modernized arch) | #5 | = (c), J2 |
| Logit softcap 30→15 | #18 | осторожно: exact-math риск |
| Muon (NS5 ортогонализация) | #3, ~1.5× sample eff, <2% wallclock | R2-эксперимент: NS5 = 5 итераций matmul на матрицу — тяжело для CPU; smoke на SMT |
| Cautious Weight Decay | #43, #50 | R2 |
| MTP | #53 | big-pickle: low prio |
| Skip/U-net connections, value embeddings | #9, #11, #14-17 | R3-бэклог |
| Hyperconnections (partitioned→simplified) | #73-77 | R3 |
| MUDD skips, sparse attn gate, XSA | #81-86 | R3 |
| Mixed-width QK + depth reduction | #92 | R3 |
| Bigram hash embeddings | #62-63 | R3 (у нас V=2304 — мало, эффект неочевиден) |
| Untie embed/lm_head | #8 vs #51 retie | у нас We отдельно — не трогать |

**Сходимость источников**: big-pickle и modded-nanogpt независимо дают один
Приоритет для J2: SWA-hybrid + EMA + QK-norm + PE-интерполяция + оконное
расписание. Это и есть прогрессивный J2.

## Усиленный план J2 (контекст ×4 = 8192)

1. **PE 4096→8704**: cubic spline ресемплинг строк Pp (encoders-context-
   extension; не zero-init, не linear).
2. **Hybrid attention**: блоки 1-3 локальное окно (1024-2048), блок 4
   глобальный (needle-слой). Полосовая маска — правка causal_mask.
3. **Window warmup**: старт с коротких окон → удлинение по эпохам (records
   #13/#72); наша сетка distances уже частичный аналог.
4. **EMA весов** + выбор чекпоинта по EMA-копии (гейты на EMA).
5. **QK-norm**; softcap только если ≥30 (риск exact-math).
6. Ожидаемо: attention-стоимость на 8192 ↓ в 2-3× → оценка ~2 суток dense
   может лечь в <1 суток hybrid. Уточнить замером эпохи-1.
7. Верификация: полные гейты каждый чекпоинт (core 5 + needle@512..8192),
   stop-rule (регресс ⇒ FAIL, диагностика).

## Бэклог экспериментов (R1/R2/R3)

- **R1 (J2, следующий большой прогон)**: всё вышеперечисленное одним
  прогонным дизайном, гейт-Driven selection.
- **R2 (после вердикта unified)**: dedup/MinHash корпуса; Muon NS5 smoke на
  SMT (замер стоимости на 34M); MTP-голова (малый эксперимент); Cautious WD;
  raised LR floor + EMA расписание.
- **R3 (архитектурные, каждое = повышение версии с полной переверификацией
  gradcheck.nr + examples/autograd.nr + гейты — правило развития языка)**:
  hyperconnections; MUDD skips; value embeddings; sparse attention gate;
  mixed-width QK; RoPE-vs-learned-PE сравнение на малом прогоне.

## Честные ограничения

- modded-nanogpt — GPU/PyTorch/FineWeb; перенос в NR/CPU/34M-проверять
  ЛОКАЛЬНО на каждый приём (культура: тест до и после; «красивый лог без
  метрик не считается»).
- Ответы облачных моделей (big-pickle, nemotron) содержали засор
  китайскими иероглифами (瓶颈/受/长) — контент sound, но трактовать как
  гипотезы до подтверждения гейтами.
- J1 идёт на P-пуле (~8-10 ч): трейнер/ni не трогать, эксперименты — только
  SMT/E-ядра после вердикта J1 (или микросмоки на core 1 без памяти-конфликта).
- encoders-context-extension — энкодерная реализация (Sentence-Transformers);
  берём математику (cubic spline ресемплинг), не код.

## Второе мнение: nemotron-3.5-lightning-free (запущена 2026-12-11, живая)

Независимый опрос той же задачи (ранжирование + needle@8192 при 1 глобальном
слое). Ключевое — **расхождение с big-pickle в дизайн J2**:

1. **1 глобальный слой из 4 НЕДОСТАТОЧНО для needle@8192** (ссылки на
   LongBench/RULER/Gemma-2: retrieval на 8K требует полного внимания или
   2-3 глобальных слоя; иначе needle-сигнал застревает в локальном окне
   2048). big-pickle допускал «1-2 глобальных». **Триангулированный J2-спек:
   2 глобальных слоя (блоки 3+4), блоки 1-2 — локальные окна 2048.**
2. Предлагает (g) «дифференцированный слой-скейл для длины контекста» —
   расплывчато; записать как гипотезу R3.
3. Подводные камни (принять в протокол J2):
   - PE-интерполяция: риск несоответствия распределения позиционных
     эмбеддингов → модель «забывает» начало секвенции → мониторить early-
     токенами на гейтах (needle@0/distance=0 в сетке уже есть);
   - EMA начинать рано = риск «забыть» fine-tuning → EMA-копия сохраняется
     параллельно с весовой, выбор по гейтам на обеих;
   - MTP интерферирует с task-гейтами (балансировка лоссов) — уже low-prio;
   - RetNet/linear теряет точность exact-QK — уже deprioritized.
4. С самими рангами согласен ((a) топ), что усиливает консенсус источников.

Итог: два независимых облака + modded-nanogpt-референсы сошлись на ядре J2
(SWA-hybrid + EMA + QK-norm + PE-интерполяция + оконное расписание);
nemotron уточнил глобальность (2 слоя) — этот спек принят в план J2.

## J2-спек v2: deepseek-v4.1-flash-free (literature review, живая)

- **Размещение глобальных слоёв: чередование блоки 2+4** (не 3-4 подряд):
  при «хвостовых» глобальных блок 2 — локальное горлышко, игла должна
  пережить локальный слой до первого глобального. Gemma-2: global каждый
  второй слой, W=4096, почти без потерь на NIAH/LongBench.
- **Окно: 4096** (Gemma-2) или **2048 — CPU-компромисс**; 1024 слишком мало
  (рецептивное поле ≈2W, RULER деградирует резко при W<2K).
- **Warmup**: первые **10-15% эпох — плотный attention** (адаптация
  интерполированного absolute PE), затем **линейное** сужение окна до
  целевого за ~20% эпох; кубическое — маргинально. SWA не вводить до
  стабилизации PE (Fu et al. 2024, short-to-long curriculum).
- **Failure modes (мониторить гейтами)**: потеря точной копии на границе
  окна; усиление «lost in the middle» из-за absolute-PE интерполяции
  (сетка distances уже покрытие); дрейф attention sinks (StreamingLLM);
  провал multi-needle/агрегации при успешном single-NIAH (RULER);
  softmax-разбавление на 8K; локальные слои = low-pass (token identity).
- Источники: Gemma 2 (2024), Mistral 7B, LongBench, RULER (Hsieh 2024),
  Lost-in-the-Middle (Liu 2023), StreamingLLM, PI (Chen 2023), YaRN,
  Longformer/BigBird, Fu et al. «How to Train Long-Context LMs» (2024).

## Инженерная рецензия: seaglass-alpha-free (живая) — КРИТИЧНОЕ для J2

- **Band-маска SWA в плотном matmul-движке NR НЕ даёт speedup**: QK^T и
  attention·V считают полные W×W; -1e9 только скрывает позиции — FLOPs,
  scores-memory, softmax не падают. Реальное ускорение — только
  **kernel-level block-sparse/chunked matmul**: query/key-блоки + rowslice +
  while-циклы, пропуск блоков вне causal+window, scores ~W·2048 вместо W²,
  sparse softmax+backward. **Прецедент в коде: train_v3.nr — chunked
  long-window (T=61440, W=4096)** — чанковка в NR уже доказана. Band только
  в блоках 1-2 не ускоряет всю сеть (блоки 3-4 плотные в любом случае).
- **Вывод для J2**: hybrid окупается только если block-sparse реализован;
  иначе честна dense-оценка ~2 суток. Решать после микросмоков (R2).
- **EMA per-window**: shadow-тензор на каждый параметр (+1 модель памяти);
  обновление вне tape после optimizer-step, detached, без alias/in-place;
  d=0.999/окно → горизонт ~1000 окон; инициализация ema=w (bias-correction
  при ema=0); чекпоинт raw+EMA; best по val на EMA отдельно; restore не
  затирать raw.
- **QK-norm**: x/sqrt(sum(x²)+ε) — ε от div-by-zero/NaN (без ε градиент в
  нуле сингулярен); в tape проверить backward sum/sqrt/div + overflow;
  learnable scale после нормализации; маска после scaled dot.
- **Порядок микросмоков (R2, SMT/E-ядра, P-пул не трогать)**:
  (a) QK-norm fwd/bwd + numeric gradcheck (q=k=0, extreme norms, scale);
  (b) EMA one-step (aliasing/shapes, raw+EMA чекпоинт, swap/restore,
  EMA-val best); (c) band-equality vs dense (границы causal/window,
  блоки 1-2 vs 3-4); (d) chunked-vs-dense + backward, затем perf W=2176/NaN.
## J2-спек v3: данные rescue-свипа + ранние сигналы J1c (2026-12-12 ночь)

Эмпирика (настоящие EVAL-числа, фазы 113-114 в start.md):

- **Рецепт unified-обучения найден**: J1c = task-heavy mix 7:1 (токены)
  + even-interleave long-replay. Эпоха 1-4: longctx **3/3×4 сохранён**,
  enruLM растёт 1→7 (в J1 mix 26:1 стоял на 0-1 все 25 эпох — дисбаланс
  был корнем проблемы, не «недообученность вообще»).
- **Dialog-транзиент реактивации**: warm-start с полным lr роняет dialog
  (34→12-16 на эп1-4 в обоих режимах J1b/J1c), затем восстановление
  (J1b: →31-52 к эп10-15). Для J2: закладывать ~10 эпох транзиента в
  план; выбор чекпоинта не раньше эп10-15.
- **math = аттрактор-деградация, не объём данных**: 0/38 во всех режимах
  (J1 mix, J1b task-only 40 эпох, генерации: верное начало → книжный
  мусор + rep-лупы). ×6 repeat в J1c — проверка; если и J1c даст 0/38,
  для J2 нужен отдельный приём: (a) CWD/домен-очистка книжного prior-а,
  (b) math-ответы как единственный формат эпохи (curriculum-фаза),
  (c) acceptance: mathbench 300/300 (детерминированная ветка) как
  proxy, честно помеченный.
- **J2 (unified @8192) базовый рецепт**: winner J1c → extend PE
  4096→8704 (cubic spline) → curriculum distances до 8192 → тот же
  task-heavy mix 7:1 + even-interleave replay (long-окна ≤8704) →
  SWA-hybrid 2+4 глобальных (спек v2 deepseek) только если block-sparse
  chunked matmul реализован (иначе dense ~2 суток, сеаglass-вердикт).
- **Квоты облаков @02:50 retest**: дед-статусы подтверждены (dddd
  quota_not_enough — сброс 02:44 не подействовал; subq/muse — country
  restriction; colibri — ECONNREFUSED; ollama — graph_reserve). Живы:
  big-pickle, deepseek (+7 из smoke-инвентаря). Делегации — по ним.
