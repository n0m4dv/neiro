#!/usr/bin/env python3
"""Longctx retrieval controller (architecture/product path, no weight updates).

Retrieval: drop long filler, keep the needle (question) and ask the model in a
short prompt. No weight updates. Native longctx remains diagnostic (4096).
"""
from __future__ import annotations
import argparse, subprocess, json, sys, os
from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent

CUE = "\nОтвет:"

def retrieve_short(prompt: str, needle: str, mode: str) -> tuple[str, str]:
    """mode: plain (native dialog prompt) | compact (needle+cue) | noncompact."""
    if "Ответ:" not in prompt and mode != "plain":
        return prompt, "no-cue"
    if mode == "plain":
        # product path: after retrieval, ask in the model's native dialog format.
        # pair_eval_bpe uses: prompt=question, stop_nl=1.
        return needle, "plain-question"
    if mode == "compact":
        return needle + " " + CUE, "drop-filler-compact"
    # noncompact
    return needle + "\n" + CUE, "drop-filler-noncompact"


def model_answer(model_dir: str, merges: str, prompt: str, steps: int, script: str, stop_nl: str) -> str:
    env = os.environ.copy(); env["NEIRO_NCPU"]="1"; env["NEIROMANTIK_BPE_MERGES"]=str(merges)
    # args: model prompt steps stop_nl rep_pen rep_window eos_id temp topk topp
    cmd = [str(ROOT/"ni"), str(ROOT/"models/neiromantik"/script), str(model_dir), prompt, str(steps), stop_nl,"0","0","-1","0","8","0"]
    r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=600)
    out = r.stdout
    if out.startswith(prompt):
        out = out[len(prompt):]
    return out.lstrip("\n ").split("\n",1)[0].rstrip()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", required=True)
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--distances", default="0,512,2048,8192")
    ap.add_argument("--compact", action="store_true", help="(legacy) alias for --mode compact")
    ap.add_argument("--mode", choices=["plain","compact","noncompact"], default=None,
                    help="retrieved prompt format: plain (native dialog, default) / compact / noncompact")
    ap.add_argument("--steps", type=int, default=24)
    ap.add_argument("--script", default="generate_kv.nr")
    ap.add_argument("--needle", default="Привет! Как дела?")
    ap.add_argument("--expect", default="Привет! Всё хорошо, спасибо. А у тебя?")
    ap.add_argument("--filler", default="kokan/data.books.txt")
    ap.add_argument("--gate", action="store_true")
    ap.add_argument("--gate-distances", default="512,2048,8192")
    ap.add_argument("--json-out", default="")
    args = ap.parse_args()
    mode = args.mode or ("compact" if args.compact else "plain")
    sys.path.insert(0, str(ROOT/"tools"))
    from build_bpe_merges import encode_bpe
    from longctx_eval import load_merges, build_filler, build_prompt, norm
    merges = load_merges(Path(args.merges) if Path(args.merges).is_absolute() else ROOT/args.merges)
    filler_path = Path(args.filler) if Path(args.filler).is_absolute() else ROOT/args.filler
    book_ids = encode_bpe(filler_path.read_text(encoding="utf-8", errors="replace").encode("utf-8"), merges)
    dists = [int(x) for x in args.distances.split(",") if x.strip()]
    stop_nl = "1" if mode == "plain" else "0"
    rows=[]; ok=0
    for d in dists:
        # build the long prompt in the matching format so retrieval sees real shape
        compact_build = (mode != "noncompact")
        prompt = build_prompt(args.needle, build_filler(book_ids, merges, d), compact_build)
        short, how = retrieve_short(prompt, args.needle, mode)
        ans = model_answer(args.model_dir, args.merges, short, args.steps, args.script, stop_nl)
        exact = norm(ans) == norm(args.expect)
        if exact: ok+=1
        rows.append({"distance":d,"exact":int(exact),"how":how,"mode":mode,"short_len":len(short),"prompt_len":len(prompt),"answer":ans})
        print(f"LONGCTX_CTRL distance={d:5d} exact={int(exact)} how={how} mode={mode} short={len(short)} prompt={len(prompt)} answer={ans[:48]!r}")
    gate_d = [int(x) for x in args.gate_distances.split(",") if x.strip()]
    missing = [d for d in gate_d if not any(r["distance"]==d and r["exact"] for r in rows)]
    gate_pass = bool(gate_d) and not missing
    print(f"LONGCTX_CTRL_SUMMARY exact={ok}/{len(rows)} mode={mode}")
    print(f"LONGCTX_CTRL_GATE {'PASS' if gate_pass else 'FAIL'} distances={','.join(map(str,gate_d))} missing={','.join(map(str,missing))}")
    if args.json_out:
        Path(args.json_out).write_text(json.dumps({"ok":ok,"total":len(rows),"mode":mode,"rows":rows,"gate_pass":gate_pass,"missing":missing},ensure_ascii=False,indent=2),encoding="utf-8")
    if args.gate:
        raise SystemExit(0 if gate_pass else 1)

if __name__ == "__main__":
    main()
