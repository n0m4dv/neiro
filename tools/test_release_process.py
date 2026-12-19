#!/usr/bin/env python3
"""Регрессия единого gate-отчёта и проверки готовности релиза."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from gate_report import build_report, parse_eval_log  # noqa: E402
from release_check import check  # noqa: E402

LOG = """NANO1_EVAL model=kokan/weights/candidate/best merges=kokan/ru_v02/ids/merges.txt
PAIR_EVAL_BPE corpus=dialog.core.txt pairs=118 total=118 offset=0 exact=118
PAIR_EVAL_BPE corpus=mathanalysis.short.txt pairs=38 total=38 offset=0 exact=38
PAIR_EVAL_BPE corpus=enru.core.txt pairs=214 total=214 offset=0 exact=214
PAIR_EVAL_BPE corpus=enru.core.txt pairs=214 total=214 offset=0 exact=214
NANO1_DIAG start limit=8
NANO1_DIAG done
MATHBENCH accuracy= 1  right= 300  total= 300  seed= 777013  count= 300
NANO1_EVAL DONE
"""
VERSION = "neiro 0.7.0.5 «long-context»"


def main() -> int:
    parsed = parse_eval_log(LOG)
    if parsed["error"] or not parsed["done"] or parsed["model"] != "kokan/weights/candidate/best":
        raise SystemExit(f"RELEASE TEST FAIL: разбор лога {parsed}")
    longctx = {512: 1, 2048: 1, 8192: 1}
    profile = {"profile_p": "0,2,4,6,8,10", "p_n": "6", "gpu_path": "none"}
    report = build_report(LOG, [], longctx, VERSION, profile)
    if not report["ready"]:
        raise SystemExit("RELEASE TEST FAIL: зелёный отчёт не готов")
    ok, reasons = check(report, VERSION, [])
    if not ok or reasons:
        raise SystemExit(f"RELEASE TEST FAIL: зелёный релиз {reasons}")
    ok, reasons = check(report, VERSION + " (x86-64 linux, без libc)", [])
    if not ok or reasons:
        raise SystemExit(f"RELEASE TEST FAIL: суффикс версии {reasons}")

    for label, text, cap in (
            ("gate", LOG.replace("exact=118", "exact=117"), longctx),
            ("longctx", LOG, {512: 1, 2048: 0, 8192: 1}),
            ("no-done", LOG.replace("NANO1_EVAL DONE", ""), longctx),
            ("error", LOG.replace("NANO1_EVAL DONE", "NANO1_EVAL ERROR: нет весов"), longctx)):
        r = build_report(text, [], cap, VERSION)
        if r["ready"]:
            raise SystemExit(f"RELEASE TEST FAIL ({label}): готов при провале")
        ok, reasons = check(r, VERSION, [])
        if ok or not reasons:
            raise SystemExit(f"RELEASE TEST FAIL ({label}): нет причин FAIL")
    ok, reasons = check(report, "neiro 0.7.0.4 «long-context»", [])
    if ok or not any("version" in r for r in reasons):
        raise SystemExit(f"RELEASE TEST FAIL: версия {reasons}")
    ok, reasons = check(report, VERSION, ["kokan/weights/x/Wq_1.nrw", "ni"])
    if ok or len(reasons) != 1:
        raise SystemExit(f"RELEASE TEST FAIL: рантайм в индексе {reasons}")

    with tempfile.TemporaryDirectory(prefix="neiro_release_report_") as td:
        tmp = Path(td)
        gates = tmp / "gates.txt"
        gates.write_text(LOG, encoding="utf-8")
        sweep = tmp / "sweep.tsv"
        sweep.write_text("checkpoint\tdialog\tmath\tenru_lm\tenru_tool\tlm_val\n"
                         "best\t118/118\t38/38\t214/214\t214/214\t4.1\n",
                         encoding="utf-8")
        lctx = tmp / "longctx.tsv"
        lctx.write_text("distance\tgen\texact\n512\tkv\t1\n2048\tkv\t1\n"
                        "8192\tkv\t1\n", encoding="utf-8")
        out = tmp / "report.json"
        res = subprocess.run(
            [sys.executable, str(ROOT / "tools/gate_report.py"),
             "--gates", str(gates), "--sweep", str(sweep),
             "--longctx", str(lctx), "--version", VERSION,
             "--out-json", str(out), "--out-md", str(tmp / "report.md")],
            cwd=ROOT, capture_output=True, encoding="utf-8")
        if res.returncode != 0 or "READY" not in res.stdout:
            print(res.stdout, res.stderr, file=sys.stderr)
            return 1
        payload = json.loads(out.read_text(encoding="utf-8"))
        if not payload["ready"] or len(payload["sweep"]) != 1:
            raise SystemExit(f"RELEASE TEST FAIL: CLI report {payload}")
    print("RELEASE PROCESS OK report/check/version/staged/cli")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
