#!/usr/bin/env python3
"""M1b: small honest eval harness for tools/scratchpad_run.py.

No training, no weight updates. Fixed controlled cases:
- memory_controller: exact/stem-fallback memory lookups
- math_controller: simple arithmetic
- model fallback: source must be model when no verified answer exists

This is NOT a general benchmark.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(cmd: list[str], timeout: int = 300) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout)


def must(cmd: list[str], timeout: int = 300) -> str:
    p = run(cmd, timeout=timeout)
    if p.returncode != 0:
        raise RuntimeError((p.stdout + "\n" + p.stderr).strip()[-1000:])
    return p.stdout


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", default="kokan/weights/neiromantik-1.5-lm-pass/best")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--steps", type=int, default=4)
    ap.add_argument("--json-out", default="")
    args = ap.parse_args()

    with tempfile.TemporaryDirectory(prefix="m1b_scratchpad_") as td:
        mem = Path(td) / "memory.tsv"
        facts = [
            ("код сейфа;;сейф", "код доступа к сейфу равен 7429"),
            ("город Анны;;Рига", "город рождения Анны это Рига"),
            ("пароль ноутбука;;пароль", "пароль от ноутбука равен river-77"),
        ]
        for key, text in facts:
            must(["python3", "tools/memory_layer_a.py", "--memory", str(mem), "add",
                  "--key", key, "--text", text, "--surprise", "10", "--threshold", "2", "--reliable"], timeout=60)

        cases = [
            {"name": "memory_exact_key", "q": "код сейфа", "expect_final": "7429", "expect_source": "memory_controller"},
            {"name": "memory_question_stem", "q": "В каком городе родилась Анна?", "expect_final": "Рига", "expect_source": "memory_controller"},
            {"name": "memory_password", "q": "Какой пароль от ноутбука?", "expect_final": "river-77", "expect_source": "memory_controller"},
            {"name": "math_add", "q": "Сколько будет 2+2?", "expect_final": "4", "expect_source": "math_controller"},
            {"name": "math_div", "q": "Сколько будет 15 / 3?", "expect_final": "5", "expect_source": "math_controller"},
            {"name": "math_mul_words", "q": "Посчитай 7 умножить на 8", "expect_final": "56", "expect_source": "math_controller"},
            {"name": "math_parens", "q": "Сколько будет (10 - 3) * 2?", "expect_final": "14", "expect_source": "math_controller"},
            {"name": "fallback_greeting", "q": "Привет! Как дела?", "expect_final": None, "expect_source": "model"},
            {"name": "fallback_unknown", "q": "Кто такой неизвестный персонаж Зорбл?", "expect_final": None, "expect_source": "model"},
        ]

        results = []
        for c in cases:
            cmd = ["python3", "tools/scratchpad_run.py",
                   "--question", c["q"], "--memory", str(mem), "--json",
                   "--model-dir", args.model_dir, "--merges", args.merges,
                   "--steps", str(args.steps)]
            p = run(cmd, timeout=300)
            row = {"name": c["name"], "question": c["q"], "expect_source": c["expect_source"], "expect_final": c["expect_final"]}
            if p.returncode != 0:
                row.update({"ok": False, "error": (p.stdout + "\n" + p.stderr).strip()[-500:]})
                results.append(row)
                continue
            try:
                d = json.loads(p.stdout)
            except Exception as e:
                row.update({"ok": False, "error": f"bad json: {e}", "stdout": p.stdout[-500:]})
                results.append(row)
                continue
            got_source = d.get("source")
            got_final = d.get("final")
            ok_source = got_source == c["expect_source"]
            ok_final = True if c["expect_final"] is None else got_final == c["expect_final"]
            # fallback sanity: must return non-empty string
            if c["expect_final"] is None:
                ok_final = isinstance(got_final, str) and len(got_final.strip()) > 0
            row.update({
                "ok": bool(ok_source and ok_final),
                "got_source": got_source,
                "got_final": got_final,
                "ok_source": ok_source,
                "ok_final": ok_final,
            })
            results.append(row)

    ok_n = sum(1 for r in results if r.get("ok"))
    total = len(results)
    mem_ok = all(r["ok"] for r in results if r["name"].startswith("memory_"))
    math_ok = all(r["ok"] for r in results if r["name"].startswith("math_"))
    fallback_ok = all(r["ok"] for r in results if r["name"].startswith("fallback_"))
    passed = ok_n == total
    report = {
        "ok": ok_n,
        "total": total,
        "passed": passed,
        "memory_ok": mem_ok,
        "math_ok": math_ok,
        "fallback_behavior_ok": fallback_ok,
        "note": "Controlled smoke eval only. Fallback cases check source=model and non-empty output, not answer quality.",
        "results": results,
    }
    text = json.dumps(report, ensure_ascii=False, indent=2)
    print(text)
    if args.json_out:
        out = Path(args.json_out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(text + "\n", encoding="utf-8")
    return 0 if passed else 2


if __name__ == "__main__":
    raise SystemExit(main())
