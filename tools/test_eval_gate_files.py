#!/usr/bin/env python3
"""Регрессия: eval_nano1.sh проверяет реальные имена файлов весов.

Ошибка 0.7.0.5: в списке стояли `Wq1.nrw`, а каноническая модель грузит
`Wq_1.nrw`; из-за этого gates падал rc=2 при полностью укомплектованной модели.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
script = (ROOT / "tools/eval_nano1.sh").read_text(encoding="utf-8")
m = re.search(r"for f in(.*?); do\n", script, re.S)
if not m:
    raise SystemExit("EVAL GATE FILES FAIL: список проверки не найден")
body = re.sub(r"#.*", "", m.group(1))
names = re.findall(r"[A-Za-z0-9_]+\.(?:nrw|txt)", body)
if len(names) < 20:
    raise SystemExit(f"EVAL GATE FILES FAIL: подозрительно мало файлов: {names}")
for model in ("kokan/weights/neiromantik-1/best",
              "kokan/weights/neiromantik-1.5-task-auto/best"):
    missing = [n for n in names if not (ROOT / model / n).is_file()]
    if missing:
        raise SystemExit(f"EVAL GATE FILES FAIL: {model}: нет {missing}")
print(f"EVAL GATE FILES OK names={len(names)}")
