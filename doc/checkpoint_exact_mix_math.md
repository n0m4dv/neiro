# Math exact по mixed-чекпоинтам

Greedy, `generate_v2.nr`, `steps=128`, полный `all38/corpus.txt` (38 пар). В mixed-прогоне все пары обучаются, поэтому `val` здесь пустой и exact сразу сравнивается с gate `38/38`.

| checkpoint | epoch | exact | train | val | measured |
|---|---:|---:|---:|---:|---|
| epoch_50 | 50 | 0/38 | 0/38 | 0/0 | 2026-11-29 13:17:52 EET |
| epoch_100 | 100 | 9/38 | 9/38 | 0/0 | 2026-11-29 14:18:05 EET |
| epoch_150 | 150 | 16/38 | 16/38 | 0/0 | 2026-11-29 15:18:00 EET |
