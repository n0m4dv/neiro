#!/usr/bin/env python3
"""Compute BPE-model NLL (surprise) for a text using existing eval_v3.nr.

No weights changed. Layer-A surprise hook.
"""
from __future__ import annotations

import argparse
import array
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import encode_bpe  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
NI = ROOT / "ni"
BPE_OFFSET = 4096


def load_merges(path: Path) -> list[tuple[int, int]]:
    return [tuple(map(int, line.split())) for line in path.read_text(encoding="ascii").splitlines() if line.strip()]


def write_nrw1(path: Path, values: list[int]) -> None:
    data = array.array("d", [float(v) for v in values])
    with path.open("wb") as f:
        f.write(b"NRW1")
        f.write(struct.pack("<QQ", len(values), 1))
        data.tofile(f)


def nll_for_text(model_dir: Path, text: str, merges_path: Path, W: int = 32, max_wins: int = 1) -> dict[str, object]:
    merges = load_merges(merges_path)
    ids = [BPE_OFFSET + t for t in encode_bpe(text.encode("utf-8"), merges)]
    # eval_v3 needs ntext > W. Pick adaptive W for short texts.
    use_w = W
    if len(ids) <= use_w:
        # try smaller windows down to 8
        for cand in (16, 8, 4):
            if len(ids) > cand:
                use_w = cand
                break
    if len(ids) <= use_w:
        return {"ok": 0, "error": f"text too short for W={W}: tokens={len(ids)}", "tokens": len(ids), "val_loss": None, "nll": None}
    with tempfile.TemporaryDirectory(prefix="memnll_", dir="/tmp/opencode") as td:
        ids_path = Path(td) / "ids.nrw"
        write_nrw1(ids_path, ids)
        cmd = [str(NI), str(ROOT / "models/neiromantik/eval_v3.nr"), str(model_dir), str(ids_path), str(max_wins), str(use_w)]
        env = os.environ.copy()
        env.setdefault("NEIRO_NCPU", "1")
        res = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
    out = (res.stdout + "\n" + res.stderr).strip()
    if res.returncode != 0 or "FAIL" in out:
        return {"ok": 0, "error": out[-400:], "tokens": len(ids), "val_loss": None}
    vals: dict[str, object] = {"ok": 1, "tokens": len(ids), "W_used": use_w, "raw": out.splitlines()[-1] if out else ""}
    parts = out.replace("\n", " ").split()
    i = 0
    while i < len(parts):
        part = parts[i]
        if "=" in part:
            k, v = part.split("=", 1)
            if v == "" and i + 1 < len(parts):
                v = parts[i + 1]
                i += 1
            try:
                vals[k] = float(v) if "." in v or "e" in v.lower() else int(v)
            except ValueError:
                try:
                    vals[k] = float(v)
                except ValueError:
                    vals[k] = v
        i += 1
    # normalize
    if "val_loss" in vals:
        try:
            vals["nll"] = float(vals["val_loss"])
        except Exception:
            vals["nll"] = None
    return vals


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("model_dir")
    ap.add_argument("text")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--W", type=int, default=32)
    ap.add_argument("--max-wins", type=int, default=1)
    args = ap.parse_args()
    r = nll_for_text(Path(args.model_dir), args.text, Path(args.merges), W=args.W, max_wins=args.max_wins)
    if not r.get("ok"):
        print("MEMORY_NLL FAIL", r.get("error", ""))
        return 1
    print(f"MEMORY_NLL nll={r.get('nll')} ppl={r.get('ppl')} tokens={r.get('tokens')} wins={r.get('wins')} oov={r.get('oov')}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
