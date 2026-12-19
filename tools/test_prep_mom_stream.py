#!/usr/bin/env python3
"""Регрессия потока «мама читает и спрашивает»."""

from __future__ import annotations

import json
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MERGES = ROOT / "kokan/ru_v02/ids/merges.txt"
sys.path.insert(0, str(ROOT / "tools"))
from prep_mom_stream import (BPE_OFFSET, CUE, NL_TOK, PAD_ID, mask_positions,  # noqa: E402
                             make_questions, load_merges)


def run(source: Path, out: Path, width: int = 320) -> dict:
    cmd = [sys.executable, str(ROOT / "tools/prep_mom_stream.py"),
           "--source", str(source), "--out-dir", str(out),
           "--merges", str(MERGES), "--W", str(width), "--val-every", "2",
           "--target-chars", "170"]
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, encoding="utf-8")
    if p.returncode != 0:
        print(p.stdout, p.stderr, file=sys.stderr)
        raise SystemExit(1)
    line = p.stdout.strip().splitlines()[-1]
    if line.startswith("MOM STREAM "):
        line = line[len("MOM STREAM "):]
    return json.loads(line)


def main() -> int:
    if not MERGES.is_file():
        print("MOM STREAM TEST SKIP: нет merges")
        return 0
    with tempfile.TemporaryDirectory(prefix="neiro_mom_") as td:
        tmp = Path(td)
        source = tmp / "book.txt"
        source.write_text(
            "Однажды герой долго сидел у окна. Он был расстроен, потому что "
            "письмо не пришло. Поэтому он решил выйти на улицу.\n\n"
            "На улице он встретил старого друга. Они поговорили, и герой "
            "успокоился. Можно было поговорить и раньше.\n\n"
            "Потом они пошли к мосту. Там было тихо и прохладно.\n\n"
            "У моста их ждал неожиданный гость. Герой удивился, но обрадовался.\n\n"
            "Гость рассказал им новость. Она была важной и неожиданной.\n\n"
            "Герой задумался, потому что нужно было решать быстро.\n\n"
            "Друг посоветовал ему не торопиться. Можно было подумать до утра.\n\n"
            "На рассвете они вернулись домой. В городе уже просыпались люди.\n",
            encoding="utf-8")
        out = tmp / "stream"
        meta = run(source, out)
        if meta["train_windows"] < 2 or meta["val_windows"] < 1:
            raise SystemExit(f"MOM STREAM TEST FAIL: мало окон {meta}")
        if "why" not in meta["kinds"] or "continue" not in meta["kinds"]:
            raise SystemExit(f"MOM STREAM TEST FAIL: нет вопросов {meta['kinds']}")

        merges = load_merges(MERGES)
        for name in ("ids.nrw", "ids_val.nrw"):
            import array
            with (out / name).open("rb") as fh:
                assert fh.read(4) == b"NRW1"
                rows, cols = struct.unpack("<QQ", fh.read(16))
                arr = array.array("d")
                arr.frombytes(fh.read())
            if rows % meta["W"] or cols != 1 or len(arr) != rows:
                raise SystemExit(f"MOM STREAM TEST FAIL: {name} header")
            flat = [int(v) for v in arr]
            for off in range(0, rows, meta["W"]):
                w = flat[off:off + meta["W"]]
                if NL_TOK + BPE_OFFSET not in w:
                    raise SystemExit("MOM STREAM TEST FAIL: нет явного NL в окне")
                if mask_positions([v - BPE_OFFSET for v in w]) < 8:
                    raise SystemExit("MOM STREAM TEST FAIL: пустая маска ответа")
                if w[-1] != PAD_ID + BPE_OFFSET:
                    raise SystemExit("MOM STREAM TEST FAIL: окно не допэддено")

        qs = make_questions("Он был расстроен, потому что письмо не пришло.",
                            "Потом они пошли к мосту.")
        if not any(k == "why" and "письмо" in a for _, a, k in qs):
            raise SystemExit(f"MOM STREAM TEST FAIL: извлечение why {qs}")
        if not (out / "pairs_val.tsv").is_file():
            raise SystemExit("MOM STREAM TEST FAIL: нет val-пар")
        st = subprocess.run([sys.executable, str(ROOT / "tools/prep_mom_stream.py"),
                             "--status", "--out-dir", str(out)],
                            cwd=ROOT, capture_output=True, encoding="utf-8")
        if st.returncode or json.loads(st.stdout)["phase"] != "ready":
            raise SystemExit("MOM STREAM TEST FAIL: status")
    print("MOM STREAM TEST OK: nl-mask+retell/why/continue+val")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
