# Gate report

- version: `neiro 0.7.0.5 «long-context» (x86-64 linux, без libc)`
- model: `kokan/weights/neiro-nano-1.5-book3a-enru/best`
- profile: P=0,2,4,6,8,10 n=6 gpu=none
- core gates: FAIL
- long-context gate (512/2048/8192): FAIL
- ready: NO

| gate | got | need | status | evidence |
|---|---|---|---|---|
| dialog | 0/118 | 118/118 | FAIL | generate_v2.nr |
| math | 0/38 | 38/38 | FAIL | generate_v2.nr |
| enru_lm | 0/214 | 214/214 | FAIL | generate_v2.nr |
| enru_tool | 214/214 | 214/214 | OK | generate_v3.nr (детерминированная ветка) |
| mathbench | 300/300 | 300/300 | OK | mathbench.nr (не зависит от весов) |

| distance | exact | status |
|---|---|---|
| 512 | 0 | FAIL |
| 2048 | 0 | FAIL |
| 8192 | 0 | FAIL |

## Screener (не заменяет полные gates)

| checkpoint | dialog | math | lm | tool | lm_val |
|---|---|---|---|---|---|
| best | 0/12 | 0/12 | 0/12 | - | 5.655273 |
| epoch_10 | 0/12 | 0/12 | 0/12 | - | 5.268957 |
| epoch_20 | 0/12 | 0/12 | 0/12 | - | 5.809944 |

## Release check

RELEASE CHECK FAIL
- gate dialog=0/118, нужно 118/118
- gate math=0/38, нужно 38/38
- gate enru_lm=0/214, нужно 214/214
- eval не завершён или в логе ошибка
- longctx distance=512 exact=0, нужно 1
- longctx distance=2048 exact=0, нужно 1
- longctx distance=8192 exact=0, нужно 1
