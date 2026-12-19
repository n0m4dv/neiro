# Archive cleanup — 2026-12-11

Scope: перенос отмерших/вытесненных/провалившихся training-прогонов из
`kokan/runs/` в датированный архив. Обратимо (`mv`, та же ФС). Без промоушена
весов, без тренингов, продукт не тронут. Решение пользователя: пункт (a).

## Moved (13 каталогов + 6 launch-логов, ~11.2G)

| Прогон | Размер | Причина |
|---|---|---|
| longctx_c1024_stageG_v1 | 1.4G | линия stageG; веса сохранены в kokan/weights/neiro-nano-1.5-lm-pass/best (soup_g) |
| longctx_c1024_rs_v1 / rs_v2 | 2.8G | rs-линия вытеснена focus→S1; вердикты фазы 86–87 |
| longctx_c1024_focus_v1 | 1.4G | focus GREEN@1024 вытеснен S1 (был warm-start источником); вердикт фаза 89 |
| longctx_c1024_chainfix_v1 + chainfix_v1 | 2.5G | chain-fix RED, вытеснен rs; вердикты фазы 85/91 |
| joint_replay_v1 | 1.4G | joint replay FAIL, option 1 закрыт; вердикт фаза 93 |
| longctx_gen2048_v1 | 861M | эксперимент дек 9, вытеснен |
| longctx_joint_d0_v1 | 332M | эксперимент дек 9, вытеснен |
| longctx_imprint_d0_fullprompt_v1 | 265M | эксперимент дек 9, вытеснен |
| memory_lora_wh_cons_20261209 | 142M | memory-линия, dormant |
| longctx_c512_v5_pilot_v1/v2 | 2×67M | старые пилоты v5 |

## Kept

- `longctx_c2048_s1_v1` (1.4G) — продуктовая линия (S1 GREEN 512/1024/2048);
  epoch_20 цел после переноса; продуктовая копия
  `kokan/weights/neiro-nano-longctx-s1/best` верифицирована (SHA256SUMS,
  фаза 95) и не тронута.
- launch-лог s1 (8K) — остался в kokan/runs.

## Verification

- Активных тренингов при переносе нет (P-пул свободен, pgrep чист).
- `kokan/runs/longctx_c2048_s1_v1/epoch_20` существует после переноса.
- Продуктовая копия весов не тронута.
- `archives/` в `.git/info/exclude` — в коммит не попадёт.

## Restore

```bash
mv archives/20261211/runs/<name> kokan/runs/
```