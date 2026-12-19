> Отчёт сгенерирован для исходного чекпоинта `/tmp/opencode/soup_g`; в архиве он лежит как `kokan/weights/neiro-nano-1.5-lm-pass/best`.

# Gate report

- version: `neiro 0.7.0.5 «long-context» (x86-64 linux, без libc)`
- model: `/tmp/opencode/soup_g`
- profile: P=0,2,4,6,8,10 n=6 gpu=none
- core gates: PASS
- long-context gate (512/2048/8192): FAIL
- ready: NO

| gate | got | need | status | evidence |
|---|---|---|---|---|
| dialog | 118/118 | 118/118 | OK | generate_v2.nr |
| math | 38/38 | 38/38 | OK | generate_v2.nr |
| enru_lm | 214/214 | 214/214 | OK | generate_v2.nr |
| enru_tool | 214/214 | 214/214 | OK | generate_v3.nr (детерминированная ветка) |
| mathbench | 300/300 | 300/300 | OK | mathbench.nr (не зависит от весов) |

| distance | exact | status |
|---|---|---|
| 512 | 0 | FAIL |
| 2048 | 0 | FAIL |
| 8192 | 0 | FAIL |

## Release check

RELEASE CHECK FAIL
- longctx distance=512 exact=0, нужно 1
- longctx distance=2048 exact=0, нужно 1
- longctx distance=8192 exact=0, нужно 1

## Примечание 2026-12-05

Этот отчёт относится к исходному `soup_g` (0.7.0.5), не к Stage F.
Экспериментальный curriculum
`kokan/runs/longctx_c512_stageF_v1/epoch_20` берёт `exact=1` на
512 (и на 0/64/128/256), но пять базовых гейтов на нём падают:
dialog `0/118`, math `0/38`, enru LM `0/214` (enru tool `214/214`,
mathbench `300/300`). Поэтому Stage F — не релизный кандидат;
2048/8192 на нём не проверялись. Подробности и план replay —
`doc/longctx512_soupg_run.md`.
