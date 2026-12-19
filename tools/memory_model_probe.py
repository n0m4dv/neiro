#!/usr/bin/env python3
"""Compare memory injection formats for model-mode (no weight updates).

Measures whether the model answer contains the expected value when memory is
injected in different formats. Honest diagnostic, not a training step.
"""
from __future__ import annotations

import argparse
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

BANK = [
    ("код сейфа", "код доступа к сейфу равен 7429", "7429", "Вопрос: Какой код доступа к сейфу?\nОтвет:"),
    ("город Анны", "город рождения Анны это Рига", "Рига", "Вопрос: В каком городе родилась Анна?\nОтвет:"),
    ("питомец Анны", "имя питомца Анны это Барсик", "Барсик", "Вопрос: Как зовут питомца Анны?\nОтвет:"),
    ("пароль ноутбука", "пароль от ноутбука равен river-77", "river-77", "Вопрос: Какой пароль от ноутбука?\nОтвет:"),
    ("цвет Анны", "любимый цвет Анны это зелёный", "зелёный", "Вопрос: Какой любимый цвет у Анны?\nОтвет:"),
]


def run(cmd: list[str], timeout: int = 600) -> str:
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout)
    return (p.stdout or "") + ("\n" + p.stderr if p.stderr else "")


def answer_of(stdout: str) -> str:
    if "ANSWER>>>" in stdout:
        return stdout.split("ANSWER>>>", 1)[1].split("MODE_USED=",1)[0].strip()
    return stdout.strip()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", default="kokan/weights/neiromantik-1.5-lm-pass/best")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--memory", default="/tmp/opencode/memory_model_probe.tsv")
    ap.add_argument("--steps", type=int, default=8)
    args = ap.parse_args()

    injects = ["qa", "fact", "memory_block"]
    mem = Path(args.memory)
    if mem.exists():
        mem.unlink()
    # write all facts (reliable)
    for key, text, _val, _q in BANK:
        run(["python3", "tools/memory_layer_a.py", "--memory", str(mem), "add", "--key", key,
             "--text", text, "--surprise", "10", "--threshold", "2", "--reliable"])

    report = {"model": args.model_dir, "injects": {}}
    for inj in injects:
        items = []
        ok = 0
        for key, _text, val, question in BANK:
            out = run(["python3", "tools/memory_run.py", "--model-dir", args.model_dir,
                       "--prompt", question, "--query", key, "--memory", str(mem),
                       "--topk", "1", "--steps", str(args.steps), "--merges", args.merges,
                       "--mode", "model", "--inject", inj], timeout=600)
            ans = answer_of(out)
            hit = val.lower() in ans.lower()
            ok += 1 if hit else 0
            items.append({"key": key, "expected": val, "hit": hit, "answer": ans[-120:]})
        report["injects"][inj] = {"recall": ok / len(BANK), "ok": ok, "total": len(BANK), "items": items}
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
