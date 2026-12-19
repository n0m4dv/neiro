# Enru LM exact, продление +1000 (`all214_x2`)

Greedy, `generate_v2.nr`, `steps=128`, полный `enru.short.txt` (214 пар). `val` — каждая 10-я пара (22 пары), не участвовавшая в обучении; `train` — остальные 192.

Источник весов: лучший по exact чекпоинт первого прогона `/tmp/opencode/all214_ckpt` (выбирается автоматически из `doc/checkpoint_exact_enru.md`). Обучаются все веса, `PICK=last`, `LR_EFF=0.1`.

| checkpoint | epoch | exact | train | val | measured |
|---|---:|---:|---:|---:|---|
