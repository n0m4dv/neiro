#!/usr/bin/env python3
"""Точность 4-блочной BPE-модели на корпусе «вопрос/ответ».

Аналог tools/pair_eval.py, но вызывает generate_v2.nr и передаёт merges
через NEIROMANTIK_BPE_MERGES. Стоп по первой новой строке, greedy.

Usage: python3 tools/pair_eval_bpe.py MODEL CORPUS MERGES [STEPS]
                                     [--limit N] [--offset N]

--limit/--offset задают окно пар для быстрого честного скрининга
чекпоинтов. По умолчанию оцениваются все пары (ровно так же, как в gates).
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NI = ROOT / "ni"
GEN = ROOT / os.environ.get("NEIROMANTIK_GEN", "models/neiromantik/generate_v2.nr")


def norm(s: str) -> str:
    return s.replace("\u2014", "-").replace("\u2013", "-")


def load_pairs(path: Path) -> list[tuple[str, str]]:
    lines = [
        line.strip()
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]
    if len(lines) % 2:
        raise SystemExit(f"pair_eval_bpe: нечётное число реплик в {path}")
    return list(zip(lines[::2], lines[1::2]))


def main() -> int:
    # Позиционные аргументы сохраняем как есть: tools/eval_nano1.sh и gates
    # вызывают скрипт без флагов, поэтому поведение по умолчанию не меняется.
    pos: list[str] = []
    limit = offset = 0
    i = 1
    while i < len(sys.argv):
        a = sys.argv[i]
        if a in ("--limit", "--offset"):
            if i + 1 >= len(sys.argv):
                print(f"pair_eval_bpe: {a} требует число", file=sys.stderr)
                return 2
            val = int(sys.argv[i + 1])
            if val < 0:
                print(f"pair_eval_bpe: {a} не может быть отрицательным",
                      file=sys.stderr)
                return 2
            if a == "--limit":
                limit = val
            else:
                offset = val
            i += 2
            continue
        if a.startswith("--limit=") or a.startswith("--offset="):
            key, val_s = a.split("=", 1)
            val = int(val_s)
            if val < 0:
                print(f"pair_eval_bpe: {key} не может быть отрицательным",
                      file=sys.stderr)
                return 2
            if key == "--limit":
                limit = val
            else:
                offset = val
        else:
            pos.append(a)
        i += 1
    if len(pos) < 3:
        print("usage: pair_eval_bpe.py MODEL CORPUS MERGES [STEPS] "
              "[--limit N] [--offset N]", file=sys.stderr)
        return 2
    model, corpus, merges = pos[0], Path(pos[1]), Path(pos[2])
    steps = pos[3] if len(pos) > 3 else "128"
    pairs = load_pairs(corpus)
    total_pairs = len(pairs)
    if offset:
        pairs = pairs[offset:]
    if limit:
        pairs = pairs[:limit]
    env = os.environ.copy()
    env["NEIROMANTIK_BPE_MERGES"] = str(merges)
    env.setdefault("NEIRO_NCPU", "4")
    # T1 (TZ doc/tz_20261213_neiromantik_working.md §5): error-dump упавших
    # пар в файл из env PAIR_EVAL_DUMP_FAIL (иначе мисматчи молчаливы)
    dump_path = os.environ.get("PAIR_EVAL_DUMP_FAIL")
    dump_f = open(dump_path, "a", encoding="utf-8") if dump_path else None
    exact = 0
    for q, want in pairs:
        res = subprocess.run(
            [str(NI), str(GEN), model, q, steps, "0", "0", "0", "-1", "0",
             "8", "1"],
            cwd=ROOT, env=env, capture_output=True,
            encoding="utf-8", errors="replace",
        )
        # Раньше несуществующая/сломанная модель давала пустой stdout и
        # тихо считалась как 0/N. gates должны падать, а не молчать.
        if res.returncode != 0:
            print(f"PAIR_EVAL_BPE ERROR model={model} q={q!r} "
                  f"rc={res.returncode} stderr={res.stderr.strip()[:200]}",
                  file=sys.stderr)
            return 2
        out = res.stdout
        if out.startswith(q):
            out = out[len(q):]
        ans = out.lstrip("\n ").split("\n", 1)[0].rstrip()
        if norm(ans) == norm(want):
            exact += 1
        elif dump_f:
            dump_f.write(f"{corpus.name}\t{q}\t{want}\t{ans}\n")
    if dump_f:
        dump_f.close()
    print(f"PAIR_EVAL_BPE corpus={corpus.name} pairs={len(pairs)} "
          f"total={total_pairs} offset={offset} exact={exact}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
