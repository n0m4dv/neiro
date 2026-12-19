#!/usr/bin/env python3
"""Сгенерировать models/neiromantik/generate_v5.nr из generate_v2.nr.

v5 = честная глубина (H между блоками) + ALiBi в Q/K. Pp в forward больше
не участвует. Старый generate_v2.nr не меняется: им пользуются PASS-чекпоинты
soup_g/soup_fin_d.

ALiBi без плотной маски: две координаты Q/K кодируют позицию, поэтому
QK^T содержит c*(j-i), а после scale 1/sqrt(D) — bias (c/sqrt(D))*(j-i).
Та же формула, что в tools/gen_arch_v5_train.py.

Usage: python3 tools/gen_arch_v5_generate.py
       python3 tools/gen_arch_v5_generate.py --check
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "models/neiromantik/generate_v2.nr"
DST = ROOT / "models/neiromantik/generate_v5.nr"

ALIBI_FUNCS = '''
# v5: ALiBi через две координаты Q/K, без плотной WxW-маски.
func alibi_q(Q, n, start, c)
    let i = 0
    while i < n
        let Q = setat(Q, i, 0, -c * (start + i))
        let Q = setat(Q, i, 1, 1)
        let i = i + 1
    end
    return Q
end

func alibi_k(K, n, start, c)
    let i = 0
    while i < n
        let K = setat(K, i, 0, 1)
        let K = setat(K, i, 1, c * (start + i))
        let i = i + 1
    end
    return K
end
'''

POS_ENV = '''
# v5: slope ALiBi; 0.002 даёт bias -1 на 512 и -16 на 8192.
let alibi = 0.002
if slen(env("NEIROMANTIK_ALIBI")) > 0
    let alibi = tonum(env("NEIROMANTIK_ALIBI"))
end
let alibi_c = alibi * sqrt(D)
'''

OLD_EMBED = '''    let X = zeros(ctxn, V)
    let Pc = zeros(ctxn, D)
    let i = 0
    while i < ctxn
        let ci = at(gen, start + i, 0)
        if ci >= V
            let ci = 0
        end
        let X = setat(X, i, ci, 1)
        let j = 0
        while j < D
            let Pc = setat(Pc, i, j, at(Pp, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    let E = addm(matmul(X, We), Pc)
'''

NEW_EMBED = '''    let X = zeros(ctxn, V)
    let i = 0
    while i < ctxn
        let ci = at(gen, start + i, 0)
        if ci >= V
            let ci = 0
        end
        let X = setat(X, i, ci, 1)
        let i = i + 1
    end
    let E = matmul(X, We)
    let H = E
'''


def layer_block(layer: int) -> tuple[str, str]:
    old = (
        f"    let Q = matmul(E, Wq_{layer})\n"
        f"    let K = matmul(E, Wk_{layer})\n"
        f"    let Vv = matmul(E, Wv_{layer})\n"
        "    let S = scalem(matmul(Q, transpose(K)), sc)\n"
        "    let A = softmax(causal_mask(S, ctxn))\n"
        "    let C = matmul(A, Vv)\n"
        f"    let H = addm(E, matmul(C, Wo_{layer}))\n"
    )
    new = (
        f"    let Q = matmul(H, Wq_{layer})\n"
        f"    let K = matmul(H, Wk_{layer})\n"
        "    let Q = alibi_q(Q, ctxn, start, alibi_c)\n"
        "    let K = alibi_k(K, ctxn, start, alibi_c)\n"
        f"    let Vv = matmul(H, Wv_{layer})\n"
        "    let S = scalem(matmul(Q, transpose(K)), sc)\n"
        "    let A = softmax(causal_mask(S, ctxn))\n"
        "    let C = matmul(A, Vv)\n"
        f"    let H = addm(H, matmul(C, Wo_{layer}))\n"
    )
    return old, new


def build() -> str:
    text = SRC.read_text(encoding="utf-8")
    if text.count("func causal_mask(S, T)") != 1:
        raise SystemExit("v5gen: causal_mask не найдена однозначно")
    anchor = "func fill_row_scaled_pow(P, r, V, invt)"
    if text.count(anchor) != 1:
        raise SystemExit("v5gen: anchor fill_row_scaled_pow не найден")
    text = text.replace(anchor, ALIBI_FUNCS.lstrip("\n") + "\n" + anchor)
    if text.count("let sc = 1 / sqrt(D)") != 1:
        raise SystemExit("v5gen: sc не найден однозначно")
    text = text.replace(
        "let sc = 1 / sqrt(D)\n",
        "let sc = 1 / sqrt(D)\n" + POS_ENV.lstrip("\n"),
    )
    if text.count(OLD_EMBED) != 1:
        raise SystemExit("v5gen: embedding-блок не найден однозначно")
    text = text.replace(OLD_EMBED, NEW_EMBED)
    for layer in range(1, 5):
        old, new = layer_block(layer)
        if text.count(old) != 1:
            raise SystemExit(f"v5gen: слой {layer} не найден однозначно")
        text = text.replace(old, new)
    text = text.replace(
        "# models/neiromantik/generate_v2.nr — СГЕНЕРИРОВАНО tools/gen_arch_v2.py.",
        "# models/neiromantik/generate_v5.nr — СГЕНЕРИРОВАНО "
        "tools/gen_arch_v5_generate.py.\n"
        "# v5: H между блоками + ALiBi (Pp в forward не участвует).",
        1,
    )
    return text


def main() -> int:
    text = build()
    if "--check" in sys.argv:
        if not DST.exists() or DST.read_text(encoding="utf-8") != text:
            print(f"V5GEN CHECK FAIL: {DST.relative_to(ROOT)} устарел")
            return 1
        print(f"V5GEN CHECK OK: {DST.relative_to(ROOT)}")
        return 0
    tmp = DST.with_suffix(DST.suffix + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, DST)
    print(f"V5GEN {DST.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
