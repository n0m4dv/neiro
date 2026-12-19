#!/usr/bin/env python3
"""Регрессия prep_longctx: окна, иголка, cue, валидационная изоляция."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from build_bpe_merges import decode_bpe  # noqa: E402
from prep_task_bpe import load_pairs, read_nrw1_column  # noqa: E402

DISTANCES = [0, 4, 8]
W = 128


def main() -> int:
    pairs = load_pairs(ROOT / "models/neiromantik/dialog.core.txt")
    merges = [tuple(map(int, line.split()))
              for line in (ROOT / "kokan/ru_v02/ids/merges.txt").read_text(
                  encoding="ascii").splitlines() if line.strip()]
    with tempfile.TemporaryDirectory(prefix="neiro_longctx_prep_") as td:
        tmp = Path(td)
        out = tmp / "longctx"
        res = subprocess.run(
            [sys.executable, str(ROOT / "tools/prep_longctx_bpe.py"),
             "--distances", ",".join(map(str, DISTANCES)),
             "--W", str(W), "--out-dir", str(out)],
            cwd=ROOT, capture_output=True, encoding="utf-8")
        if res.returncode != 0:
            print(res.stdout, res.stderr, file=sys.stderr)
            return 1
        meta = json.loads((out / "meta.json").read_text(encoding="utf-8"))
        train = read_nrw1_column(out / "ids.nrw")
        val = read_nrw1_column(out / "ids_val.nrw")
        ntrain = meta["train_windows"]
        nval = meta["val_windows"]
        if (len(train) != ntrain * W or len(val) != nval * W
                or ntrain != len(DISTANCES) * meta["train_pairs"]
                or nval != len(DISTANCES) * meta["val_pairs"]):
            raise SystemExit(f"LONGCTX PREP FAIL: windows {ntrain}/{nval}")
        train_text = []
        for i in range(ntrain):
            ids = [int(v - 4096) for v in train[i * W:(i + 1) * W]
                   if int(v - 4096) != 2301]
            text = decode_bpe(ids, merges).decode("utf-8", errors="replace")
            train_text.append(text)
            if "Ответ:" not in text:
                raise SystemExit(f"LONGCTX PREP FAIL: нет cue в окне {i}")
        # val-вопрос может встретиться в train как *ответ* другой пары
        # ("Привет!" → "Привет! Как дела?"), но не должен начинать train-окно.
        for q, a in pairs[::10]:
            if any(text.startswith(q + "\n") for text in train_text):
                raise SystemExit(f"LONGCTX PREP FAIL: val-пара в train: {q!r}")
        for j in range(nval):
            ids = [int(v - 4096) for v in val[j * W:(j + 1) * W]
                   if int(v - 4096) != 2301]
            text = decode_bpe(ids, merges).decode("utf-8", errors="replace")
            if "Ответ:" not in text:
                raise SystemExit(f"LONGCTX PREP FAIL: нет cue в val-окне {j}")
        # compact-режим: единственный перевод строки до ответа — перед CUE,
        # поэтому ANSWER_ONLY=1 в train_v4.nr не захватывает filler.
        compact_out = tmp / "longctx_compact"
        res = subprocess.run(
            [sys.executable, str(ROOT / "tools/prep_longctx_bpe.py"),
             "--distances", "0,8,512", "--W", "640", "--compact",
             "--out-dir", str(compact_out)],
            cwd=ROOT, capture_output=True, encoding="utf-8")
        if res.returncode != 0:
            print(res.stdout, res.stderr, file=sys.stderr)
            return 1
        cmeta = json.loads((compact_out / "meta.json").read_text(encoding="utf-8"))
        if cmeta.get("compact") is not True:
            raise SystemExit("LONGCTX PREP FAIL: compact не записан в meta")
        cids = read_nrw1_column(compact_out / "ids.nrw")
        for i in range(cmeta["train_windows"]):
            ids = [int(v - 4096) for v in cids[i * 640:(i + 1) * 640]
                   if int(v - 4096) != 2301]
            text = decode_bpe(ids, merges).decode("utf-8", errors="replace")
            if text.count("\n") != 2 or not text.split("\n")[1].startswith("Ответ:"):
                raise SystemExit(f"LONGCTX PREP FAIL: compact-окно {i}: {text[:80]!r}")
    print(f"LONGCTX PREP OK train={ntrain} val={nval} "
          f"distances={DISTANCES} compact=OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
