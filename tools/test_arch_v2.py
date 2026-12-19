#!/usr/bin/env python3
"""Быстрые регрессии отдельной архитектурной ветки v2 (BPE ids + 4 блока).

Проверяет:
  * генератор .nr детерминирован (tools/gen_arch_v2.py --check);
  * быстрый BPE builder побитово совпадает с эталонным bpe_train.nr
    на его эталонном срезе 200000 симв., K=64;
  * encode/decode BPE даёт побайтовый roundtrip;
  * сгенерированные скрипты содержат 4 слоя и не трогают канонические.

Usage: python3 tools/test_arch_v2.py
"""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_mod(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(mod)
    return mod


def main() -> int:
    r = subprocess.run([sys.executable, "tools/gen_arch_v2.py", "--check"],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout.strip() or r.stderr.strip())
        return 1
    print(r.stdout.strip())

    bbm = load_mod("bbm", ROOT / "tools/build_bpe_merges.py")
    text = (ROOT / "kokan/data.books.next.txt").read_text(encoding="utf-8")
    data = bbm.make_sample(text, 200000, None)
    merges, _ = bbm.build(data, 64, log_every=0)
    reference = []
    for line in (ROOT / "kokan/bpe.merges").read_text(encoding="ascii").splitlines()[:64]:
        a, b = line.split()
        reference.append((int(a), int(b)))
    if merges != reference:
        print(f"ARCH V2 TEST FAIL: merges {merges[:4]} != {reference[:4]}")
        return 1
    sample = text[:4000].encode("utf-8")
    ids = bbm.encode_bpe(sample, merges)
    if bbm.decode_bpe(ids, merges) != sample:
        print("ARCH V2 TEST FAIL: BPE roundtrip")
        return 1

    train = (ROOT / "models/neiromantik/train_v2.nr").read_text(encoding="utf-8")
    gen = (ROOT / "models/neiromantik/generate_v2.nr").read_text(encoding="utf-8")
    for l in range(1, 5):
        for w in ("Wq", "Wk", "Wv", "Wo"):
            if f"{w}_{l}" not in train or f"{w}_{l}" not in gen:
                print(f"ARCH V2 TEST FAIL: нет блока {l} ({w})")
                return 1
    if "bpe_decode_ids" not in gen or "bytes_to_text" not in gen:
        print("ARCH V2 TEST FAIL: нет BPE decode")
        return 1
    # ID в gen уже 0-based: смещение 4096 применяется только к NRW1-файлу
    # при обучении. Возврат смещения в inference ломает генерацию (все токены
    # становятся 0, ответ состоит из NUL-байтов) — держим регрессию здесь.
    for bad in ("at(gen, src, 0) + bpe_offset", "at(gen, ri, 0) + bpe_offset",
                "let pred_id = pred - bpe_offset"):
        if bad in gen:
            print(f"ARCH V2 TEST FAIL: inference смещает 0-based ID: {bad}")
            return 1
    for good in ("let n0 = rows(pids)", "let pred_id = pred",
                 "let tail = zeros(gn - n0, 1)",
                 "if stop_nl == 1", "let cut = bi",
                 "let X = zeros(ctxn, V)", "causal_mask(S, ctxn)"):
        if good not in gen:
            print(f"ARCH V2 TEST FAIL: inference не декодирует только новые токены: {good}")
            return 1
    # stop_nl=1 обязан подавать '\n' после промпта в контекст, иначе первым
    # токеном ответа будет сам разделитель и generate вернёт пустую строку.
    if "let pin = strcat(prompt, chr(10))" not in gen:
        print("ARCH V2 TEST FAIL: stop_nl не кодирует разделитель в pin")
        return 1
    print(f"ARCH V2 TEST OK: merges=64 roundtrip=OK layers=4 tokens={len(ids)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
