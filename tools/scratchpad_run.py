#!/usr/bin/env python3
"""M1: external "fantasy/scratchpad" controller (no weight updates).

Flow: question -> draft -> checks (memory/math) -> final answer.
This is a controller prototype, not model-side reasoning.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(cmd: list[str], timeout: int = 300) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout)


def memory_query(memory: Path, query: str, topk: int = 1) -> list[dict[str, str]]:
    if not memory.exists():
        return []
    p = run(["python3", "tools/memory_layer_a.py", "--memory", str(memory), "query", "--query", query, "--topk", str(topk)], timeout=60)
    out = (p.stdout or "") + "\n" + (p.stderr or "")
    hits = []
    for line in out.splitlines():
        line = line.strip()
        if not line or line.startswith("MEMORY_HITS") or line.startswith("key|age|score|text"):
            continue
        # memory_layer_a.py query prints: key|age|score|text
        parts = line.split("|", 3)
        if len(parts) == 4:
            hits.append({"rank": str(len(hits)+1), "key": parts[0], "age": parts[1], "score": parts[2], "text": parts[3]})
            continue
        # fallback tab format
        parts = line.split("\t", 4)
        if len(parts) == 5:
            hits.append({"rank": parts[0], "score": parts[1], "key": parts[2], "age": parts[3], "text": parts[4]})
    return hits


def extract_value(text: str) -> str:
    m = re.search(r"(?:равен|равна|это)\s+([A-Za-zА-Яа-я0-9ёЁ._:/+\-]+)", text)
    if m:
        return m.group(1).strip().rstrip(".")
    m = re.search(r"([A-Za-zА-Яа-я0-9ёЁ._:/+\-]+)\s*$", text.strip())
    return m.group(1).rstrip(".") if m else text.strip()


def try_math(question: str) -> str | None:
    q = question.lower().replace("х", "x").replace("×", "*").replace("÷", "/")
    q = q.replace("сколько будет", "").replace("посчитай", "").replace("вычисли", "")
    q = q.replace("чему равно", "").replace("равно", "").replace("?", " ").strip()
    # allow only simple arithmetic chars
    m = re.fullmatch(r"([0-9\s\+\-\*/\.\(\)]+)", q)
    if not m:
        # also handle "2 плюс 2" simple Russian
        words = q
        repl = [
            ("плюс", "+"), ("минус", "-"), ("умножить на", "*"), ("умножить", "*"),
            ("разделить на", "/"), ("делить на", "/"), ("на", " ")
        ]
        for a,b in repl:
            words = words.replace(a,b)
        m = re.fullmatch(r"([0-9\s\+\-\*/\.\(\)]+)", words.strip())
    if not m:
        return None
    expr = m.group(1).strip()
    if not re.search(r"[0-9]", expr) or not re.search(r"[\+\-\*/]", expr):
        return None
    try:
        val = eval(expr, {"__builtins__": {}}, {})  # noqa: S307 - restricted
    except Exception:
        return None
    if isinstance(val, float):
        if val.is_integer():
            val = int(val)
        else:
            val = round(val, 6)
    return str(val)


def model_draft(model_dir: str, merges: str, prompt: str, steps: int = 16) -> str:
    p = run(["python3", "tools/memory_run.py", "--model-dir", model_dir, "--merges", merges,
             "--prompt", prompt, "--query", "", "--memory", "/tmp/opencode/no_memory.tsv",
             "--no-memory", "--mode", "model", "--steps", str(steps)], timeout=300)
    out = (p.stdout or "").strip()
    if "ANSWER>>>" in out:
        return out.split("ANSWER>>>", 1)[1].strip()
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--question", required=True)
    ap.add_argument("--model-dir", default="kokan/weights/neiromantik-1.5-lm-pass/best")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--memory", default="kokan/memory.tsv")
    ap.add_argument("--steps", type=int, default=12)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    question = args.question.strip()
    trace = {"question": question, "draft": None, "checks": [], "final": None, "source": None}

    # Draft 1: try memory (exact query, then keyword/stem fallback)
    queries = [question]
    stop = {"какой","какая","какое","какие","каков","кто","что","где","когда","как","сколько",
            "чему","чем","назови","вопрос","ответ","это","про","для","при","под","над","или",
            "если","будет","равно","посчитай","вычисли","каком","какую","какого"}
    words = re.findall(r"[0-9A-Za-zА-Яа-яЁё]+(?:-[0-9A-Za-zА-Яа-яЁё]+)?", question.lower())
    kw = [w for w in words if len(w) > 3 and w not in stop]
    if kw:
        queries.append(" ".join(kw[:4]))
        for w in kw[:4]:
            queries.append(w)
            # morphology-lite fallback: try shortened stem for Cyrillic words
            if re.search(r"[А-Яа-яЁё]", w) and len(w) > 5:
                queries.append(w[:5])
                queries.append(w[:4])
    hits = []
    used_q = question
    seen = set()
    for q in queries:
        q = q.strip()
        if not q or q in seen:
            continue
        seen.add(q)
        hits = memory_query(Path(args.memory), q, topk=1)
        if hits:
            used_q = q
            break
    if hits:
        val = extract_value(hits[0]["text"])
        trace["draft"] = f"memory:{hits[0]['text']}"
        trace["checks"].append({"type": "memory_lookup", "ok": True, "query": used_q, "hit": hits[0], "extracted": val})
        trace["final"] = val
        trace["source"] = "memory_controller"
    else:
        trace["checks"].append({"type": "memory_lookup", "ok": False, "query": question, "hit": None})

    # Draft 2: try math
    if trace["final"] is None:
        m = try_math(question)
        if m is not None:
            trace["draft"] = f"math:{question}"
            trace["checks"].append({"type": "math_eval", "ok": True, "value": m})
            trace["final"] = m
            trace["source"] = "math_controller"
        else:
            trace["checks"].append({"type": "math_eval", "ok": False})

    # Draft 3: model fallback
    if trace["final"] is None:
        prompt = question if "\nОтвет:" in question else f"Вопрос: {question}\nОтвет:"
        draft = model_draft(args.model_dir, args.merges, prompt, steps=args.steps)
        trace["draft"] = draft
        trace["checks"].append({"type": "model_fallback", "ok": True})
        trace["final"] = draft
        trace["source"] = "model"

    if args.json:
        print(json.dumps(trace, ensure_ascii=False, indent=2))
    else:
        print("QUESTION:", question)
        print("DRAFT:", trace["draft"])
        for c in trace["checks"]:
            print("CHECK:", json.dumps(c, ensure_ascii=False))
        print("FINAL:", trace["final"])
        print("SOURCE:", trace["source"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
