#!/usr/bin/env python3
"""Проверка готовности релиза: gates + capability + версия + чистота коммита.

Ничего не промотирует и не пушит. Отвечает только на вопрос «можно ли
собрать публичный артефакт из этих весов?» и честно называет причины FAIL.

Пять базовых gates и long-context gate обязательны: 0.8 без capability
не считается выпуском, даже если dialog/math/LM/tool зелёные.

Usage:
  python3 tools/release_check.py --gates RUN/gates.txt \
      --sweep RUN/gates_sweep.tsv --longctx RUN/longctx_gate.tsv \
      --expect-version "neiro 0.7.0.5 «long-context»"
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from gate_report import (build_report, markdown, read_longctx,  # noqa: E402
                         read_sweep)

def staged_runtime_files() -> list[str]:
    res = subprocess.run(["git", "diff", "--cached", "--name-only"],
                         cwd=ROOT, capture_output=True, encoding="utf-8")
    files = [line.strip() for line in res.stdout.splitlines() if line.strip()]
    return [f for f in files
            if f.startswith("kokan/") or f in ("README.md", "ni", "asm/ni.o")
            or f.startswith("asm/ni.o")]


def check(report: dict[str, object], expect_version: str,
          staged: list[str]) -> tuple[bool, list[str]]:
    reasons: list[str] = []
    got_version = str(report.get("version")).split(" (")[0].strip()
    want_version = expect_version.split(" (")[0].strip()
    if got_version != want_version:
        reasons.append(f"version: {got_version!r} != {want_version!r}")
    for gate in report["gates"]:
        if not gate["ok"]:
            got = "/".join(map(str, gate["got"])) if gate["got"] else "нет данных"
            reasons.append(f"gate {gate['name']}={got}, нужно "
                           f"{gate['expected']}/{gate['expected']}")
    if not report["core_ok"]:
        reasons.append("eval не завершён или в логе ошибка")
    for c in report["longctx"]:
        if not c["ok"]:
            reasons.append(f"longctx distance={c['distance']} exact={c['exact']}, нужно 1")
    if staged:
        reasons.append("в индексе рантайм-файлы: " + ", ".join(staged))
    return not reasons, reasons


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gates", required=True)
    ap.add_argument("--sweep")
    ap.add_argument("--longctx")
    ap.add_argument("--expect-version", required=True)
    ap.add_argument("--out-md", default="/tmp/opencode/release_check.md")
    args = ap.parse_args()
    gates = Path(args.gates)
    sweep = Path(args.sweep) if args.sweep else None
    longctx = Path(args.longctx) if args.longctx else None
    if not gates.is_absolute():
        gates = ROOT / gates
    if sweep and not sweep.is_absolute():
        sweep = ROOT / sweep
    if longctx and not longctx.is_absolute():
        longctx = ROOT / longctx
    if not gates.is_file():
        print(f"RELEASE CHECK FAIL: нет {gates}", file=sys.stderr)
        return 2
    version = subprocess.run([str(ROOT / "ni"), "version"], cwd=ROOT,
                             capture_output=True, encoding="utf-8")
    got_version = (version.stdout or version.stderr).strip().splitlines()[0]
    report = build_report(gates.read_text(encoding="utf-8", errors="replace"),
                          read_sweep(sweep), read_longctx(longctx), got_version)
    ok, reasons = check(report, args.expect_version, staged_runtime_files())
    out = Path(args.out_md)
    if not out.is_absolute():
        out = ROOT / out
    out.parent.mkdir(parents=True, exist_ok=True)
    text = markdown(report) + "\n## Release check\n\n"
    text += "RELEASE CHECK PASS\n" if ok else (
        "RELEASE CHECK FAIL\n" + "\n".join(f"- {r}" for r in reasons) + "\n")
    out.write_text(text, encoding="utf-8")
    if ok:
        print(f"RELEASE CHECK PASS report={out}")
        return 0
    print(f"RELEASE CHECK FAIL n={len(reasons)} report={out}", file=sys.stderr)
    for r in reasons:
        print("  - " + r, file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
