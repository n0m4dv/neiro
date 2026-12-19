#!/usr/bin/env python3
"""Регрессия long-context gate: exact обязан быть на каждом нужном расстоянии."""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from longctx_eval import gate_result  # noqa: E402

ROWS = [
    {"distance": 0, "gen": "v2", "exact": 1},
    {"distance": 512, "gen": "kv", "exact": 1},
    {"distance": 2048, "gen": "kv", "exact": 0},
    {"distance": 8192, "gen": "kv", "exact": 1},
]
NEED = {512, 2048, 8192}


def main() -> int:
    ok, missing = gate_result(ROWS, NEED)
    if ok or missing != [2048]:
        raise SystemExit(f"LONGCTX GATE TEST FAIL: {ok} {missing}")
    ok, missing = gate_result(
        [r for r in ROWS if r["gen"] == "kv" and r["exact"] == 1], NEED)
    if ok or missing != [2048]:
        raise SystemExit(f"LONGCTX GATE TEST FAIL (v2 подмена): {ok} {missing}")
    ok, missing = gate_result(
        [{"distance": d, "gen": "kv", "exact": 1} for d in NEED], NEED)
    if not ok or missing:
        raise SystemExit(f"LONGCTX GATE TEST FAIL (все сдал): {ok} {missing}")
    print("LONGCTX GATE OK exact/distance/v2-isolation")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
