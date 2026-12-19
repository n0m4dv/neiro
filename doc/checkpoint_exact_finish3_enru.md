# Pair exact: третье продолжение (enru LM)

База `allmix_finish2_ckpt/epoch_375`, `LR_EFF=0.03`. Greedy, генератор `tools/generate_v2_matched.nr` (канонический), `steps=128`, полный `/tmp/opencode/all214/corpus.txt` (214 пар), `--val-every 0`.

| checkpoint | epoch | exact | train | val | measured |
|---|---:|---:|---:|---:|---|
| best | best | 213/214 | 213/214 | 0/0 | 2026-12-02 03:30:09 EET |
| epoch_25 | 25 | 213/214 | 213/214 | 0/0 | 2026-12-02 04:01:00 EET |
| epoch_50 | 50 | 213/214 | 213/214 | 0/0 | 2026-12-02 04:26:55 EET |
| epoch_75 | 75 | 214/214 | 214/214 | 0/0 | 2026-12-02 04:57:40 EET |
