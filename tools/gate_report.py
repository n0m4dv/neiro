#!/usr/bin/env python3
"""Один честный отчёт по gates: LM/tool, capability и доказательства.

Раньше результат прогона был размазан по `gates.txt`, `gates_sweep.tsv`,
`lm_val.txt` и `longctx_gate.tsv`; из-за этого `W=4096` в lm_val сравнивали с
`W=128` в sweep, а `best` по val_loss принимали за best по exact-match.
Этот инструмент собирает факты в одну таблицу и ничего не меняет.

Usage:
  python3 tools/gate_report.py \
      --gates kokan/autonomous.replay300/gates.txt \
      --sweep kokan/autonomous.replay300/gates_sweep.tsv \
      --longctx kokan/autonomous.replay300/longctx_gate.tsv \
      --version "neiro 0.7.0.5 «long-context»" \
      --out-json /tmp/opencode/gate_report.json \
      --out-md /tmp/opencode/gate_report.md
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GATE_SPECS = (
    ("dialog", 118, "generate_v2.nr"),
    ("math", 38, "generate_v2.nr"),
    ("enru_lm", 214, "generate_v2.nr"),
    ("enru_tool", 214, "generate_v3.nr (детерминированная ветка)"),
    ("mathbench", 300, "mathbench.nr (не зависит от весов)"),
)
LONGCTX_DISTANCES = (512, 2048, 8192)
FRACTION = re.compile(r"^(\d+)/(\d+)$")


def parse_eval_log(text: str) -> dict[str, object]:
    """Разбор вывода tools/eval_nano1.sh (без тихого «0/N» при ошибке)."""
    got: dict[str, tuple[int, int] | None] = {k: None for k, _, _ in GATE_SPECS}
    model = ""
    i = 0
    names = [k for k, _, _ in GATE_SPECS if k != "mathbench"]
    for line in text.splitlines():
        if line.startswith("NANO1_EVAL model="):
            model = line.split("model=", 1)[1].split()[0]
        elif line.startswith("PAIR_EVAL_BPE "):
            exact = re.search(r"exact=(\d+)", line)
            pairs = re.search(r"pairs=(\d+)", line)
            if exact and pairs and i < len(names):
                got[names[i]] = (int(exact.group(1)), int(pairs.group(1)))
                i += 1
        elif line.startswith("MATHBENCH accuracy="):
            right = re.search(r"right=\s*(\d+)", line)
            total = re.search(r"total=\s*(\d+)", line)
            if right and total:
                got["mathbench"] = (int(right.group(1)), int(total.group(1)))
    err = "NANO1_EVAL ERROR" in text or "Traceback" in text
    return {"model": model, "gates": got, "error": err, "done": "NANO1_EVAL DONE" in text}


def read_sweep(path: Path | None) -> list[dict[str, object]]:
    if not path or not path.is_file():
        return []
    with path.open(newline="", encoding="utf-8") as fh:
        return [dict(row) for row in csv.DictReader(fh, delimiter="\t")]


def read_longctx(path: Path | None) -> dict[int, int]:
    if not path or not path.is_file():
        return {}
    out: dict[int, int] = {}
    with path.open(newline="", encoding="utf-8") as fh:
        for row in csv.DictReader(fh, delimiter="\t"):
            if row.get("gen") == "kv":
                out[int(row["distance"])] = int(row["exact"])
    return out


def read_profile() -> dict[str, str]:
    """Профиль HomeLab из make profile: P-пул и наличие GPU."""
    res = subprocess.run(["sh", "tools/profile.sh"], cwd=ROOT,
                         capture_output=True, encoding="utf-8")
    out: dict[str, str] = {}
    for line in (res.stdout or "").splitlines():
        if line.startswith("profile_p:"):
            m = re.search(r"cpus=([^ ]*) n=([0-9]+)", line)
            if m:
                out["profile_p"] = m.group(1)
                out["p_n"] = m.group(2)
        elif line.startswith("gpu_path:"):
            out["gpu_path"] = line.split(":", 1)[1].strip()
    return out


def build_report(eval_text: str, sweep: list[dict[str, object]],
                 longctx: dict[int, int], version: str,
                 profile: dict[str, str] | None = None) -> dict[str, object]:
    parsed = parse_eval_log(eval_text)
    gates = []
    for name, expected, evidence in GATE_SPECS:
        got = parsed["gates"][name]
        gates.append({"name": name, "expected": expected,
                      "got": list(got) if got else None,
                      "ok": got == (expected, expected),
                      "evidence": evidence})
    cap = [{"distance": d, "exact": longctx.get(d, 0),
            "ok": longctx.get(d, 0) == 1} for d in LONGCTX_DISTANCES]
    screens = []
    for row in sweep:
        vals = {}
        for key in ("dialog", "math", "enru_lm", "enru_tool"):
            m = FRACTION.match(str(row.get(key, "")).strip())
            vals[key] = (int(m.group(1)), int(m.group(2))) if m else None
        screens.append({"checkpoint": row.get("checkpoint", ""),
                        "gates": vals,
                        "lm_val": row.get("lm_val", "")})
    core_ok = all(g["ok"] for g in gates) and not parsed["error"] and parsed["done"]
    cap_ok = all(c["ok"] for c in cap)
    return {"version": version, "model": parsed["model"],
            "profile": profile or read_profile(),
            "gates": gates, "core_ok": core_ok,
            "longctx": cap, "longctx_ok": cap_ok,
            "sweep": screens,
            "ready": core_ok and cap_ok}


def markdown(report: dict[str, object]) -> str:
    prof = report.get("profile") or {}
    lines = ["# Gate report", "", f"- version: `{report['version']}`",
             f"- model: `{report['model']}`",
             f"- profile: P={prof.get('profile_p', '?')} "
             f"n={prof.get('p_n', '?')} gpu={prof.get('gpu_path', '?')}",
             f"- core gates: {'PASS' if report['core_ok'] else 'FAIL'}",
             f"- long-context gate (512/2048/8192): "
             f"{'PASS' if report['longctx_ok'] else 'FAIL'}",
             f"- ready: {'YES' if report['ready'] else 'NO'}", "",
             "| gate | got | need | status | evidence |",
             "|---|---|---|---|---|"]
    for g in report["gates"]:
        got = "/".join(map(str, g["got"])) if g["got"] else "нет данных"
        lines.append(f"| {g['name']} | {got} | {g['expected']}/{g['expected']} "
                     f"| {'OK' if g['ok'] else 'FAIL'} | {g['evidence']} |")
    lines += ["", "| distance | exact | status |", "|---|---|---|"]
    for c in report["longctx"]:
        lines.append(f"| {c['distance']} | {c['exact']} "
                     f"| {'OK' if c['ok'] else 'FAIL'} |")
    if report["sweep"]:
        lines += ["", "## Screener (не заменяет полные gates)", "",
                  "| checkpoint | dialog | math | lm | tool | lm_val |",
                  "|---|---|---|---|---|---|"]
        for s in report["sweep"]:
            cells = []
            for k in ("dialog", "math", "enru_lm", "enru_tool"):
                v = s["gates"][k]
                cells.append("/".join(map(str, v)) if v else "-")
            lines.append("| " + " | ".join([str(s["checkpoint"]), *cells,
                                            str(s["lm_val"])]) + " |")
    return "\n".join(lines) + "\n"


def current_version() -> str:
    res = subprocess.run([str(ROOT / "ni"), "version"], cwd=ROOT,
                         capture_output=True, encoding="utf-8")
    return (res.stdout or res.stderr).strip().splitlines()[0] if res.returncode == 0 else "unknown"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gates", required=True)
    ap.add_argument("--sweep")
    ap.add_argument("--longctx")
    ap.add_argument("--version", default=current_version())
    ap.add_argument("--out-json", default="/tmp/opencode/gate_report.json")
    ap.add_argument("--out-md", default="/tmp/opencode/gate_report.md")
    args = ap.parse_args()
    gates = Path(args.gates)
    if not gates.is_absolute():
        gates = ROOT / gates
    if not gates.is_file():
        print(f"GATE REPORT FAIL: нет {gates}", file=sys.stderr)
        return 2
    sweep = Path(args.sweep) if args.sweep else None
    longctx = Path(args.longctx) if args.longctx else None
    if sweep and not sweep.is_absolute():
        sweep = ROOT / sweep
    if longctx and not longctx.is_absolute():
        longctx = ROOT / longctx
    report = build_report(gates.read_text(encoding="utf-8", errors="replace"),
                          read_sweep(sweep), read_longctx(longctx), args.version)
    for name, flag in (("--out-json", args.out_json), ("--out-md", args.out_md)):
        p = Path(flag)
        if not p.is_absolute():
            p = ROOT / p
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n"
                     if name == "--out-json" else markdown(report), encoding="utf-8")
        print(f"GATE REPORT {name} {p}")
    print("GATE REPORT " + ("READY" if report["ready"] else
          f"NOT READY core={'PASS' if report['core_ok'] else 'FAIL'} "
          f"longctx={'PASS' if report['longctx_ok'] else 'FAIL'}"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
