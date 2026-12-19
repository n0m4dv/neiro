#!/usr/bin/env python3
"""Layer A: exact external memory buffer for neiromantik (no weight updates).

Storage: kokan/memory.tsv, format key|age|score|text (pipe-separated).
- key may contain aliases separated by ';;' (exact-key match checks each alias)
- age: float-ish counter incremented on each successful write
- score: surprise/importance score
- text: stored fact (newlines/pipes sanitized)

No model weights changed. Surprise can be passed directly (--surprise) or
computed via tools/memory_nll.py (BPE eval_v3 NLL hook).
"""
from __future__ import annotations

import argparse
import math
import os
import subprocess
from pathlib import Path

SEP = "|"
HEADER = "key|age|score|text"
ROOT = Path(__file__).resolve().parent.parent


def tok_count(s: str) -> int:
    return len([t for t in s.replace("\n", " ").replace("\t", " ").split(" ") if t != ""])


def _sanitize(s: str) -> str:
    return s.replace("\n", " ").replace("\r", " ").replace("|", "/").replace("\t", " ").strip()


def load_rows(path: Path) -> list[dict[str, str]]:
    if not path.exists() or path.stat().st_size == 0:
        return []
    rows = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        if line.strip() == HEADER or (line.startswith("key\t") and "text" in line):
            continue
        # support both pipe (spec) and legacy tab
        if "|" in line:
            parts = line.split("|", 3)
        else:
            parts = line.split("\t", 3)
        if len(parts) != 4:
            continue
        key, age, score, text = parts
        rows.append({"key": key, "age": age, "score": score, "text": text})
    return rows


def save_rows(path: Path, rows: list[dict[str, str]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        f.write(HEADER + "\n")
        for r in rows:
            f.write(SEP.join([
                _sanitize(r["key"]),
                str(r.get("age", "0")),
                str(r.get("score", "0")),
                _sanitize(r.get("text", "")),
            ]) + "\n")
    tmp.replace(path)


def total_tokens(rows: list[dict[str, str]]) -> int:
    return sum(tok_count(r.get("key", "")) + tok_count(r.get("text", "")) for r in rows)


def evict(rows: list[dict[str, str]], max_tokens: int, decay: float) -> list[dict[str, str]]:
    out = list(rows)
    while out and total_tokens(out) > max_tokens:
        worst_i = 0
        worst_v = None
        for i, r in enumerate(out):
            age = float(r.get("age", "0") or 0)
            score = float(r.get("score", "0") or 0)
            v = (score * math.exp(-decay * age), -age)  # lower = evict first
            if worst_v is None or v < worst_v:
                worst_v = v
                worst_i = i
        out.pop(worst_i)
    return out


def should_write(surprise: float, threshold: float, reliable: bool, repeats: int, min_repeats: int) -> bool:
    if not reliable and repeats < min_repeats:
        return False
    return surprise > threshold


def add_record(rows: list[dict[str, str]], *, key: str, text: str, surprise: float,
               reliable: bool, threshold: float, max_tokens: int, decay: float,
               repeats: int = 0, min_repeats: int = 2) -> tuple[list[dict[str, str]], bool, str]:
    if not should_write(surprise, threshold, reliable, repeats, min_repeats):
        why = "not_reliable" if (not reliable and repeats < min_repeats) else "below_threshold"
        return rows, False, why
    # dedupe by normalized key
    norm_key = _sanitize(key).lower()
    new_rows = []
    replaced = False
    for r in rows:
        nr = dict(r)
        nr["age"] = str(float(r.get("age", "0") or 0) + 1)
        if _sanitize(r.get("key", "")).lower() == norm_key:
            # update existing record if new surprise/importance is higher or refresh
            old_score = float(r.get("score", "0") or 0)
            nr["score"] = f"{max(old_score, surprise):.6f}"
            nr["age"] = "0"
            nr["text"] = _sanitize(text)
            replaced = True
        new_rows.append(nr)
    if not replaced:
        new_rows.append({"key": _sanitize(key), "age": "0", "score": f"{surprise:.6f}", "text": _sanitize(text)})
    new_rows = evict(new_rows, max_tokens=max_tokens, decay=decay)
    return new_rows, True, "updated" if replaced else "added"


def _key_aliases(key: str) -> list[str]:
    # aliases separated by ;;
    return [a.strip().lower() for a in key.replace(";;", ";").split(";") if a.strip()]


def extract_value(text: str) -> str:
    """Best-effort value extraction for executable memory."""
    t = text.strip()
    low = t.lower()
    markers = [" равен ", " равна ", " равно ", " это ", " = "]
    for m in markers:
        if m in low:
            idx = low.rfind(m)
            return t[idx + len(m):].strip().rstrip(".! ")
    # fallback: last number/token-ish chunk
    parts = [p for p in t.replace("=", " ").split() if p.strip()]
    return parts[-1].rstrip(".! ") if parts else t


def query_rows(rows: list[dict[str, str]], query: str, topk: int) -> list[dict[str, str]]:
    q = query.lower().strip()
    scored = []
    for r in rows:
        aliases = _key_aliases(r.get("key", ""))
        hay = (r.get("key", "") + " " + r.get("text", "")).lower()
        exact = any(q == a or a in q or q in a for a in aliases)
        substr = q in hay
        if exact or substr:
            score = float(r.get("score", "0") or 0)
            age = float(r.get("age", "0") or 0)
            # small boost when query tokens overlap
            q_toks = [t for t in q.replace("?", " ").replace(",", " ").split() if t]
            overlap = sum(1 for t in q_toks if t and t in hay)
            rank = (2 if exact else 1, overlap, score, -age)
            scored.append((rank, r))
    scored.sort(reverse=True)
    return [r for _, r in scored[:topk]]


def compute_surprise(model_dir: str, text: str, merges: str, W: int, max_wins: int) -> float | None:
    cmd = ["python3", "tools/memory_nll.py", model_dir, text, "--merges", merges, "--W", str(W), "--max-wins", str(max_wins)]
    env = os.environ.copy()
    env.setdefault("NEIRO_NCPU", "1")
    res = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
    out = (res.stdout + "\n" + res.stderr)
    for part in out.replace("\n", " ").split():
        if part.startswith("nll="):
            v = part.split("=", 1)[1]
            if v and v != "None":
                try:
                    return float(v)
                except ValueError:
                    pass
    if "too short" in out:
        return None
    raise RuntimeError(out.strip()[-500:])


def cmd_add(args: argparse.Namespace) -> int:
    path = Path(args.memory)
    rows = load_rows(path)
    surprise = args.surprise
    surprise_note = ""
    if surprise is None:
        if not args.model_dir:
            raise SystemExit("need --surprise or --model-dir")
        surprise = compute_surprise(args.model_dir, args.text, args.merges, args.W, args.max_wins)
        if surprise is None:
            # NLL unavailable (too short etc). Fall back only for explicit reliable mark.
            if args.reliable:
                surprise = float(args.threshold) + 1.0
                surprise_note = " surprise_fallback=reliable"
            else:
                print("MEMORY_WRITE no why=nll_unavailable surprise=None")
                return 0
    rows, wrote, why = add_record(rows, key=args.key, text=args.text, surprise=surprise,
                                  reliable=args.reliable, threshold=args.threshold,
                                  max_tokens=args.max_tokens, decay=args.decay,
                                  repeats=args.repeats, min_repeats=args.min_repeats)
    if wrote:
        save_rows(path, rows)
        print(f"MEMORY_WRITE yes why={why} surprise={surprise:.6f}{surprise_note} rows={len(rows)} tokens={total_tokens(rows)}")
    else:
        print(f"MEMORY_WRITE no why={why} surprise={surprise:.6f}{surprise_note}")
    return 0


def cmd_query(args: argparse.Namespace) -> int:
    rows = load_rows(Path(args.memory))
    hits = query_rows(rows, args.query, args.topk)
    for r in hits:
        print(f"{r['key']}|{r['age']}|{r['score']}|{r['text']}")
    print(f"MEMORY_HITS {len(hits)}")
    return 0


def cmd_context(args: argparse.Namespace) -> int:
    rows = load_rows(Path(args.memory))
    hits = query_rows(rows, args.query, args.topk)
    if hits:
        lines = ["[MEMORY]"]
        for r in hits:
            lines.append(f"- {r['text']}")
        lines.append("[/MEMORY]")
        print("\n".join(lines))
    return 0


def cmd_stats(args: argparse.Namespace) -> int:
    rows = load_rows(Path(args.memory))
    print(f"MEMORY_ROWS {len(rows)}")
    print(f"MEMORY_TOKENS {total_tokens(rows)}")
    return 0


def cmd_compact(args: argparse.Namespace) -> int:
    path = Path(args.memory)
    rows = evict(load_rows(path), max_tokens=args.max_tokens, decay=args.decay)
    save_rows(path, rows)
    print(f"MEMORY_ROWS {len(rows)}")
    print(f"MEMORY_TOKENS {total_tokens(rows)}")
    return 0


def cmd_list(args: argparse.Namespace) -> int:
    rows = load_rows(Path(args.memory))
    # show most recent/highest score first
    rows = sorted(rows, key=lambda r: (-float(r.get("score","0") or 0), float(r.get("age","0") or 0)))
    for r in rows[: args.limit]:
        print(f"{r['key']}|{r['age']}|{r['score']}|{r['text']}")
    print(f"MEMORY_ROWS {len(rows)}")
    return 0


def cmd_delete(args: argparse.Namespace) -> int:
    path = Path(args.memory)
    rows = load_rows(path)
    q = args.query.lower().strip()
    kept = []
    removed = 0
    for r in rows:
        hay = (r.get("key","") + " " + r.get("text","")).lower()
        if q and q in hay:
            removed += 1
        else:
            kept.append(r)
    if removed:
        save_rows(path, kept)
    print(f"MEMORY_DELETED {removed}")
    print(f"MEMORY_ROWS {len(kept)}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--memory", default="kokan/memory.tsv")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add_common(p):
        p.add_argument("--max-tokens", type=int, default=16000)
        p.add_argument("--decay", type=float, default=0.001)

    a = sub.add_parser("add", help="Add/update record if surprise+reliability gate passes")
    a.add_argument("--key", required=True, help="key or aliases joined by ;;")
    a.add_argument("--text", required=True)
    a.add_argument("--surprise", type=float)
    a.add_argument("--model-dir", help="if set and no --surprise, compute NLL via eval_v3")
    a.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    a.add_argument("--W", type=int, default=32)
    a.add_argument("--max-wins", type=int, default=1)
    a.add_argument("--threshold", type=float, default=2.0)
    a.add_argument("--reliable", action="store_true", help="explicit reliability mark")
    a.add_argument("--repeats", type=int, default=0)
    a.add_argument("--min-repeats", type=int, default=2)
    add_common(a)
    a.set_defaults(fn=cmd_add)

    q = sub.add_parser("query")
    q.add_argument("--query", required=True)
    q.add_argument("--topk", type=int, default=5)
    q.set_defaults(fn=cmd_query)

    c = sub.add_parser("context")
    c.add_argument("--query", required=True)
    c.add_argument("--topk", type=int, default=3)
    c.set_defaults(fn=cmd_context)

    s = sub.add_parser("stats")
    s.set_defaults(fn=cmd_stats)

    comp = sub.add_parser("compact")
    add_common(comp)
    comp.set_defaults(fn=cmd_compact)

    ls = sub.add_parser("list")
    ls.add_argument("--limit", type=int, default=20)
    ls.set_defaults(fn=cmd_list)

    d = sub.add_parser("delete")
    d.add_argument("--query", required=True)
    d.set_defaults(fn=cmd_delete)

    args = ap.parse_args()
    return args.fn(args)


if __name__ == "__main__":
    raise SystemExit(main())
