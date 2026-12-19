#!/usr/bin/env python3
"""Регрессия выбора кандидата по gates: скрининг, разбор лога, отсутствие весов."""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from gates_candidate import (WEIGHTS, all_gates, parse_gate_log,  # noqa: E402
                             read_candidates)

TSV = ("checkpoint\tdialog\tmath\tenru_lm\tenru_tool\tlm_val\n"
       "epoch_3\t0/118\t0/38\t0/214\t214/214\t4.801464\n"
       "epoch_40\t8/118\t0/38\t0/214\t214/214\t7.320274\n"
       "good\t118/118\t38/38\t214/214\t214/214\t4.1\n"
       "partial\t118/118\t38/38\t214/214\t-\t4.2\n"
       "missing\t118/118\t38/38\t214/214\t214/214\t4.3\n")

LOG = """NANO1_EVAL model=good
PAIR_EVAL_BPE corpus=dialog.core.txt pairs=118 total=118 offset=0 exact=118
PAIR_EVAL_BPE corpus=mathanalysis.short.txt pairs=38 total=38 offset=0 exact=38
PAIR_EVAL_BPE corpus=enru.core.txt pairs=214 total=214 offset=0 exact=214
PAIR_EVAL_BPE corpus=enru.core.txt pairs=214 total=214 offset=0 exact=214
NANO1_DIAG start limit=8
NANO1_DIAG done
MATHBENCH accuracy= 1  right= 300  total= 300  seed= 777013  count= 300
NANO1_EVAL DONE
"""


def main() -> int:
    got = parse_gate_log(LOG)
    if not all_gates(got):
        raise SystemExit(f"GATES TEST FAIL: разбор полного лога: {got}")
    bad = parse_gate_log(LOG.replace("right= 300", "right= 299"))
    if all_gates(bad):
        raise SystemExit(f"GATES TEST FAIL: 299/300 принят: {bad}")

    with tempfile.TemporaryDirectory(prefix="neiro_gates_candidate_") as td:
        tmp = Path(td)
        sweep = tmp / "sweep.tsv"
        sweep.write_text(TSV, encoding="utf-8")
        for name in ("good", "partial"):
            d = tmp / name
            d.mkdir()
            for f in WEIGHTS:
                (d / f).touch()
        rows = read_candidates(sweep, tmp)
        names = [str(r["name"]) for r in rows]
        if names != ["good", "partial", "missing"]:
            raise SystemExit(f"GATES TEST FAIL: кандидаты {names}")
        if rows[0]["complete"] is not True or rows[2]["complete"] is not False:
            raise SystemExit("GATES TEST FAIL: проверка полноты весов")
        out = tmp / "candidate.txt"
        res = subprocess.run(
            [sys.executable, str(ROOT / "tools/gates_candidate.py"),
             "--sweep", str(sweep), "--model-root", str(tmp),
             "--out", str(out)], cwd=ROOT, capture_output=True,
            encoding="utf-8")
        if res.returncode != 0:
            print(res.stdout, res.stderr, file=sys.stderr)
            return 1
        text = out.read_text(encoding="utf-8").strip()
        if text != str(tmp / "good"):
            raise SystemExit(f"GATES TEST FAIL: out={text!r}")
    print("GATES CANDIDATE OK screen/parse/missing")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
