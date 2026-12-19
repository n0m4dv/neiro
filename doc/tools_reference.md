# Справочник инструментов neiro (tools/ + models/neiromantik/)

> Ревизия 2026-12-11 (фаза 105). 135 тулзов + скрипты модели. Здесь: что за что
> отвечает, как работает, **механика обучения модели** и что следует создать дальше.
> rename (фаза 104): семейство моделей — **neiromantik**; внутренние веса
> `kokan/weights/neiromantik-*`, скрипты `models/neiromantik/`. Исторические
> отчёты в doc/ оставлены со старыми именами (это записи).

---

## 0. Механика обучения модели (как всё связано)

Конвейер: **данные → архитектура → тренинг → оценка → веса → inference**.

1. **Корпус.** `fetch_books.py` / `prep_*.py` → текст. `build_bpe_merges.py`
   → `merges.txt` (byte-level BPE). `prep_task_bpe.py` / `build_bpe_ids.py`
   → BPE-id матрицы (OFFSET=4096).
2. **Архитектура.** `gen_arch_v2/v3/v4/v5*.py` — **генераторы**: порождают
   `train_v*.nr` и `generate_v*.nr` под конкретную ветку (BPE ids, число
   блоков, KV-кэш, ALiBi). Т.е. .nr-трейнеры не пишут от руки — их генерят.
3. **Тренинг.** База — `models/neiromantik/train.nr` (char-LM: train/generate/
   info, resume, save-best, ingest, weight decay). BPE-ветки — `train_v4*.nr`.
   Шардинг — `train_par.sh` (по одному процессу на P-ядро). Resume —
   `train_*_resume.sh`. Книжный ingest — `books_gun.py` (очередь+пакет).
   Монитор — `train_monitor.sh`.
4. **Оценка/гейты.** `eval_nano1.sh` — канон 5 гейтов (dialog/math/enru-LM/
   enru-tool/mathbench). `pair_eval_bpe*.py` — exact по парам. `longctx_eval.py`
   — игла@512/1024/2048. `gate_report.py`/`gates_candidate.py`/
   `verify_checkpoint.py` — честный отчёт и выбор чекпоинта по гейтам (не val_loss).
5. **Веса.** `soup_weights.py` — оффлайн-усреднение чекпоинтов (model soup)
   → продуктовый **core/soup_g**. `merge_model.sh` — слить линию (проверка форм).
   `freeze_model.sh` — заморозить веса в каталог.
6. **Inference.** `tools/generate_v2_matched.nr` — каноническая core-генерация
   (matched-протокол, токен 10 после BPE). `models/neiromantik/
   generate_kv_chainfix.nr` — longctx H-цепь. Обёртка — `tools/neiro_product.sh`.
7. **Релиз.** `archive.sh --release` — чистый релиз (артефакты в каталог на
   релиз). `release_check.py` — готовность (⚠️ старый контракт, см. §12).

**Продуктовые модели (neiro-product-v1, option 2 — две модели без ретрейна):**
- **core/soup_g** = `kokan/weights/neiromantik-1.5-lm-pass/best` (34M, model
  soup) — свободная генерация; гейты 118/38/214/214/300 ALL GREEN; longctx 0/3
  (честная граница, продукт её не обещает).
- **longctx/S1** = `kokan/weights/neiromantik-longctx-s1/best` (67M, трейнер
  `train_v4_chainfix_rs.nr`, H-цепь) — native needle-retrieval exact@512/1024/
  2048; core-задачи стёрты (1/118, 0/38, 0/214); свободный чат НЕ обучен.

---

## 1. Обучение (тренировка весов)

| Инструмент | Что отвечает / как работает |
|---|---|
| `models/neiromantik/train.nr` | базовый char-LM (train/generate/info, resume, save-best, ingest, wd) — точка старта всей линии |
| `models/neiromantik/train_v2.nr` | 4-блочная BPE-ветка (генерит `gen_arch_v2.py`) |
| `models/neiromantik/train_v3.nr` | chunked long-window (T=61440, W=4096), ветка v0.2-ru |
| `models/neiromantik/train_v3s.nr` (+ `train_v3t.nr`, `train_v3ts.nr`) | шардированные варианты (по процессу на P-ядро) |
| `models/neiromantik/train_v4.nr` | BPE task-imprint (генерит `gen_arch_v4.py`) |
| `models/neiromantik/train_v5.nr` | честная глубина + ALiBi (`gen_arch_v5_train.py`) |
| `tools/train_v4_chainfix.nr` | CHAIN-FIX: блоки 2–4 читают H (выход предыдущего) вместо E → longctx-рантайм |
| `tools/train_v4_chainfix_rs.nr` | RS-VARIANT (0.7.0.6): pos_slice через setat-цикл (граф учит позиц. эмбеддинги) → **канон-трейнер S1** |
| `tools/train_v4_long.nr` | длинный вариант train_v4 |
| `tools/train_babata_rope.nr` | Babata W=32768 RoPE-трейнер (B14): E без +Pc, rope на Q/K всех 4 блоков × оба forward'а, CosW/SinW rowslice-хоист, Pp инертен; env SAVE_EVERY/LOG/CLIP/ROPE_DIR/**PP_MODE** (add = additive Pp к E); underflow-защита CE clamp(Pr,1e-30) L622/920 (у старого трейдера её НЕТ — loss-значения несопоставимы между трейдерами, H1 19.12); H1 верифицировал op=17 ≡ явный softmax (acc идентичны) |
| `tools/rope_prep.nr` | генератор phase0-констант rope: cos/sin через Тейлор (в языке нет sin/cos builtin'ов), Perm; `./ni tools/rope_prep.nr <out_dir> <W> [D] [base]` (32768×256 base=10000 → 105 с, theta ~4.6e-9 рад) |
| `tools/rope_gradcheck.nr` | численная верификация backward через RoPE (PASS: max\|gA−gN\|=0) |
| `tools/reinit_wqwk.nr` | реинициализация Wq_1..4/Wk_1..4 под RoPE-swap (B14-фикс A): свежие uniform[-k,k], по-матрично k=RMS(ориг)·√3 (масштаб сигнала сохраняется), остальное cp -L без изменений; `./ni tools/reinit_wqwk.nr <out_dir> <in_blk_dir>`; seed(1337); верифицировано 19.12 (19/19 идентичны, RMS Δ<0.5%) |
| `tools/rope_identity.nr` | identity-RoPE таблицы для separator-диагностики (B14): CosM=все 1, SinM=все 0 (Q_rot=Q — поворот выключен, позиции нет); `./ni tools/rope_identity.nr <out_dir> <W> <D>`; разделяет «виноват поворот» vs «виноват Pp-skip» |
| `tools/check_id_ranges.nr` | E-core: min/max id в двух .nrw корпусах (проверка совместимости id-пространств train vs val — ловит cmap-garbage targets); `taskset -c 16 env NEIRO_NCPU=1 ./ni tools/check_id_ranges.nr` (пути зашиты: unified_j1c_v1 ids/ids_val); вердикт 19.12: пространства совместимы (min=4106/max=6399) |
| `tools/run_rope_seg.sh` / `tools/rope_chain_watchdog.sh` | запуск сегмента / state-machine watchdog объединённого цикла Фазы 1 (NSEG=14, HALT_PPL=5000, cap 3, memory-guard, wake) |
| `tools/train_par.sh` | шардированное обучение: по одному процессу на каждое P-ядро |
| `tools/train_long_resume.sh` | длинный контекст: тот же train_v4, но nl_id=511 |
| `tools/train_v4_resume.sh` | task-imprint с продолжением из последнего best |
| `tools/train_monitor.sh` | лёгкий монитор прогона обучения |
| `tools/books_gun.py` | «книгомёт»: очередь чанков + пакетный прогон (resume/pause, N чанков за M минут на ядрах). Прогнал 352 чанка → pd-линейка |
| `tools/feed_book.sh` / `feed_book_v3.sh` | пошаговое скармливание книг (по одному шагу) |
| `tools/fetch_books.py` | загрузка PD-книг с Викитеки (русскоязычные) |
| `tools/prep_book_stream.py` | подготовка «шагов скармливания» |
| `tools/gen_arch_v2/v3/v4/v5*.py` | генераторы train/generate .nr-веток (архитектура) |

## 2. Подготовка данных / корпусов

| Инструмент | Что отвечает |
|---|---|
| `build_bpe_merges.py` | byte-level BPE merge-тренер (совместим с bpe_train.nr/bpe_codec.nr) → merges.txt |
| `build_bpe_ids.py` | UTF-8 → NRW1 BPE-id матрица (OFFSET=4096) |
| `prep_task_bpe.py` | task-корпуса neiromantik-1 (BPE, короткие выровненные окна) |
| `prep_ru_v02.py` | честный русский корпус v0.2-ru |
| `prep_longctx_bpe.py` | curriculum для настоящего длинного контекста (иголка, cue, val-изоляция) |
| `prep_classic_stream.py` / `prep_classic_dialogue.py` / `prep_mom_stream.py` | потоки классики / диалогов / «мама читает и спрашивает» |
| `prep_arch_v2.py` | данные для ветки v2 |
| `build_dialog_corpus.py` | смешать ручной диалог с книжным буфером |
| `build_en_corpus.py` | русско-английский корпус |
| `pd_subset.py` | консервативное PD-подмножество из архива Itar |
| `build_memory_qa_corpus.py` | memory-QA корпус — **ЗАЩИЩЁН: не править без переобучения** |
| `clean.nr` / `corpus_stats.nr` | очистка корпуса / статистика |
| `check_corpus.py` / `check_book_stream.py` | целостность корпуса/потока книг перед обучением |

## 3. Оценка / гейты

| Инструмент | Что отвечает |
|---|---|
| `eval_nano1.sh` | **канон 5 гейтов**: dialog 118, math 38, enru-LM 214, enru-tool 214, mathbench 300 |
| `eval.sh` | сравнить несколько чекпоинтов на одном корпусе |
| `freeze_eval.sh` | зафиксировать eval-набор из корпуса |
| `pair_eval.py` | точность char-модели на «вопрос/ответ» |
| `pair_eval_bpe.py` | точность 4-блочной BPE на парах (канон matched-протокол) |
| `pair_eval_bpe_mp.py` | параллельный exact-замер по парам (SMT-ядра) |
| `longctx_eval.py` | «иголка в стоге» exact@512/1024/2048 (формат needle+filler+«Ответ:») |
| `longctx_controller.py` | longctx retrieval controller (без updates весов) |
| `mathbench.nr` | math-bench (не зависит от весов) |
| `gate_report.py` | один честный отчёт по gates (LM/tool, capability, доказательства) |
| `gates_candidate.py` | выбор чекпоинта по фактическим gates (не по min val_loss) |
| `verify_checkpoint.py` | официальные гейты одного чекпоинта (честные дроби) |
| `sweep_checkpoints.py` | gating-скрининг всех чекпоинтов длинного прогона |
| `diagnose_pairs_bpe.py` | честная диагностика BPE на парах «реплика/ответ» |
| `check_values_probe.py` | зонд осознанного выбора (согласованность, анти-угадывание) |
| `unified_gate.sh` | unified диагностический gate-отчёт (без тренинга) |
| `chainfix_gate_watch.sh` | гейт-наблюдатель прогона chainfix |
| `samples.sh` / `runs.sh` | детерминированные примеры генерации / таблица прогонов |

## 4. Управление весами

| Инструмент | Что отвечает |
|---|---|
| `soup_weights.py` | оффлайн-усреднение нескольких BPE-чекпоинтов (model soup) → **core/soup_g** |
| `merge_model.sh` | слить линию чекпоинтов в одну активную модель (проверка форм, не усредняет разную форму) |
| `freeze_model.sh` | собрать модель с замороженными весами в отдельный каталог |
| `list_neiro_models.py` | список моделей для веб-чата (/api/models) |
| `models/neiromantik/info.nr` | метрики/архитектура чекпоинта |

## 5. Генерация (inference)

| Инструмент | Что отвечает |
|---|---|
| `tools/generate_v2_matched.nr` | **каноническая core-генерация** (matched-протокол, токен 10 после BPE) |
| `models/neiromantik/generate_kv_chainfix.nr` | **longctx H-цепь рантайм** (stop_nl=0, cue «Ответ:») |
| `models/neiromantik/generate*.nr` | варианты генерации по веткам (v2/v3/v5/kv/interp) |
| `tools/generate_auto.sh` | универсальный вызов генератора для /api/select |
| `tools/gen_matched_generate.py` | генерит generate_v2_matched.nr |
| `tools/gen_tool_try.py` → `tool_try.nr` | tool-прелюдия генерации |
| `tools/gen_eval_v3.py` | честная оценка BPE-v3-чекпоинтов без обучения |
| `tools/neiro_probe.nr` | проверка Ollama-совместимого сервера; версию сверяет с `version()` пробника (расхождение = старый serve, FAIL) |

## 6. Сервер / UI / мосты

| Инструмент | Что отвечает |
|---|---|
| `tools/neiro_serve.nr` | **Ollama-совместимый сервер** своей модели (/api/generate, /api/chat, /api/select, /api/models); /api/version репортит рантайм-версию динамически (`version()` + «-neiromantik», с 0.7.0.7) |
| `tools/neiro_chat.html` + `neiro_chat_sessions.py` | веб-чат |
| `tools/neiro_select.html` | выбор модели на лету |
| `tools/neiro_tool_*.html` | веб-UI страницы инструментов (train/generate/mathbench/hw/gpu/profile/weights/grow/self/test) |
| `tools/neiro_tools_index.html` | индекс тулзов |
| `tools/emanations.nr` + `emanations.sh` | мост neiro ↔ локальная LLM (Ollama) |
| `tools/llm_patch.nr` | запрос к локальной LLM на патч исходников neiro |

## 7. Релиз / упаковка

| Инструмент | Что отвечает |
|---|---|
| `tools/archive.sh` | быстрая самоархивация + `--release` (чистый релиз: исходники+примеры+тулзы+doc+models+модель; артефакты в каталог на релиз `neiro_<ver>._<ts>/`) |
| `tools/release_check.py` | готовность релиза (gates+capability+версия+чистота коммита). ⚠️ **старый контракт 0.7.0.5** (single-model) — требует обновления (§12) |
| `tools/test_release_process.py` | регрессия единого gate-отчёта и готовности релиза |

## 8. Железо / GPU / профили

| Инструмент | Что отвечает |
|---|---|
| `tools/hw.sh` | отчёт о железе для старта сессии |
| `tools/profile.sh` | советник по профилям и ёмкости под фактическое железо |
| `tools/prof.sh` | профиль фаз обучения (make prof) |
| `tools/gpu.sh` | собрать и запустить CUDA-пробу |
| `tools/gpu_probe.cu` / `gpu_matmul*.cu` / `gpu_matmul_client.c` | CUDA-проба + gpumatmul daemon/client (opt-in) |
| `tools/gpumatmul_test.nr` / `gpumatmul_f32_test.nr` / `gpu_gradcheck.nr` | gpumatmul smoke / f32 / autograd-совместимость |
| `tools/bench_gpu_vs_p.sh` | честное сравнение GPU-моста vs 8-поточного P-пула |
| `tools/attn_test.nr` / `ctx_bench.nr` | tiled-attention smoke + staging-бенч (attn до T=20480); с 0.7.0.7 ctx_bench имеет 4-й аргумент R — mode-B бенч `attn_tiled` одного чанка (W=T/(R+1), кольцо B=(R+1)·W) |
| `tools/attn_tiled_test.nr` | smoke обучаемой attention `attn_tiled` (0.7.0.7, op=16): conf R=2 (кольцо) и R=0 (граница), forward + dQ/dK/dV ≤1e-9 против плотного tape-этала |
| `tools/attn_causal_tiled_test.nr` | smoke causal-native attention `attn_causal_tiled` (0.7.0.8, op=17): conf T=B=300 (неполный тайл) / 1024 (два тайла) / 513 (граница), forward + dQ/dK/dV ≤1e-9 против плотного tape-этала |
| `tools/attn_causal_scale.nr` | замер памяти op=17 на больших T (T=16384 D=256 fwd+bwd: RSS 0.64 ГБ, SMT core 1) — подтверждение flash-пересчёта для curriculum ≥16384 |
| `tools/p4_gradcheck.nr` | **P4-гейт** (t245760 §7): attn_tiled mode B vs плотный reference, T=8192/W=512/R=0/2/4; в make test; 16.12.2026: maxrel=0 (побитово), tape_len 115/195, RSS 5.2 ГБ, 14.7 с |
| `tools/pp_resample.nr` | PI-ресемплинг learned Pp (arXiv:2306.15595, uniform s=j·old/new + клип хвоста): Babata ep87 4096×256 → 32768×256 за 9s; readback + spot-check + конечность |
| `tools/babata_stage0.nr` | stage-0 верификация mode-B ядра (D=256, 4 блока, реальные веса ep87 + ресемпленный Pp): T=4096/W=512/R=2, forward+backward, градиенты во все веса конечны+≠0, RSS 5.54 ГБ / 73.7s; 16.12.2026 OK |
| `tools/train_babata_adapt.nr` | Babata adaptation-трейнер (база train_v4_chainfix_rs): Pp PI-ресемпл 32768×256, абсолютные позиции rowslice(Pp,st,W), nwin cap rows(Pp)/W, VPp shape-guard; mode B degenerate=causal при W=chunk_W/R=7; прогон W=4096×3 эпохи loss 148→26; 16.12.2026 |
| `tools/pi_probe.nr` | PI×8-зонд (plan/02 §2.3): per-token LM-loss по абсолютной позиции (distance-зонд), полный causal, forward-only; бины 512, mean-loss+underflow; детект spike в ресемпл-области >4096; 16.12.2026 УСПЕХ (плоский профиль, in-domain underflow 1.7%) |

## 9. Self-hosting / автономный контур

| Инструмент | Что отвечает |
|---|---|
| `tools/self.sh` | компилятор neiro→x86-64 (self/nc.nr) + проверка self-hosting |
| `tools/upgrade.sh` | neiro -upgrade: протокол само-доработки |
| `tools/autonomous_runner.sh` | устойчивый прогон длинных стадий на недели |
| `tools/autonomous_plan.example` / `.nano15` | примеры планов автономного контура |
| `tools/neiro-autonomous.service` | systemd-сервис автономки |
| `tools/context_watch.sh` | монитор реальной выработки токенов сессии (+ плагин-преемник `.opencode/plugins/context-watch`) |

## 10. Memory / scratchpad (экспериментальная линия, ЖИВА — гейт-зависима)

| Инструмент | Что отвечает |
|---|---|
| `memory_layer_a.py` | Layer A: exact external memory buffer (без updates весов) |
| `memory_run.py` | Layer A end-to-end (query memory + generate_v2) |
| `memory_accept.py` | Layer A acceptance probe |
| `memory_model_probe.py` | форматы memory-injection для model-mode |
| `memory_nll.py` | BPE NLL (surprise) текста через eval_v3.nr |
| `scratchpad_run.py` | внешний «fantasy/scratchpad» controller |
| `scratchpad_eval.py` | честный scratchpad eval harness |

> Заметка: `unified_gate.sh` зависит от этого кластера; `build_memory_qa_corpus.py`
> защищён (не править без переобучения). Мёртвым был только эксперимент-сублайн
> (удалён в cleanup-2, фаза 99).

## 11. Тесты / регрессии

`test_arch_v2.py`, `test_book_stream.py`, `test_dual_trigger_mask.py`,
`test_eval_gate_files.py`, `test_gates_candidate.py`, `test_kv_gen.py`,
`test_longctx_gate.py`, `test_pair_diag.py`, `test_prep_classic_dialogue.py`,
`test_prep_classic_stream.py`, `test_prep_longctx.py`, `test_prep_mom_stream.py`,
`test_prep_replay.py`, `test_release_process.py` — регрессии веток/подготовки/
релиза. `test_mce.nr` — masked crossentropy + autograd.
`models/neiromantik/gradcheck.nr` — **контракт backward** (relu/tanh), в `make test`.
`tools/check_docs.nr` — **DOCS v2-гейт целостности документации**
(`make docs-check`; прекоммит через `make docs-hook`): битые backtick-пути
(ratchet-базлайн `doc/docs_known_broken.txt`), канонические доки, баннеры
архивов, покрытие tools/*.nr доками. Спецификация: `doc/docs_spec_v2.md`.

---

## 12. Что следует создать в дальнейшем (гэпы ревизии)

1. **Обновить `release_check.py` под двухмодельный продуктовый контракт.**
   Сейчас старый 0.7.0.5 (single-model с capability) — честно FAIL'ит на
   core-only релизе. Нужно: контракт = core (5 гейтов) + longctx (capability)
   как ДВЕ модели; проверка состава релиза (quickstart, веса, чистота).
2. **Единая точка входа тренинга.** Механика растеклась по 10+ скриптам;
   нужен один `make train-pipeline` (или скрипт) со стадиями
   данные→архитектура→тренинг→оценка→freeze — для онбординга и воспроизводимости.
3. **Ретрейн под единообразие бренда.** Модель в генерации всё ещё говорит
   «я модель neiro-nano» (контент корпуса dialog.ru.txt, не трогался в rename).
   Бренд переименован, самоидентификация — нет. Если нужно — ретрейн на
   переименованном корпусе (большой проект с полными гейтами).
4. **Структурировать tools/.** 135 файлов в плоском каталоге; опция — сгруппировать
   по функциям в подкаталоги (но это ломает пути — только с полной перевязкой
   ссылок + верификацией; сейчас справочник выше частично компенсирует).
5. **N8-повышения языка** (`Qwen4/Arkhitektura_miga.md`): lineage-следы,
   волативный mig, канал узнавания, zeroinit — каждое = новое повышение версии
   с полной переверификацией (устав развития языка).
6. **books_gun**: state.json починен (путь на neiromantik-pd), но не запускался
   с 2026-11-20. При новом книгомёте — сверить queue.json и pd-линейку.