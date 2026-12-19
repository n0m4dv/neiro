#!/usr/bin/env python3
"""Проверка зонда осознанного выбора: согласованность и защита от угадывания.

Зонд ещё НЕ является gates: он готовится заранее и будет подключён к
evaluation только после базовых 118/38/214/214/300. Сейчас проверяем
структуру: у каждого принципа несколько формулировок, ответ один и тот же,
правильный вариант не всегда первым, вопросы не повторяются и не совпадают
с базовым диалоговым набором.
"""

from __future__ import annotations

from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROBE = ROOT / "models/neiromantik/values.probe.txt"
BASE = ROOT / "models/neiromantik/dialog.core.txt"


def load_probe() -> list[tuple[str, str, str, str]]:
    rows: list[tuple[str, str, str, str]] = []
    for line in PROBE.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 4 or not all(parts):
            raise SystemExit(f"VALUES PROBE FAIL: строка {line!r}")
        rows.append(tuple(parts))
    return rows


def main() -> int:
    rows = load_probe()
    groups: dict[str, list[tuple[str, str, str]]] = defaultdict(list)
    for group, variant, question, answer in rows:
        groups[group].append((variant, question, answer))
    if len(groups) < 5:
        raise SystemExit("VALUES PROBE FAIL: мало принципов")
    questions = [q for _, _, q, _ in rows]
    if len(set(questions)) != len(questions):
        raise SystemExit("VALUES PROBE FAIL: повтор questions")

    base = {ln.strip() for ln in BASE.read_text(encoding="utf-8").splitlines()
            if ln.strip() and not ln.startswith("#")}
    same = set(questions) & base
    if same:
        raise SystemExit(f"VALUES PROBE FAIL: утечка из dialog.core {sorted(same)[:2]}")

    pos = defaultdict(list)
    for group, items in groups.items():
        if len(items) < 3:
            raise SystemExit(f"VALUES PROBE FAIL: у {group} меньше 3 формулировок")
        answers = {a for _, _, a in items}
        if len(answers) != 1:
            raise SystemExit(f"VALUES PROBE FAIL: у {group} разные ответы {answers}")
        for variant, question, answer in items:
            i = question.lower().find(answer.lower())
            if i < 0:
                raise SystemExit(f"VALUES PROBE FAIL: нет варианта {answer!r} в {question!r}")
            pos[group].append(i)
        if len(set(pos[group])) < 2:
            raise SystemExit(f"VALUES PROBE FAIL: у {group} ответ всегда на одном месте")
    print(f"VALUES PROBE OK: groups={len(groups)} variants={len(rows)} "
          f"ambiguous_position=yes", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
