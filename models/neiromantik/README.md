# neiromantik

Минимальная символьная языковая модель (nano) на neiro: 2-блочный трансформер
с FFN и reverse-mode autograd. Поддерживает обучение на многоязычных корпусах
(русский + английский) при достаточном числе эпох/данных.

## Файлы
- `train.nr` — обучение (с нуля или дообучение/resume|best) на `data.txt`, сохранение весов/метаданных
- `generate.nr` — генерация из сохранённых весов (greedy / temperature / top-k)
- `info.nr` — прогрессия, архитектура, число параметров и токенов
- `eval.nr` — оценка чекпоинта без обучения: loss/ppl/next-char acc тем же forward'ом и val-разбиением, что в `train.nr` (воспроизводит `metric.txt` для `<dir>/best`)
- `evalset.nr` + `tools/freeze_eval.sh` — заморозка val-хвоста существующего корпуса в отдельный eval-файл с manifest (новые тексты не добавляются)
- `tools/freeze_model.sh` (`make model-freeze/verify/check`) — собрать модель с замороженными весами (только inference-файлы, без `V*.nrw`) в `kokan/model/` + `model.manifest` с sha256; `--verify` читает и сверяет хэши, `--check` дополнительно оценивает через `eval.nr`
- `tools/samples.sh` (в корне, `make samples`) — детерминированные примеры генерации по фиксированным RU/EN промптам для качественного сравнения чекпоинтов
- `ingest.sh` — забрать `inbox/*.txt|*.md|*.text` в корпус, перенести в `processed/` (или `--delete`)
- `clean.nr` — неразрушающая нормализация/дедупликация корпуса в отдельный файл (`--out`)
- `corpus_stats.nr` (`make corpus-stats`) — read-only замер насыщенности корпуса: chars/строки/дубли/vocab/type-token ratio
- `mathgen.nr` (`make mathgen MATH_OUT=... MATH_COUNT=N`) — детерминированный генератор математического корпуса: 15 разделов (арифметика, степени, производные, интегралы, логарифмы/тригонометрия, уравнения, проценты, дроби, пределы, детерминанты, среднее, приоритеты, скобки, унарный минус/цепочки)
- `DATA.md` — рекомендации по насыщению модели данными с числами и знаменателями (из промта 2026-11-17)
- `MATH.md` — обучение математике: 15 разделов генератора, эксперименты, честная точность и ограничения char-модели
- `auto_train.sh` — цикл fresh→resume чанками; `--plan` показать выбор, `--chunks N`/`--once` — конечный прогон
- `pipeline.sh` — one-shot контур: inbox→ingest→(опц. clean)→train→info; повтор без изменений корпуса пропускается
- `conf.sh` + `run.conf.sample` — конфиг запуска `KEY=VALUE` для обоих скриптов (`--config`); приоритет CLI > конфиг > env > значения по умолчанию
- `TRAINING.md` — инструкция по обучению
- `data.txt` — обучающий корпус (символьный, RU/EN по умолчанию)
- веса: `kokan/weights/neiromantik/*.nrw`, метаданные: `meta.txt`, метрика: `metric.txt`, снимок: `best/`, история: `history.txt`

## Алгоритм (v0.002.0002)
- Токенизация: посимвольно, словарь из уникальных символов корпуса (RU/EN поддерживаются).
- Модель: эмбеддинг + обучаемые позиции, **2 блока** (1 голова self-attention
  `softmax(QK^T/sqrt(d))V` + residual, **FFN ReLU** `Wf_a/Wf_b` + residual), линейный head,
  `softmax` + `crossentropy`. Архитектура масштабируется: `[D Dff T]` задаются при обучении с нуля.
- Обучение: reverse-mode autograd (`tape_start/backward/grad_of`), **SGD+momentum**,
  linear LR decay и global grad clipping, детерминизм через `seed`,
  **скользящие окна** по корпусу (шаг `T`), train/val split (~90/10), save-best по `val_loss`.
- Дообучение: `./ni models/neiromantik/train.nr <data> <epochs> <out_dir> resume|best` — загрузка
  весов/словаря и состояния оптимизатора (`V*.nrw`) из `out_dir` или `out_dir/best`
  (требуются совместимые веса архитектуры v0.2.001, с `Wf1a.nrw`).
  При новых символах словарь и `We/Wh`/`VWe/VWh` расширяются; при коротком тексте `T/Pp`/`VPp` уменьшаются.
   При `resume` `wd`/`momentum`/`grad_clip` наследуются из `meta.txt` чекпоинта; явные `NEIROMANTIK_WD`/`NEIROMANTIK_MOMENTUM`/`NEIROMANTIK_CLIP` (и позиционный `[momentum]`) переопределяют наследование, `eta0` не наследуется.- Критерий улучшения: save-best по `val_loss`, метрики train/val в `meta.txt`/`metric.txt`,
  при улучшении обновляется `best/` и дописывается `history.txt`. Совместимость фиксируется в `meta.txt`: `v` (nano), `arch`, `ni_version`.

## Принципы
- Без ручного backprop: градиенты только из autograd.
- Векторные матричные ops/broadcast; профилировать узкие места перед усложнением.
- Малые, проверяемые шаги: фиксировать метрику, seed, формат весов, затем наращивать по замерам.
