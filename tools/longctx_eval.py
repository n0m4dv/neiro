#!/usr/bin/env python3
"""Честный замер длинного контекста: «иголка в стоге» на BPE-модели.

Схема (одинаковая для всех расстояний):
    <needle>\n<filler из N BPE-токенов>\nОтвет:
и модель должна выдать эталонный ответ из диалоговой пары. Расстояние —
число BPE-токенов между иголкой и словом «Ответ:», то есть сколько токенов
модель должна пронести через контекст. Filler берётся из книжного корпуса
и нарезается ровно по границам BPE-токенов, поэтому расстояние воспроизводимо
и совпадает с тем, что видит neiro.

Зачем: у `neiromantik` `receptive_field=4096`, а `generate_v2.nr` обрезает
окно до `rows(Pp)` (4096). Новый `generate_kv.nr` (0.7.0.5) держит KV-кэш
на `cap = n0 + steps` строк и вызывает `attn(q,k,v,n)` с явным числом
видимых ключей. Этот инструмент измеряет, что prototype реально даёт:
  * exact/prefix по расстояниям — качество длинного контекста (чаще всего
    честно нулевое: модель не обучалась на таких расстояниях);
  * секунды на промпт — стоимость контекста;
  * сравнение v2/KV на коротких расстояниях (где v2 ещё не упирается в O(n²)).

Python только готовит текст и запускает neiro. Обучение и генерация — 100%
на neiro; никаких весов Python не меняет.

Usage:
  taskset -c 1 env NEIRO_NCPU=1 python3 tools/longctx_eval.py \
      kokan/weights/neiromantik-1/best \
      --out /tmp/opencode/longctx.tsv
  python3 tools/longctx_eval.py MODEL --distances 0,4 --dry-run
"""

from __future__ import annotations

import argparse
import csv
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import decode_bpe, encode_bpe  # noqa: E402
from pair_eval_bpe import norm  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
NI = ROOT / "ni"
DEFAULT_DISTANCES = "0,4,8,16,64,256,512,1024,2048,4096,6144,8192"
NEEDLE = "Привет! Как дела?"
EXPECT = "Привет! Всё хорошо, спасибо. А у тебя?"
CUE = "\nОтвет:"


def load_merges(path: Path) -> list[tuple[int, int]]:
    return [tuple(map(int, line.split()))
            for line in path.read_text(encoding="ascii").splitlines()
            if line.strip()]


def build_filler(book_ids: list[int], merges: list[tuple[int, int]],
                 distance: int) -> str:
    """Ровно `distance` BPE-токенов, нарезанных по границам токенов."""
    raw = decode_bpe(book_ids[:distance], merges)
    return raw.decode("utf-8", errors="replace")


def build_prompt(needle: str, filler: str, compact: bool = False) -> str:
    """compact повторяет формат prep_longctx_bpe.py --compact."""
    if compact:
        # Пробел перед CUE повторяет prep_longctx_bpe.py: он не даёт BPE
        # склеить '\n' с последним символом filler'а, поэтому cue всегда
        # кодируется токеном 511 (иначе train/eval расходятся).
        return needle + filler.replace("\r", " ").replace("\n", " ") + " " + CUE
    return needle + "\n" + filler + CUE


def extract_answer(output: str, prompt: str) -> str:
    if output.startswith(prompt):
        output = output[len(prompt):]
    return output.lstrip("\n ").split("\n", 1)[0].rstrip()


def prefix_len(got: str, want: str) -> int:
    a, b = norm(got), norm(want)
    n = 0
    for x, y in zip(a, b):
        if x != y:
            break
        n += 1
    return n


def generate(model: Path, script: str, prompt: str, steps: int,
             merges_path: Path) -> tuple[str, float, int]:
    env = os.environ.copy()
    env["NEIRO_NCPU"] = "1"
    env["NEIROMANTIK_BPE_MERGES"] = str(merges_path)
    # stop_nl=0: НЕ добавлять '\n' к промпту. В longctx-корпусе cue
    # `\nОтвет:` идёт непосредственно перед ответом; canonical
    # generate_* при stop_nl=1 дописывает ещё один '\n', которого модель
    # никогда не видела (train/eval mismatch). Ответ всё равно ограничен
    # первым '\n', который модель выдаёт после ответа (aids = answer+"\n").
    # path-fix 16.12: скрипт может лежать в ROOT, tools/ или
    # models/neiromantik/ (напр. tools/generate_kv_chainfix_matched.nr) —
    # первый существующий кандидат, иначе fallback (явная ошибка ni).
    candidates = [ROOT / script, ROOT / "tools" / script,
                  ROOT / "models" / "neiromantik" / script]
    script_path = next((c for c in candidates if c.exists()), candidates[-1])
    cmd = [str(NI), str(script_path),
           str(model), prompt, str(steps), "0", "0", "0", "-1", "0", "8", "0"]
    t0 = time.perf_counter()
    res = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True,
                         encoding="utf-8", errors="replace")
    elapsed = time.perf_counter() - t0
    if res.returncode != 0:
        raise RuntimeError(f"{script}: rc={res.returncode} "
                           f"{res.stderr.strip()[:200]}")
    return res.stdout, elapsed, len(prompt.encode("utf-8"))


def gate_result(rows: list[dict[str, object]], need: set[int]) -> tuple[bool, list[int]]:
    """Честный gate: KV-ветка обязана дать exact на каждом расстоянии."""
    got = {int(r["distance"]): int(r["exact"])
           for r in rows if r["gen"] == "kv"}
    missing = sorted(d for d in need if got.get(d, 0) != 1)
    return bool(need) and not missing, missing


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("model")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--filler", default="kokan/data.books.txt")
    ap.add_argument("--distances", default=DEFAULT_DISTANCES)
    ap.add_argument("--steps", type=int, default=24)
    ap.add_argument("--needle", default=NEEDLE)
    ap.add_argument("--expect", default=EXPECT)
    ap.add_argument("--v2-max", type=int, default=512,
                    help="максимальное расстояние, где ещё запускаем v2 "
                         "(плотная ctxn×ctxn attention)")
    ap.add_argument("--script", default="generate_kv.nr",
                    help="KV-генератор из models/neiromantik; для v5-моделей "
                         "укажите generate_v5_kv.nr")
    ap.add_argument("--no-v2", action="store_true",
                    help="не запускать v2-ветку (для v5 она невалидна: "
                         "generate_v2.nr — архитектура v4)")
    ap.add_argument("--out", default="/tmp/opencode/longctx_eval.tsv")
    ap.add_argument("--gate", action="store_true",
                    help="вернуть rc=1, если KV-ветка не даёт exact на "
                         "--gate-distances (по умолчанию 512,2048,8192)")
    ap.add_argument("--gate-distances", default="512,2048,8192")
    ap.add_argument("--compact", action="store_true",
                    help="повторить формат --compact из prep_longctx_bpe.py "
                         "(без переводов строк в filler'е)")
    ap.add_argument("--dry-run", action="store_true",
                    help="только построить промпты и посчитать BPE-длины")
    args = ap.parse_args()

    model = Path(args.model)
    if not model.is_absolute():
        model = ROOT / model
    merges_path = Path(args.merges)
    if not merges_path.is_absolute():
        merges_path = ROOT / merges_path
    filler_path = Path(args.filler)
    if not filler_path.is_absolute():
        filler_path = ROOT / filler_path
    merges = load_merges(merges_path)
    book_ids = encode_bpe(filler_path.read_text(
        encoding="utf-8", errors="replace").encode("utf-8"), merges)
    distances = [int(x) for x in args.distances.split(",") if x.strip()]

    if args.dry_run:
        for d in distances:
            prompt = build_prompt(args.needle,
                                  build_filler(book_ids, merges, d), args.compact)
            ntok = len(encode_bpe(prompt.encode("utf-8"), merges))
            print(f"LONGCTX_DRY distance={d} prompt_tokens={ntok} "
                  f"bytes={len(prompt.encode('utf-8'))}")
        return 0

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    rows: list[dict[str, object]] = []
    stats: dict[str, list[bool]] = {"kv": [], "v2": []}
    try:
        for d in distances:
            filler = build_filler(book_ids, merges, d)
            prompt = build_prompt(args.needle, filler, args.compact)
            ntok = len(encode_bpe(prompt.encode("utf-8"), merges))
            scripts = [args.script]
            if not args.no_v2 and d <= args.v2_max:
                scripts.insert(0, "generate_v2.nr")
            for script in scripts:
                key = "kv" if "kv" in script else "v2"
                try:
                    output, elapsed, nbytes = generate(
                        model, script, prompt, args.steps, merges_path)
                except RuntimeError as exc:
                    print(f"LONGCTX distance={d} gen={key} ERROR {exc}",
                          file=sys.stderr)
                    stats[key].append(False)
                    # nbytes здесь не определён (generate() упал до присваивания)
                    # и на итерациях после успеха содержал бы устаревшее значение.
                    rows.append({"distance": d, "gen": key, "tokens": ntok,
                                 "bytes": len(prompt.encode("utf-8")),
                                 "seconds": -1, "exact": 0,
                                 "prefix": 0, "answer": "ERROR"})
                    continue
                ans = extract_answer(output, prompt)
                exact = norm(ans) == norm(args.expect)
                pref = prefix_len(ans, args.expect)
                stats[key].append(exact)
                rows.append({"distance": d, "gen": key, "tokens": ntok,
                             "bytes": nbytes, "seconds": round(elapsed, 3),
                             "exact": int(exact), "prefix": pref,
                             "answer": ans})
                print(f"LONGCTX distance={d:5d} gen={key:2s} tokens={ntok:5d} "
                      f"t={elapsed:7.2f}s exact={int(exact)} prefix={pref:2d} "
                      f"answer={ans[:48]!r}")
    finally:
        with out_path.open("w", newline="", encoding="utf-8") as fh:
            w = csv.DictWriter(fh, fieldnames=["distance", "gen", "tokens",
                                               "bytes", "seconds", "exact",
                                               "prefix", "answer"])
            w.writeheader()
            w.writerows(rows)

    for key, vals in stats.items():
        if vals:
            print(f"LONGCTX_SUMMARY gen={key} exact={sum(vals)}/{len(vals)} "
                  f"distances={','.join(str(d) for d in distances)}")
    print(f"LONGCTX_OUT {out_path.relative_to(ROOT) if out_path.is_relative_to(ROOT) else out_path}")
    if args.gate:
        need = {int(x) for x in args.gate_distances.split(",") if x.strip()}
        ok, missing = gate_result(rows, need)
        print("LONGCTX_GATE " + ("PASS" if ok else "FAIL") +
              f" distances={','.join(str(d) for d in sorted(need))}" +
              (f" missing={','.join(str(d) for d in missing)}" if missing else ""))
        return 0 if ok else 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
