#!/usr/bin/env python3
"""Регрессия v0.7.0.4: generate_kv.nr должен совпадать с generate_v2.nr.

Проверяем две вещи:
  1) сгенерированный скрипт воспроизводим из tools/gen_arch_kv.py;
  2) на коротких промптах greedy-генерация с KV-кэшем побитово даёт тот же
     вывод, что и штатный generate_v2.nr (оба читают одну и ту же модель).

Тест лёгкий: NEIRO_NCPU=1, без тяжёлых бенчмарков. Запускать на SMT-ядре
(`taskset -c 1 python3 tools/test_kv_gen.py`), чтобы не мешать обучению.
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

from gen_arch_kv import kv_script  # noqa: E402

MODEL = ROOT / "kokan" / "weights" / "neiromantik-1" / "best"
MERGES = ROOT / "kokan" / "ru_v02" / "ids" / "merges.txt"
PROMPTS = (
    "Привет!",
    "Здравствуй!",
    "Как тебя зовут?",
    "Привет, мир!",
    "2+2=",
    "Переведи на английский: привет",
)
STEPS = "12"


def run(script: str, prompt: str) -> str:
    env = os.environ.copy()
    env["NEIRO_NCPU"] = "1"
    env["NEIROMANTIK_BPE_MERGES"] = str(MERGES)
    cmd = [str(ROOT / "ni"), str(ROOT / "models" / "neiromantik" / script),
           str(MODEL), prompt, STEPS, "0", "0", "0", "-1", "0", "8", "1"]
    res = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
    if res.returncode != 0:
        raise AssertionError(f"{script} rc={res.returncode}: {res.stderr[:400]}")
    return res.stdout


def main() -> int:
    target = ROOT / "models" / "neiromantik" / "generate_kv.nr"
    if target.read_text(encoding="utf-8") != kv_script():
        raise AssertionError("generate_kv.nr устарел: python3 tools/gen_arch_kv.py")
    for prompt in PROMPTS:
        a = run("generate_v2.nr", prompt)
        b = run("generate_kv.nr", prompt)
        if a != b:
            raise AssertionError(
                f"KV != v2 для {prompt!r}:\n v2={a!r}\n kv={b!r}")
    print("KV GEN OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
