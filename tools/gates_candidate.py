#!/usr/bin/env python3
"""Выбор чекпоинта по фактическим gates, а не по минимуму val_loss.

`train_v4.nr` выбирает `best` по task-val, но фазы 35–36 показали, что epoch 3
с минимальным val_loss даёт dialog 0/118, а epoch 40 — 8/118. Этот инструмент:

1. читает TSV `tools/sweep_checkpoints.py` (dialog/math/enru_lm/enru_tool);
2. берёт только строки с полным совпадением по всем четырём LM/tool гейтам;
3. на --verify прогоняет полный `tools/eval_nano1.sh` (включая mathbench 300)
   и объявляет кандидата прошедшим, только если все пять гейтов зелёные;
4. ничего не промотирует: пишет путь кандидата в --out и честно говорит результат.

Опционально `--soup A B ALPHA --soup-out DIR` сначала делает взвешенную
интерполяцию двух чекпоинтов через `soup_weights.py` — тот приём, которым
каноническая линия совместила epoch 250 и 275.

Usage:
  python3 tools/gates_candidate.py --sweep RUN/gates_sweep.tsv \
      --model-root kokan/weights/neiromantik-1.5-task-replay300 \
      --out RUN/candidate.txt --verify
"""

from __future__ import annotations

import argparse
import csv
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WEIGHTS = ("We.nrw", "Wh.nrw", "Wq_1.nrw", "Wq_2.nrw", "Wq_3.nrw",
           "Wq_4.nrw", "Wk_1.nrw", "Wk_2.nrw", "Wk_3.nrw", "Wk_4.nrw",
           "Wv_1.nrw", "Wv_2.nrw", "Wv_3.nrw", "Wv_4.nrw",
           "Wo_1.nrw", "Wo_2.nrw", "Wo_3.nrw", "Wo_4.nrw",
           "Wf1a.nrw", "Wf1b.nrw", "Wf2a.nrw", "Wf2b.nrw",
           "Wf3a.nrw", "Wf3b.nrw", "Wf4a.nrw", "Wf4b.nrw",
           "Pp.nrw", "vocab.txt")
GATES = {
    "dialog.core.txt": ("dialog", 118),
    "mathanalysis.short.txt": ("math", 38),
    "enru.core.txt": ("enru_lm", 214),
}
FRACTION = re.compile(r"^(\d+)/(\d+)$")


def parse_fraction(value: str) -> tuple[int, int] | None:
    m = FRACTION.match(value.strip())
    return (int(m.group(1)), int(m.group(2))) if m else None


def model_dir(root: Path, name: str) -> Path:
    p = Path(name)
    return p if p.is_absolute() else root / p


def model_complete(path: Path) -> bool:
    return path.is_dir() and all((path / f).is_file() for f in WEIGHTS)


def read_candidates(sweep: Path, root: Path) -> list[dict[str, object]]:
    """Строки с полными LM/tool гейтами и существующими весами."""
    rows: list[dict[str, object]] = []
    with sweep.open(newline="", encoding="utf-8") as fh:
        for row in csv.DictReader(fh, delimiter="\t"):
            name = row.get("checkpoint", "").strip()
            if not name:
                continue
            got: dict[str, tuple[int, int] | None] = {}
            ok = True
            for key in ("dialog", "math", "enru_lm", "enru_tool"):
                frac = parse_fraction(row.get(key, ""))
                got[key] = frac
                # `--no-tool` в sweep даёт '-' в enru_tool: такой кандидат
                # годен для полной проверки, но не для скрининга без неё.
                if frac is None:
                    if key != "enru_tool":
                        ok = False
                    continue
                if frac[0] != frac[1] or frac[1] == 0:
                    ok = False
            if not ok:
                continue
            path = model_dir(root, name)
            screen_ok = all(got[k] is not None and got[k][0] == got[k][1]
                            for k in ("dialog", "math", "enru_lm", "enru_tool"))
            rows.append({"name": name, "path": path,
                         "complete": model_complete(path),
                         "screen_ok": screen_ok,
                         "fractions": got,
                         "lm_val": row.get("lm_val", "")})
    return rows


def parse_gate_log(text: str) -> dict[str, tuple[int, int] | None]:
    """Разбор вывода eval_nano1.sh: 4 PAIR_EVAL_BPE + MATHBENCH."""
    order = ["dialog", "math", "enru_lm", "enru_tool"]
    got: dict[str, tuple[int, int] | None] = {k: None for k in order}
    got["mathbench"] = None
    i = 0
    for line in text.splitlines():
        if line.startswith("PAIR_EVAL_BPE "):
            m = re.search(r"exact=(\d+)", line)
            p = re.search(r"pairs=(\d+)", line)
            if m and p and i < len(order):
                got[order[i]] = (int(m.group(1)), int(p.group(1)))
                i += 1
        elif line.startswith("MATHBENCH accuracy="):
            m = re.search(r"right=\s*(\d+)\s+total=\s*(\d+)", line)
            if m:
                got["mathbench"] = (int(m.group(1)), int(m.group(2)))
    return got


def all_gates(got: dict[str, tuple[int, int] | None]) -> bool:
    expect = {"dialog": 118, "math": 38, "enru_lm": 214,
              "enru_tool": 214, "mathbench": 300}
    return all(got.get(k) == (n, n) for k, n in expect.items())


def verify(path: Path) -> tuple[bool, dict[str, tuple[int, int] | None], str]:
    env = os.environ.copy()
    env["NEIRO_NCPU"] = "1"
    env["NANO1_DIAG"] = "0"
    env["NANO1_MATH_COUNT"] = "300"
    res = subprocess.run(
        [str(ROOT / "tools/eval_nano1.sh"), str(path)],
        cwd=ROOT, env=env, capture_output=True, encoding="utf-8",
        errors="replace")
    text = res.stdout + "\n" + res.stderr
    got = parse_gate_log(text)
    return res.returncode == 0 and all_gates(got), got, text


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--sweep", required=True)
    ap.add_argument("--model-root",
                    default="kokan/weights/neiromantik-1.5-task-replay300")
    ap.add_argument("--out", required=True)
    ap.add_argument("--verify", action="store_true",
                    help="прогнать полные gates (включая mathbench 300)")
    ap.add_argument("--soup", nargs=3, metavar=("A", "B", "ALPHA"),
                    help="сначала сделать интерполяцию A*ALPHA + B*(1-ALPHA)")
    ap.add_argument("--soup-out", default="/tmp/opencode/gates_candidate_soup")
    args = ap.parse_args()

    root = Path(args.model_root)
    if not root.is_absolute():
        root = ROOT / root
    sweep = Path(args.sweep)
    if not sweep.is_absolute():
        sweep = ROOT / sweep
    candidates = read_candidates(sweep, root)

    if args.soup:
        a, b, alpha = args.soup
        out = Path(args.soup_out)
        if not out.is_absolute():
            out = ROOT / out
        res = subprocess.run(
            [sys.executable, str(ROOT / "tools/soup_weights.py"),
             "--alpha", alpha, str(out), str(model_dir(root, a)),
             str(model_dir(root, b))],
            cwd=ROOT, capture_output=True, encoding="utf-8")
        if res.returncode != 0:
            print(res.stdout + res.stderr, file=sys.stderr)
            return 2
        candidates.append({"name": f"soup({a},{b},{alpha})", "path": out,
                           "complete": model_complete(out),
                           "fractions": {}, "lm_val": ""})

    passed: list[str] = []
    for c in candidates:
        name = str(c["name"])
        if not c["complete"]:
            print(f"GATES_CANDIDATE SKIP {name}: нет полного набора весов")
            continue
        if not args.verify:
            if c.get("screen_ok"):
                passed.append(str(c["path"]))
                print(f"GATES_CANDIDATE SCREEN {name} path={c['path']}")
            else:
                print(f"GATES_CANDIDATE INCOMPLETE_SCREEN {name}: "
                      "нужна полная проверка (--verify)")
            continue
        ok, got, _ = verify(Path(c["path"]))
        print("GATES_CANDIDATE VERIFY " + name + " " + " ".join(
            f"{k}={got[k][0]}/{got[k][1]}" if got[k] else f"{k}=none"
            for k in ("dialog", "math", "enru_lm", "enru_tool", "mathbench")))
        if ok:
            passed.append(str(c["path"]))

    out_path = Path(args.out)
    if not out_path.is_absolute():
        out_path = ROOT / out_path
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(passed) + ("\n" if passed else ""),
                        encoding="utf-8")
    if passed:
        print(f"GATES_CANDIDATE PASS n={len(passed)} out={out_path}")
    else:
        print("GATES_CANDIDATE NONE (промоушена нет)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
