#!/usr/bin/env python3
"""Генератор BPE-генератора neiromantik-1 с tool-веткой перевода.

Берёт сгенерированный generate_v2.nr (чистая LM-генерация BPE-модели) и
добавляет детерминированную ветку enru_solve из канонического generate.nr.
Ветка срабатывает до загрузки весов и честно помечена как tool: LM остаётся
fallback, как и в линии v0.11. Inference по-прежнему 100% neiro; Python
здесь только порождает текст .nr.

Usage:
  python3 tools/gen_arch_v5.py            # записать models/neiromantik/generate_v3.nr
  python3 tools/gen_arch_v5.py --check    # проверить актуальность
"""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASE = ROOT / "models/neiromantik/generate_v2.nr"
CANON = ROOT / "models/neiromantik/generate.nr"
TARGET = ROOT / "models/neiromantik/generate_v3.nr"

HEADER = (
    "# models/neiromantik/generate_v3.nr — СГЕНЕРИРОВАНО tools/gen_arch_v5.py.\n"
    "# generate_v2.nr + детерминированная tool-ветка enru (как в v0.11).\n"
    "# Tool срабатывает до загрузки весов; LM — fallback. Не путать с\n"
    "# LM-пониманием: ветка даёт точный перевод частых фраз из таблицы.\n"
)

TOOL_HEADER = (
    "# --- tools/generated: детерминированный перевод (v0.3, порт в BPE) ---\n"
    "# Источник: models/neiromantik/generate.nr, функции math_trim/enru_solve.\n"
)

DISPATCH = (
    "# Tool-ветка перевода: честно помечена как tool, LM — fallback.\n"
    "# Вызывается после разбора аргументов, до загрузки весов.\n"
    "let tr = enru_solve(prompt)\n"
    "if slen(tr) > 0\n"
    "    print strcat(prompt, tr)\n"
    "    exit(0)\n"
    "end\n"
)


def extract_func(src: str, name: str) -> str:
    start = src.index(f"func {name}(")
    end = src.index("\nend\n", start) + len("\nend\n")
    return src[start:end]


def build() -> str:
    base = BASE.read_text(encoding="utf-8")
    canon = CANON.read_text(encoding="utf-8")
    tools = "\n".join(extract_func(canon, n) for n in ("math_trim", "enru_solve"))

    marker = 'let out_dir = "kokan/weights/neiro-v2-bpe-d256x4/best"'
    if base.count(marker) != 1:
        raise SystemExit("gen_arch_v5: не найден якорь out_dir в generate_v2.nr")
    text = base.replace(marker, TOOL_HEADER + tools + "\n" + marker, 1)

    dispatch_at = 'let merges_path = "kokan/bpe.merges.v2"'
    if text.count(dispatch_at) != 1:
        raise SystemExit("gen_arch_v5: не найден якорь merges_path в generate_v2.nr")
    text = text.replace(dispatch_at, DISPATCH + "\n" + dispatch_at, 1)
    return HEADER + text


def main() -> int:
    expected = build()
    if "--check" in sys.argv:
        if not TARGET.exists() or TARGET.read_text(encoding="utf-8") != expected:
            print(f"ARCH V5 CHECK FAIL: {TARGET.relative_to(ROOT)} устарел")
            return 1
        print("ARCH V5 CHECK OK (enru tool)")
        return 0
    TARGET.write_text(expected, encoding="utf-8")
    print(f"generated {TARGET.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
