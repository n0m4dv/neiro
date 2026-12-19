#!/usr/bin/env python3
"""Layer A end-to-end helper: query memory and run neiro generate_v2.

No weight updates. Uses existing generate_v2.nr.
"""
from __future__ import annotations

import argparse
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(cmd: list[str], env: dict[str, str]) -> str:
    p = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
    out = (p.stdout or "") + (("\n" + p.stderr) if p.stderr else "")
    if p.returncode != 0:
        raise RuntimeError(out.strip()[-800:])
    return out.strip()


def get_context(memory: str, query: str, topk: int) -> str:
    p = subprocess.run(["python3", "tools/memory_layer_a.py", "--memory", memory, "context", "--query", query, "--topk", str(topk)],
                       cwd=ROOT, capture_output=True, text=True)
    return (p.stdout or "").strip()


def get_rows(memory: str, query: str, topk: int) -> list[dict[str, str]]:
    p = subprocess.run(["python3", "tools/memory_layer_a.py", "--memory", memory, "query", "--query", query, "--topk", str(topk)],
                       cwd=ROOT, capture_output=True, text=True)
    rows = []
    for line in (p.stdout or "").splitlines():
        if line.startswith("MEMORY_HITS ") or not line.strip():
            continue
        parts = line.split("|", 3)
        if len(parts) == 4:
            rows.append({"key": parts[0], "age": parts[1], "score": parts[2], "text": parts[3]})
    return rows


def extract_value(text: str) -> str:
    t = text.strip()
    low = t.lower()
    markers = [" равен ", " равна ", " равно ", " это ", " = "]
    for m in markers:
        if m in low:
            idx = low.rfind(m)
            return t[idx + len(m):].strip().rstrip(".! ")
    parts = [p for p in t.replace("=", " ").split() if p.strip()]
    return parts[-1].rstrip(".! ") if parts else t


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", required=True)
    ap.add_argument("--prompt", required=True)
    ap.add_argument("--query", required=True)
    ap.add_argument("--memory", default="kokan/memory.tsv")
    ap.add_argument("--topk", type=int, default=3)
    ap.add_argument("--steps", type=int, default=16)
    ap.add_argument("--temp", type=float, default=0.0)
    ap.add_argument("--top-k", type=int, default=0)
    ap.add_argument("--top-p", type=float, default=0.0)
    ap.add_argument("--seed", type=int, default=-1)
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--no-memory", action="store_true")
    ap.add_argument("--mode", choices=["model", "exact", "auto"], default="model",
                    help="model: inject context and generate; exact: deterministic value from memory; auto: exact when strong hit else model")
    ap.add_argument("--inject", choices=["memory_block", "qa", "fact"], default="qa",
                    help="How to inject memory into model prompt")
    args = ap.parse_args()

    rows = [] if args.no_memory else get_rows(args.memory, args.query, args.topk)
    ctx = "" if args.no_memory else get_context(args.memory, args.query, args.topk)
    hit = rows[0] if rows else None
    hit_text = hit["text"] if hit else ""
    hit_value = extract_value(hit_text) if hit_text else ""

    def should_auto_exact() -> bool:
        if not hit:
            return False
        q = args.query.lower()
        hay = (hit.get("key", "") + " " + hit.get("text", "")).lower()
        q_toks = [t for t in q.replace("?", " ").replace(",", " ").split() if len(t) > 2]
        overlap = sum(1 for t in q_toks if t in hay)
        # strong enough when we have a key/text match and extractable value
        return bool(hit_value) and (overlap >= 1 or q in hay)

    use_exact = args.mode == "exact" or (args.mode == "auto" and should_auto_exact())

    if use_exact:
        ans = hit_value if hit_value else hit_text
        print(f"MEMORY_CONTEXT_USED={'no' if not hit else 'yes'}")
        if ctx:
            print(ctx)
        print("PROMPT>>>")
        print(args.prompt)
        print("ANSWER>>>")
        print(ans)
        print(f"MODE_USED=exact")
        return 0

    # model mode
    prompt = args.prompt
    if hit_text:
        if args.inject == "memory_block":
            prompt = ctx + "\n" + args.prompt
        elif args.inject == "fact":
            prompt = f"Факт: {hit_text}\n{args.prompt}"
        else:  # qa (closest to dialog training)
            # represent memory as a completed QA pair before the real question
            prompt = f"Вопрос: {args.query}\nОтвет: {hit_value or hit_text}.\n{args.prompt}"

    env = os.environ.copy()
    env.setdefault("NEIRO_NCPU", "1")
    env["NEIROMANTIK_BPE_MERGES"] = args.merges
    cmd = [str(ROOT / "ni"), str(ROOT / "models/neiromantik/generate_v2.nr"), args.model_dir,
           prompt, str(args.steps), str(args.temp), str(args.top_k), str(args.top_p), str(args.seed), "0", "8", "0"]
    out = run(cmd, env)
    lines = [l for l in out.splitlines() if l.strip()]
    ans = lines[-1] if lines else ""
    print(f"MEMORY_CONTEXT_USED={'no' if not hit_text else 'yes'}")
    if ctx:
        print(ctx)
    print("PROMPT>>>")
    print(prompt)
    print("ANSWER>>>")
    print(ans)
    print("MODE_USED=model")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
