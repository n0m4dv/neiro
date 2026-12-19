#!/usr/bin/env python3
"""Точность char-модели на корпусе «вопрос/ответ».

Usage:
    python3 tools/pair_eval.py MODEL CORPUS [STEPS]

Для каждой пары запускает generate.nr с greedy (temp=0), stop_nl=1 и
сравнивает первую строку ответа с эталоном. tool-ветки generate.nr работают
как есть: для langcode.core.txt это точность tool, для dialog/analysis — LM.
Печатает `PAIR_EVAL corpus=... pairs=N exact=K`.
"""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NI = ROOT / "ni"
GEN = ROOT / "models/neiromantik/generate.nr"


def norm(s: str) -> str:
    # Историческая метрика 117/118 не различает тире и дефис в ответах.
    return s.replace("\u2014", "-").replace("\u2013", "-")


def load_pairs(path: Path) -> list[tuple[str, str]]:
    lines = [
        line.strip()
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]
    if len(lines) % 2:
        raise SystemExit(f"pair_eval: нечётное число реплик в {path}")
    return list(zip(lines[::2], lines[1::2]))


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: pair_eval.py MODEL CORPUS [STEPS]", file=sys.stderr)
        return 2
    model = sys.argv[1]
    corpus = Path(sys.argv[2])
    steps = sys.argv[3] if len(sys.argv) > 3 else "128"
    pairs = load_pairs(corpus)
    exact = 0
    for q, want in pairs:
        out = subprocess.run(
            [str(NI), str(GEN), model, q, steps, "0", "0", "0", "-1", "0", "8", "0", "1"],
            cwd=ROOT,
            capture_output=True,
            text=True,
        ).stdout
        if out.startswith(q):
            out = out[len(q):]
        ans = out.lstrip("\n ").split("\n", 1)[0].rstrip()
        if norm(ans) == norm(want):
            exact += 1
    print(f"PAIR_EVAL corpus={corpus.name} pairs={len(pairs)} exact={exact}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
