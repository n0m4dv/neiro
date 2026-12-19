#!/usr/bin/env python3
"""Честная диагностика BPE-модели на парах «реплика/ответ».

pair_eval_bpe.py даёт только число точных совпадений. Когда gates равны 0/N,
по этому числу нельзя понять, что именно ломается: модель повторяет токен,
уходит в другой язык, теряет конец ответа или почти попадает. Инструмент
печатает по каждой паре извлечённый ответ и простые, воспроизводимые метрики:

  exact      — точное совпадение после той же нормализации, что и в gates;
  sim        — SequenceMatcher ratio (0..1), насколько ответ близок к эталону;
  len        — отношение длин ответа и эталона;
  run        — самая длинная серия одинаковых символов;
  rep        — длина наибольшего немедленного повтора (омомом → 6);
  div3       — доля уникальных триграмм (1.0 — нет повторов).

Генерация идёт тем же вызовом generate_v2.nr и теми же аргументами, что
и в pair_eval_bpe.py: никаких «своих» gate-правил. Python только запускает
neiro и считает метрики; обучение/генерация остаются 100% на neiro.

Usage:
  python3 tools/diagnose_pairs_bpe.py MODEL CORPUS MERGES [STEPS] \
      [--limit 20] [--offset 0] [--json out.json] [--gen models/neiromantik/generate_v2.nr]
"""

from __future__ import annotations

import argparse
import difflib
import json
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from pair_eval_bpe import ROOT, NI, load_pairs, norm  # noqa: E402


def extract_answer(output: str, prompt: str) -> str:
    """Убрать эхо-промпт, пустые строки и всё после первой строки ответа."""
    if output.startswith(prompt):
        output = output[len(prompt):]
    return output.lstrip("\n ").split("\n", 1)[0].rstrip()


def answer_stats(answer: str, want: str) -> dict[str, float | int | bool]:
    a, w = norm(answer), norm(want)
    pref = 0
    for x, y in zip(a, w):
        if x != y:
            break
        pref += 1
    best_run = run = 0
    prev = ""
    for ch in a:
        run = run + 1 if ch == prev else 1
        best_run = max(best_run, run)
        prev = ch
    tri = [a[i:i + 3] for i in range(max(0, len(a) - 2))]
    div3 = len(set(tri)) / len(tri) if tri else 1.0
    rep = 0
    for size in range(1, len(a) // 2 + 1):
        for i in range(len(a) - 2 * size + 1):
            if a[i:i + size] == a[i + size:i + 2 * size]:
                rep = max(rep, 2 * size)
    return {
        "exact": a == w,
        "sim": round(difflib.SequenceMatcher(None, a, w).ratio(), 4),
        "len": round(len(a) / len(w), 4) if w else 0.0,
        "prefix": pref,
        "run": best_run,
        "rep": rep,
        "div3": round(div3, 4),
    }


def generate(model: Path, prompt: str, steps: str, gen: str,
             merges: Path) -> str:
    env = os.environ.copy()
    env["NEIROMANTIK_BPE_MERGES"] = str(merges)
    env.setdefault("NEIRO_NCPU", "1")
    out = subprocess.run(
        [str(NI), gen, str(model), prompt, steps, "0", "0", "0", "-1", "0",
         "8", "1"],
        cwd=ROOT, env=env, capture_output=True,
        encoding="utf-8", errors="replace",
    )
    if out.returncode != 0:
        raise SystemExit(f"pair_diag: генерация вернула {out.returncode}: "
                         f"{out.stderr.strip()[:200]}")
    return out.stdout


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("model")
    ap.add_argument("corpus")
    ap.add_argument("merges")
    ap.add_argument("steps", nargs="?", default="128")
    ap.add_argument("--limit", type=int, default=20)
    ap.add_argument("--offset", type=int, default=0)
    ap.add_argument("--json", dest="json_path")
    ap.add_argument("--gen", default=os.environ.get(
        "NEIROMANTIK_GEN", "models/neiromantik/generate_v2.nr"))
    args = ap.parse_args()

    model = Path(args.model)
    if not model.is_absolute():
        model = ROOT / model
    corpus = Path(args.corpus)
    if not corpus.is_absolute():
        corpus = ROOT / corpus
    merges = Path(args.merges)
    if not merges.is_absolute():
        merges = ROOT / merges
    pairs = load_pairs(corpus)
    selected = pairs[args.offset:args.offset + args.limit]

    records = []
    exact = sim_sum = rep_sum = 0
    for q, want in selected:
        ans = extract_answer(generate(model, q, args.steps, args.gen, merges), q)
        st = answer_stats(ans, want)
        exact += int(bool(st["exact"]))
        sim_sum += float(st["sim"])
        rep_sum += int(st["rep"])
        records.append({"q": q, "want": want, "got": ans, **st})

    n = len(selected)
    if n == 0:
        print("PAIR_DIAG pairs=0")
        return 0
    print(f"PAIR_DIAG model={args.model} corpus={corpus.name} pairs={n} "
          f"exact={exact} sim={sim_sum / n:.4f} rep={rep_sum / n:.2f}")
    for r in records:
        if r["exact"]:
            continue
        got = r["got"].replace("\n", "\\n")
        print(f"  Q: {r['q']}\n    W: {r['want']}\n    G: {got[:160]} "
              f"[sim={r['sim']} len={r['len']} rep={r['rep']} div3={r['div3']}]")
    if args.json_path:
        Path(args.json_path).write_text(
            json.dumps({"model": args.model, "corpus": str(corpus),
                        "pairs": n, "exact": exact,
                        "records": records}, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
