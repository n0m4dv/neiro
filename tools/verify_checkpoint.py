#!/usr/bin/env python3
"""Прогнать официальные gates одного чекпоинта и напечатать честные дроби.

С 2026-11-30 LM-ветка использует tools/generate_v2_matched.nr (токен 10 после
BPE, как в prep_task_bpe.py); tool- и mathbench-ветки не менялись.

Usage: python3 tools/verify_checkpoint.py MODEL [--log PATH]

Возвращает 0 и при FAIL — результат важен как данных, а не как ошибка скрипта.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

from gates_candidate import all_gates, verify  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("model")
    ap.add_argument("--log", type=Path, default=None)
    args = ap.parse_args()

    model = Path(args.model)
    if not model.is_absolute():
        model = ROOT / model
    ok, got, text = verify(model)
    parts = []
    for key in ("dialog", "math", "enru_lm", "enru_tool", "mathbench"):
        frac = got.get(key)
        parts.append(f"{key}={frac[0]}/{frac[1]}" if frac else f"{key}=none")
    print(" ".join(parts))
    print(f"ALL_GATES={'PASS' if ok and all_gates(got) else 'FAIL'}")
    if args.log is not None:
        args.log.parent.mkdir(parents=True, exist_ok=True)
        args.log.write_text(text, encoding="utf-8")
        print(f"raw_log={args.log}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
