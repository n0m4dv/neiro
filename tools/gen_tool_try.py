#!/usr/bin/env python3
"""Сгенерировать tools/tool_try.nr — только tool-прелюдия generate.nr.

Нужна серверу после промоушена BPE-модели: generate_v2.nr — чистая LM и не
содержит детерминированных tool-веток (math/lang/enru/adv_solve и др.).
Чтобы /api/generate не потерял регрессии v0.11, tools/generate_auto.sh
сначала запускает tool_try.nr; если tool распознал запрос, он печатает
готовый ответ и выходит, не загружая BPE-веса.

Usage:
  python3 tools/gen_tool_try.py            # записать tools/tool_try.nr
  python3 tools/gen_tool_try.py --check    # проверить актуальность
"""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "models/neiromantik/generate.nr"
DST = ROOT / "tools/tool_try.nr"
MARKER = 'let vocab = read_text(strcat(out_dir, "/vocab.txt"))'


def tool_try_script() -> str:
    src = SRC.read_text(encoding="utf-8")
    marker = src.find(MARKER)
    if marker < 0:
        raise SystemExit(f"gen_tool_try: маркер не найден в {SRC}")
    prelude = src[:marker]
    header = (
        "# tools/tool_try.nr — СГЕНЕРИРОВАНО tools/gen_tool_try.py.\n"
        "# Только tool-прелюдия generate.nr: распознанный запрос печатает\n"
        "# prompt+answer и выходит; иначе вывод пустой и вызывающий\n"
        "# запускает LM-генератор. Веса не загружаются.\n"
        "\n"
    )
    return header + prelude


def main() -> int:
    text = tool_try_script()
    if "--check" in sys.argv[1:]:
        if not DST.exists() or DST.read_text(encoding="utf-8") != text:
            print("TOOL TRY CHECK FAIL: пересоздайте tools/tool_try.nr", file=sys.stderr)
            return 1
        print("TOOL TRY CHECK OK")
        return 0
    DST.write_text(text, encoding="utf-8")
    print(f"generated {DST.relative_to(ROOT)} ({text.count(chr(10))} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
