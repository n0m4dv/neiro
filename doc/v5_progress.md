# v5 progress (2026-12-03)

> **Исторический снапшот (аудит 17.12.2026):** часть упомянутых тулзов/путей удалена (cleanup ф.99, коммит bd12faf; переименование neiro-nano→neiromantik) — текст оставлен как есть; актуальные пути — doc/tools_reference.md и neiro_plan/.

## Done
- Fixed v5 training ALiBi to use Q/K coordinate trick (no dense WxW mask). Same math, longctx-friendly.
- Regenerated `models/neiromantik/train_v5.nr`.
- Added `tools/train_v5_resume.sh`.
- Generated `generate_v5.nr`, `generate_v5_kv.nr`, `tools/generate_v5_matched.nr`.
- KV vs full generate parity smoke: same output on short and ~480-token prompt (greedy).

## Smoke diagnostics
- One longctx window (compact, dist=8, W=128, ANSWER_ONLY=1, NL_ID=511, 200 epochs): train loss 5.91 -> 0.00168. Confirms v4 depth/pos bug was real blocker.

## Mixed retrain (20 epochs, finished)
- Cmd: `train_v5.nr /tmp/opencode/allmix/ids.nrw /tmp/opencode/allmix/ids_val.nrw 20 /tmp/opencode/v5_allmix_ckpt kokan/weights/neiro-nano-v0.2-ru/best 128 0.02 0.9`
- Env: `NEIRO_NCPU=6 NEIRO_NANO_ANSWER_ONLY=1 NEIRO_NANO_PICK=last NEIRO_NANO_LR_EFF=0.1 NEIRO_NANO_DECAY=1.0 NEIRO_NANO_SAVE_EVERY=5`, P-pool `0,2,4,6,8,10`.
- PID 254782, log `/tmp/opencode/v5_allmix.log`.
- Result: epoch 20 loss 2.578842 val_loss 2.537547 acc 0.182587 val_acc 0.406417 ppl 12.648611, best=epoch20.
- Checkpoints: `/tmp/opencode/v5_allmix_ckpt/{best,epoch_5,epoch_10,epoch_15,epoch_20}`.

## 250-epoch retrain (stopped early: overfit)

- Продолжение того же mixed-прогона: `train_v5_resume.sh` из
  `/tmp/opencode/v5_allmix_ckpt/best`, `LR_EFF=0.1`, `SAVE_EVERY=25`,
  лог `/tmp/opencode/v5_250.log`.
- Остановлено по просьбе пользователя около `epoch 136/250`.
- Лучшая точка — **`epoch 34`**: `val_loss=2.360665`, `ppl=10.598`.
  Дальше train loss падал, а val_loss рос: `epoch 50 = 2.855789`,
  `epoch 100 = 4.296981`, `epoch 136 = 5.180050`. Это переобучение,
  а не прогресс.
- `best/` содержит `epoch 34`; финальный гейт запускался именно по нему.

## Gate checks (honest FAIL)
- epoch_5:  dialog 0/118 math 0/38 enru_lm 0/214 enru_tool 214/214 mathbench 300/300.
- epoch_10: dialog 0/118 math 0/38 enru_lm 0/214 enru_tool 214/214 mathbench 300/300. Manual: "Привет! Как дела?" -> "Днней."
- epoch_20/best: dialog 0/118 math 0/38 enru_lm 0/214 enru_tool 214/214 mathbench 300/300. FAIL.
  Log: `/tmp/opencode/verify_v5_ep20.log`.
- **epoch_34/best (250-epoch run):** dialog 0/118 math 0/38 enru_lm 0/214
  enru_tool 214/214 mathbench 300/300. **`ALL_GATES=FAIL`**.
  Log: `/tmp/opencode/verify_v5_epoch34.log`.

## Interpretation / risk
- v5 starts with blocks 1-3 effectively random relative to trained v4 block4 behavior; base v0.2-ru carried zero gradient in those blocks under v4.
- 20 mixed epochs improved val_acc, but LM gates stayed FAIL. The 250-epoch continuation did not fix them: best val_loss came at epoch 34, after that the model overfit. More epochs on this same mixed run are not a plan.
- Do NOT promote. Old PASS checkpoints untouched (`/tmp/opencode/soup_g`, `/tmp/opencode/soup_fin_d`).
- Release candidate `0.7.0.5` uses `soup_g`; its longctx gate is `0/3 FAIL`
  (`doc/release_candidate_0.7.0.5.md`). No promotion.

## Warmstart block4→1–3 (FAIL, closed)

- Tool `tools/warmstart_v5.py`, regression `tools/test_warmstart_v5.py`,
  full write-up `doc/warmstart_v5.md`.
- Naive copy of block 4 into 1–3 (weights + optimizer state) diverges:
  loss `~9.97e8`, `ppl=inf` for all 10 epochs. v5 blocks are residual; four
  copies of an active block over-amplify the branch.
- `--zero-output` (zero-init `Wo_1..3`/`Wf1..3b`) fixes divergence:
  epoch 5 `val_loss=3.853`, epoch 10 `3.998`. Still worse than the normal
  v5 run (epoch 20 `val_loss=2.538`).
- Honest gates at zero-init epoch 10: dialog `0/118`, math `0/38`,
  enru LM `0/214`, enru tool `214/214`, mathbench `300/300`,
  `ALL_GATES=FAIL` (`/tmp/opencode/verify_v5_warmstart_zero_ep10.log`).
- Conclusion: warmstart does not revive LM; closed.

## Longctx v5 probe (FAIL, closed for now)

- `tools/longctx_eval.py` extended with `--script` / `--no-v2` so it can use
  `generate_v5_kv.nr`; the old `generate_kv.nr` is invalid for v5 depth.
- Data: `kokan/ru_v02/longctx_w640_compact` (W=640, compact, distances
  `0,8,32,128,512`, 530 train / 60 val windows).
- Run: `train_v5_resume.sh /tmp/opencode/v5_longctx_w640/run ... 10 ...
  kokan/weights/neiro-nano-v0.2-ru/best 640`, `LR_EFF=0.1`,
  `ANSWER_ONLY=1`, `NL_ID=511`, `PICK=best`, P-pool `0,2,4,6,8,10`.
- Log: `/tmp/opencode/v5_longctx_w640/train10.log`.
- Result: train loss `3.634 -> 1.773`, but val_loss `5.419 -> 9.732`
  monotonically up. Best is **epoch 1** (`val_loss=5.419`), then overfit.
- Gate on best (`--script generate_v5_kv.nr --no-v2 --compact`):
  exact `0/5` at distances `0,8,32,128,512`; every answer is `Д`, even at
  distance 0. `LONGCTX_GATE FAIL missing=512`
  (`/tmp/opencode/v5_longctx_w640/eval_best.tsv`).
- Interpretation is now resolved by the single-window parity test: on a
  freshly trained one-window corpus (`/tmp/opencode/longctx_one`, W=128,
  distance 0, 200 epochs, train loss `0.058`) the same window generates
  `exact=1`, `prefix=38`, correct answer. So train forward and generation
  forward **agree**; there is no inference bug. The 530-window run fails
  because it does not generalise (train loss falls, val rises), not because
  generation is inconsistent.

## Self-audit (2026-12-04): corrections to earlier claims

1. **“distance 0 fails, so generation is broken” — wrong.** The longctx
   eval needle is pair 0, and by default `--val-every 10 --val-offset 0`
   puts pair 0 in **val**, so it was never trained. `exact=0` at distance 0
   is a held-out result, not proof of a parity bug. The one-window parity
   test above is the correct check and it passes.
2. **Warmstart “worse than normal v5” — not a controlled comparison.**
   The zero-init run used `LR_EFF=0.05` for 10 epochs; the historical normal
   run used `LR_EFF=0.1` for 20 epochs and its checkpoint is gone. The
   honest claim is: warmstart produced **no gate improvement** (still
   `0/118, 0/38, 0/214`), not that its val_loss is strictly worse.
3. **“five gates” overstates model capability.** `enru_tool` (214/214) and
   `mathbench` (300/300) are deterministic tool/math generators and do not
   depend on the model weights. The only real LM gates are dialog, math and
   enru_lm, and they are all 0.
4. **Stored longctx windows and current `dialog.core.txt` do not match
   token-for-token** (checked pair 0). The compact corpus was built from an
   earlier revision/order. It is still a valid held-out eval, but it is not
   a memorisation check of the current pair 0.
5. A manual `soup_g` generation attempt used the v5 generator and a missing
   default merges file (`kokan/bpe.merges.v2` is absent from the worktree),
   producing “bad merge id”. That was a command error, not a result about
   `soup_g`, and was not used in any conclusion.

## Full books run (2026-12-04, resumable)

- User decision: full v5 books run, planned so it can continue after the
  session's token budget ends. This is a language-base run, not promotion.
- Data split is exact, by decoding the `===HELD_OUT_BOOKS===` marker in
  `kokan/ru_v02/ids/ids.nrw`, not by a percentage. Marker tokens
  `[6 956 114, 6 956 134)`; train `6 956 114` tokens (1698 windows at
  W=4096), val `930 312` tokens (227 windows), holdout `11.80%`.
  Tool: `tools/split_ru_v02_marker.py`; output `kokan/ru_v02/books_v5/`.
- Base `kokan/weights/neiro-nano-v0.2-ru/best`; W=4096; `LR_EFF=0.01`,
  momentum 0.9, decay 1.0, `WD=0.01`, `CLIP=1.0`, `ANSWER_ONLY=0`,
  `PICK=last`, `SAVE_EVERY=1`, seed 1337.
- Benchmark on the P-pool: 2 train windows + 1 val = 21.9 s, peak RSS
  9.0 GiB, ~8.7 s/train window => ~4.2 h/epoch + ~11 min val.
- Run dir `kokan/runs/v5_books_v1` (durable `/home`, not `/tmp`).
  First segment is one full epoch. Because `PICK=last`, `best/` is the
  last completed epoch, so `train_v5_resume.sh` continues monotonically;
  every `epoch_N` is kept and the best epoch is chosen from the log.
- **Result: plateau after 1 epoch.** val_loss
  `5.830118 → 5.828974 → 5.828249` (epochs 1–3), train loss
  `5.870385 → 5.805757 → 5.792388`. Total val gain `-0.0019` over two
  epochs while train fell `0.078`: the model is fitting the training books,
  not the held-out ones.
- **Gates on epoch_3: FAIL.** dialog `0/118`, math `0/38`, enru LM `0/214`,
  enru tool `214/214` (deterministic branch), mathbench `300/300`
  (weight-independent). Log `kokan/runs/v5_books_v1/gates_epoch3.log`.
- Compared with v0.2, ppl improved `363 → 340`, but there is **no task
  transfer**. More epochs on this corpus/LR are not justified; the next
  step is a larger/more diverse corpus or a different task-data cycle.
- Full commands and stop conditions: `doc/v5_books_run.md`.

## Next
0. Books v5 plateaued at `val_loss=5.828` after 3 epochs and gates are
   `0/118, 0/38, 0/214`. Do not add more epochs on the same corpus/LR.
   Cheapest next probe: zero-init residual blocks 1–3
   (`tools/warmstart_v5.py --zero-output`) from v0.2, then 1 book epoch,
   to test whether random v4 blocks 1–3 are hurting v5. If that also
   plateaus, the bottleneck is corpus size/diversity.
1. Do not continue the same mixed 250-epoch run; `best=epoch34` is already past the val minimum.
2. Warmstart block4→1–3 is closed as FAIL; do not retry it without a new idea.
3. Longctx v5 W=640 is closed as FAIL/overfit. Parity is proven, so the
   remaining problem is **generalisation**, not inference. Next experiment
   must change data/curriculum or model regularisation, not just add epochs:
   e.g. more distinct pairs, lower LR with early stop, or a held-out check
   before scaling distances.
4. Only after short-range longctx generalises, scale to 2048 then 8192 with
   ALiBi (no VPp extension needed).
5. Consider LayerNorm/RMSNorm only if instability appears.
6. Treat `enru_tool`/`mathbench` as deterministic regressions, not as
   evidence that the LM weights work.
