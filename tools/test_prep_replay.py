#!/usr/bin/env python3
"""Регрессия: LM-replay чередуется с задачными окнами и остаётся непрерывным потоком.

Проверяет ровно то, что меняет `--lm-interleave`: позиции LM-окон,
их содержимое (срез непрерывного NRW1-потока) и targets на стыке.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from prep_task_bpe import write_nrw1_column, read_nrw1_column  # noqa: E402

W = 128
N_LM = 5
N_LM_VAL = 2


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="neiro_prep_replay_") as td:
        tmp = Path(td)
        # Отличимый от task-BPE поток: id 2100..2104.
        lm = [4096 + 2100 + (i % 5)
              for i in range((N_LM + N_LM_VAL) * W + 1 + 100)]
        lm_path = tmp / "lm.nrw"
        write_nrw1_column(lm_path, lm)
        out = tmp / "out"
        res = subprocess.run(
            [sys.executable, str(ROOT / "tools/prep_task_bpe.py"),
             "--spec", "dialog.core.txt:1", "--merges",
             "kokan/ru_v02/ids/merges.txt", "--W", str(W),
             "--lm-replay", str(N_LM), "--lm-interleave",
             "--lm-replay-val", str(N_LM_VAL),
             "--lm-replay-ids", str(lm_path), "--out-dir", str(out)],
            cwd=ROOT, capture_output=True, encoding="utf-8",
        )
        if res.returncode != 0:
            print(res.stdout, res.stderr, file=sys.stderr)
            return 1
        meta = json.loads((out / "meta.json").read_text(encoding="utf-8"))
        if not meta["lm_replay_interleaved"]:
            raise SystemExit("PREP REPLAY FAIL: meta без флага интерливинга")
        ids = read_nrw1_column(out / "ids.nrw")
        n_task = meta["train_windows"] - N_LM
        if len(ids) != meta["train_windows"] * W:
            raise SystemExit(f"PREP REPLAY FAIL: {len(ids)} != "
                             f"{meta['train_windows'] * W}")
        need = N_LM * W + 1
        start = (len(lm) - need) // 10
        positions = [((j + 1) * n_task) // (N_LM + 1)
                     for j in range(N_LM)]
        for j, pos in enumerate(positions):
            # pos — номер LM-окна с единицы (1-based), как в генераторе.
            got = ids[pos * W:(pos + 1) * W]
            want = lm[start + j * W:start + (j + 1) * W]
            if got != want:
                raise SystemExit(
                    f"PREP REPLAY FAIL: LM окно {j} на позиции {pos} "
                    f"не совпадает со срезом потока")
        # Последний target каждого LM-окна — следующий токен потока,
        # то есть первый токен следующего LM-окна (кроме последнего).
        for j in range(N_LM - 1):
            tail = ids[positions[j + 1] * W]
            if tail != lm[start + (j + 1) * W]:
                raise SystemExit(f"PREP REPLAY FAIL: стык LM-окон {j}")
        if meta["lm_val_windows"] != N_LM_VAL:
            raise SystemExit("PREP REPLAY FAIL: LM-val окна не записаны в meta")
        val_ids = read_nrw1_column(out / "ids_val.nrw")
        vneed = N_LM_VAL * W + 1
        vstart = start + need + 1 + (len(lm) - need) // 3
        if vstart + vneed > len(lm):
            vstart = start + need + 1
        if val_ids[-vneed:-1] != lm[vstart:vstart + vneed - 1]:
            raise SystemExit("PREP REPLAY FAIL: LM-val срез не совпадает")
        print(f"PREP REPLAY OK windows={meta['train_windows']} "
              f"lm={N_LM} val_lm={N_LM_VAL} positions={positions}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
