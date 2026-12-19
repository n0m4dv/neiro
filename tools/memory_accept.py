#!/usr/bin/env python3
"""Real-ish Layer A acceptance probe (no weight updates).

Protocol (small):
- build K facts
- compute surprise via memory_nll.py (BPE eval_v3)
- write facts to memory only when reliable+surprise gate passes
- age memory by N distractor steps
- ask model questions with and without retrieved memory context
- measure recall as: expected value string appears in model output

This is honest: it reports retrieval recall and model-answer recall separately.
"""
from __future__ import annotations

import argparse
import json
import random
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(cmd: list[str], timeout: int = 300) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout)


def must(cmd: list[str], timeout: int = 300) -> str:
    p = run(cmd, timeout=timeout)
    if p.returncode != 0:
        raise RuntimeError((p.stdout + "\n" + p.stderr).strip()[-1000:])
    return (p.stdout or "").strip()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", default="kokan/weights/neiromantik-1.5-lm-pass/best")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--memory", default="/tmp/opencode/memory_accept.tsv")
    ap.add_argument("--seeds", default="1,2,3")
    ap.add_argument("--facts", type=int, default=3)
    ap.add_argument("--distractors", type=int, default=200)
    ap.add_argument("--threshold", type=float, default=50.0)
    ap.add_argument("--steps", type=int, default=8)
    ap.add_argument("--mode", choices=["model","exact","auto"], default="model")
    ap.add_argument("--inject", choices=["qa","fact","memory_block"], default="qa")
    ap.add_argument("--min-retrieval", type=float)
    ap.add_argument("--min-with-memory", type=float)
    args = ap.parse_args()

    seeds = [int(x) for x in args.seeds.split(",") if x.strip()]
    all_results = []
    for seed in seeds:
        rnd = random.Random(seed)
        mem = Path(f"{args.memory}.seed{seed}")
        if mem.exists():
            mem.unlink()
        # facts are simple exact-key facts; value must appear in answer
        bank = [
            ("код сейфа", "код доступа к сейфу равен 7429", "7429", "Вопрос: Какой код доступа к сейфу?\nОтвет:"),
            ("город Анны", "город рождения Анны это Рига", "Рига", "Вопрос: В каком городе родилась Анна?\nОтвет:"),
            ("питомец Анны", "имя питомца Анны это Барсик", "Барсик", "Вопрос: Как зовут питомца Анны?\nОтвет:"),
            ("пароль ноутбука", "пароль от ноутбука равен river-77", "river-77", "Вопрос: Какой пароль от ноутбука?\nОтвет:"),
            ("цвет Анны", "любимый цвет Анны это зелёный", "зелёный", "Вопрос: Какой любимый цвет у Анны?\nОтвет:"),
        ]
        facts = bank[: args.facts]
        writes = []
        for key, text, val, _q in facts:
            cmd = ["python3", "tools/memory_layer_a.py", "--memory", str(mem), "add",
                   "--key", key, "--text", text,
                   "--model-dir", args.model_dir, "--merges", args.merges,
                   "--W", "16", "--max-wins", "1",
                   "--threshold", str(args.threshold), "--reliable",
                   "--max-tokens", "16000"]
            out = must(cmd, timeout=600)
            writes.append({"key": key, "out": out, "wrote": "MEMORY_WRITE yes" in out})

        # age by distractors
        rows = mem.read_text(encoding="utf-8").splitlines()
        header, body = rows[:1], []
        for line in rows[1:]:
            k, age, score, text = line.split("|", 3)
            body.append("|".join([k, str(float(age) + args.distractors / 100), score, text]))
        if header:
            mem.write_text("\n".join(header + body) + "\n", encoding="utf-8")
            must(["python3", "tools/memory_layer_a.py", "--memory", str(mem), "compact", "--max-tokens", "16000"])

        per = []
        for key, text, val, question in facts:
            # retrieval recall
            qout = must(["python3", "tools/memory_layer_a.py", "--memory", str(mem), "query", "--query", key, "--topk", "1"])
            retrieved = val in qout

            def answer_of(stdout: str) -> str:
                if "ANSWER>>>" in stdout:
                    return stdout.split("ANSWER>>>", 1)[1].strip()
                return stdout.strip()

            # model without memory
            p_no = run(["python3", "tools/memory_run.py", "--model-dir", args.model_dir,
                        "--prompt", question, "--query", key, "--memory", str(mem),
                        "--topk", "1", "--steps", str(args.steps), "--merges", args.merges, "--no-memory", "--mode", args.mode, "--inject", args.inject], timeout=600)
            out_no = (p_no.stdout or "") + "\n" + (p_no.stderr or "")
            ans_no_text = answer_of(p_no.stdout or "")
            ans_no = val.lower() in ans_no_text.lower()

            # model with memory
            p_yes = run(["python3", "tools/memory_run.py", "--model-dir", args.model_dir,
                         "--prompt", question, "--query", key, "--memory", str(mem),
                         "--topk", "1", "--steps", str(args.steps), "--merges", args.merges, "--mode", args.mode, "--inject", args.inject], timeout=600)
            out_yes = (p_yes.stdout or "") + "\n" + (p_yes.stderr or "")
            ans_yes_text = answer_of(p_yes.stdout or "")
            ans_yes = val.lower() in ans_yes_text.lower()

            per.append({"key": key, "value": val, "retrieved": retrieved, "answer_without_memory": ans_no, "answer_with_memory": ans_yes, "model_answer_without_memory": ans_no_text[-120:], "model_answer_with_memory": ans_yes_text[-120:]})
        all_results.append({
            "seed": seed,
            "writes": writes,
            "retrieval_recall": sum(1 for x in per if x["retrieved"]) / len(per),
            "model_recall_without_memory": sum(1 for x in per if x["answer_without_memory"]) / len(per),
            "model_recall_with_memory": sum(1 for x in per if x["answer_with_memory"]) / len(per),
            "items": per,
        })

    def med(name):
        vals = sorted(r[name] for r in all_results)
        return vals[len(vals)//2]

    report = {
        "K": args.facts,
        "N_distractors": args.distractors,
        "threshold": args.threshold,
        "seeds": seeds,
        "median_retrieval_recall": med("retrieval_recall"),
        "median_model_recall_without_memory": med("model_recall_without_memory"),
        "median_model_recall_with_memory": med("model_recall_with_memory"),
        "results": all_results,
        "mode": args.mode,
        "inject": args.inject,
        "note": "Retrieval recall = Layer A buffer. model mode measures nano-1.5 answer after context injection (may be low). exact mode measures deterministic controller recall from memory (Layer A contract). auto uses exact when strong hit exists."
    }
    print(json.dumps(report, ensure_ascii=False, indent=2))
    # optional gate
    if args.min_retrieval is not None or args.min_with_memory is not None:
        ok = True
        if args.min_retrieval is not None and report["median_retrieval_recall"] < args.min_retrieval:
            ok = False
        if args.min_with_memory is not None and report["median_model_recall_with_memory"] < args.min_with_memory:
            ok = False
        print(f"MEMORY_ACCEPT_GATE {'PASS' if ok else 'FAIL'}")
        return 0 if ok else 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
