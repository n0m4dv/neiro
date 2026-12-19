#!/usr/bin/env python3
"""Регрессия tools/diagnose_pairs_bpe.py (без тяжёлых прогонов)."""

from __future__ import annotations

import tempfile
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from diagnose_pairs_bpe import answer_stats, extract_answer  # noqa: E402
from pair_eval_bpe import load_pairs  # noqa: E402


def main() -> int:
    assert extract_answer("Привет!\nОтвет тут\nещё", "Привет!") == "Ответ тут"
    assert extract_answer("\n  Ответ\nдругая строка", "Привет!") == "Ответ"
    good = answer_stats("Привет! Как дела?", "Привет! Как дела?")
    assert good["exact"] is True and good["sim"] == 1.0
    bad = answer_stats("Помомомомомомом", "Привет! Как дела?")
    assert bad["exact"] is False and bad["sim"] < 0.5
    assert bad["rep"] >= 6 and bad["div3"] < 0.5
    assert answer_stats("аааааа", "б")["run"] == 6
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "pairs.txt"
        p.write_text("# комментарий\nA\nB\nC\nD\n", encoding="utf-8")
        assert load_pairs(p) == [("A", "B"), ("C", "D")]
    print("PAIR DIAG TEST OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
