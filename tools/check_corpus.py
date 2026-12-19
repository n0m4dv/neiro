#!/usr/bin/env python3
"""Проверить диалоговый corpus перед обучением.

Usage:
    python3 tools/check_corpus.py CORPUS VOCAB [WINDOW]

Проверяет:
  1. чётное число непустых реплик (пары вопрос/ответ);
  2. все символы есть в словаре чекпоинта (V=215, без расширения словаря);
  3. каждая пара промпт + ответ укладывается в окно WINDOW (по умолчанию 128).

Печатает `CORPUS OK pairs=N max_len=M` или завершается с ошибкой.
"""
from __future__ import annotations

import sys
from pathlib import Path


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: check_corpus.py CORPUS VOCAB [WINDOW]", file=sys.stderr)
        return 2
    corpus = Path(sys.argv[1]).read_text(encoding="utf-8", errors="ignore")
    vocab = set(Path(sys.argv[2]).read_text(encoding="utf-8"))
    window = int(sys.argv[3]) if len(sys.argv) > 3 else 128

    lines = [
        line.strip()
        for line in corpus.splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]
    if not lines:
        print("CORPUS FAIL: нет реплик", file=sys.stderr)
        return 1
    if len(lines) % 2:
        print(f"CORPUS FAIL: нечётное число реплик ({len(lines)})", file=sys.stderr)
        return 1

    bad: dict[str, list[int]] = {}
    for i, line in enumerate(lines, 1):
        for ch in line:
            if ch not in vocab:
                bad.setdefault(ch, []).append(i)
    if bad:
        shown = ", ".join(
            f"{ch!r}@{v[0]}" for ch, v in sorted(bad.items())[:12]
        )
        print(f"CORPUS FAIL: символы вне словаря: {shown}", file=sys.stderr)
        return 1

    max_len = 0
    over: list[tuple[int, int]] = []
    for i in range(0, len(lines), 2):
        n = len(lines[i]) + 1 + len(lines[i + 1]) + 1
        max_len = max(max_len, n)
        if n > window:
            over.append((i // 2 + 1, n))
    if over:
        print(f"CORPUS FAIL: пары длиннее {window}: {over[:8]}", file=sys.stderr)
        return 1

    print(f"CORPUS OK pairs={len(lines) // 2} max_len={max_len}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
