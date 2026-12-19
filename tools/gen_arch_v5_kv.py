#!/usr/bin/env python3
"""models/neiromantik/generate_v5_kv.nr — v5 с KV-кэшем и честной глубиной.

Почему нельзя взять generate_kv.nr: он заполняет K/V всех слоёв из одного
`E`, потому что в v4 все блоки читали E. В v5 слой l зависит от H после
слоя l-1, поэтому prefill идёт последовательно по токенам: токен i видит
ключи 0..i (causal by construction), K/V пишутся в кэш по слоям.

Это O(n^2) prefill, как у любого глубокого Transformer с KV-кэшем; зато
память O(n*D) и нет плотной n×n маски. Для n=8192 prefill заметно дороже
старого 1-блочного kv, но корректен.

Usage: python3 tools/gen_arch_v5_kv.py
       ./ni models/neiromantik/generate_v5_kv.nr MODEL PROMPT STEPS ...
"""
from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "models/neiromantik/generate_v5.nr"
DST = ROOT / "models/neiromantik/generate_v5_kv.nr"
MARK = "let s = 0\nwhile s < steps"
LAYERS = 4


def token_forward(pos: str, valid: str, indent: str = "    ") -> list[str]:
    p = indent
    o = [
        p + f"let tok = at(outgen, {pos}, 0)",
        p + "let X = zeros(1, V)",
        p + "if tok < V",
        p + "    let X = setat(X, 0, tok, 1)",
        p + "end",
        p + "let H = matmul(X, We)",
    ]
    for l in range(1, LAYERS + 1):
        o += [
            p + f"let Q = matmul(H, Wq_{l})",
            p + f"let K = matmul(H, Wk_{l})",
            p + f"let Q = alibi_q(Q, 1, {pos}, alibi_c)",
            p + f"let K = alibi_k(K, 1, {pos}, alibi_c)",
            p + f"let Vv = matmul(H, Wv_{l})",
            p + "let jj = 0",
            p + "while jj < D",
            p + f"    let Kc{l} = setat(Kc{l}, {pos}, jj, at(K, 0, jj))",
            p + f"    let Vc{l} = setat(Vc{l}, {pos}, jj, at(Vv, 0, jj))",
            p + "    let jj = jj + 1",
            p + "end",
            p + f"let C = attn(Q, Kc{l}, Vc{l}, {valid})",
            p + f"let H = addm(H, matmul(C, Wo_{l}))",
            p + f"let F = matmul(relu(matmul(H, Wf{l}a)), Wf{l}b)",
            p + "let H = addm(H, F)",
        ]
    return o


def kv_script() -> str:
    src = SRC.read_text(encoding="utf-8")
    if src.count(MARK) != 1:
        raise SystemExit("v5kv: маркер цикла не найден однозначно")
    o: list[str] = [src.split(MARK, 1)[0].rstrip("\n"), "",
                    "# ---- v5 KV: sequential causal prefill + incremental decode ----",
                    "# (СГЕНЕРИРОВАНО tools/gen_arch_v5_kv.py)",
                    "let cap = n0 + steps",
                    "if cap < 1", "    let cap = 1", "end",
                    "let outgen = zeros(cap, 1)",
                    "let ip = 0",
                    "while ip < n0",
                    "    let outgen = setat(outgen, ip, 0, at(gen, ip, 0))",
                    "    let ip = ip + 1",
                    "end",
                    ]
    for l in range(1, LAYERS + 1):
        o += [f"let Kc{l} = zeros(cap, D)", f"let Vc{l} = zeros(cap, D)"]
    o += ["let Z = zeros(1, V)", "",
          "# Prefill: токен i видит ключи 0..i, поэтому causal соблюдён",
          "# без плотной маски; K/V каждого слоя пишутся в свой кэш.",
          "let ii = 0", "while ii < n0"]
    o += token_forward("ii", "ii + 1")
    o += [
        "    if ii == n0 - 1",
        "        let Z = matmul(H, Wh)",
        "    end",
        "    let ii = ii + 1",
        "end",
        "",
        "# Decode: предсказание из Z, затем forward нового токена и запись K/V.",
        "let gcount = n0",
        "while gcount < cap",
        "    if rep > 0",
        "        let rs = gcount - rep_window",
        "        if rs < 0", "            let rs = 0", "        end",
        "        let ri = rs",
        "        while ri < gcount",
        "            let ci = at(outgen, ri, 0)",
        "            if ci < V",
        "                let Z = setat(Z, 0, ci, at(Z, 0, ci) - rep)",
        "            end",
        "            let ri = ri + 1",
        "        end",
        "    end",
        "    let Pr = softmax(Z)",
        "    let pred_id = sample_from_probs(Pr, 0, V, temp, topk, topp)",
        "    let outgen = setat(outgen, gcount, 0, pred_id)",
        "    let gcount = gcount + 1",
        "    if stop_nl == 1",
        "        let one = bpe_decode_ids(mat(1, 1, pred_id), pairs)",
        "        let br = 0", "        let bi = 0",
        "        while bi < rows(one)",
        "            if at(one, bi, 0) == 10", "                let br = 1", "            end",
        "            let bi = bi + 1", "        end",
        "        if br == 1", "            break", "        end",
        "    end",
        "    if gcount < cap",
        "        let s = gcount - 1",
    ]
    o += token_forward("s", "gcount", "        ")
    o += [
        "        let Z = matmul(H, Wh)",
        "    end",
        "end",
        "",
        "# Декодируем только новые токены.",
        "let tail = zeros(gcount - n0, 1)",
        "let ti = 0",
        "while ti < gcount - n0",
        "    let tail = setat(tail, ti, 0, at(outgen, n0 + ti, 0))",
        "    let ti = ti + 1",
        "end",
        "let all_bytes = bpe_decode_ids(tail, pairs)",
        "if stop_nl == 1",
        "    let cut = rows(all_bytes)",
        "    let bi = 0",
        "    while bi < rows(all_bytes)",
        "        if at(all_bytes, bi, 0) == 10",
        "            let cut = bi", "            break", "        end",
        "        let bi = bi + 1",
        "    end",
        "    let trimmed = zeros(cut, 1)",
        "    let bi = 0",
        "    while bi < cut",
        "        let trimmed = setat(trimmed, bi, 0, at(all_bytes, bi, 0))",
        "        let bi = bi + 1",
        "    end",
        "    let all_bytes = trimmed",
        "end",
        'let decoded = bytes_to_text(all_bytes, "/tmp/opencode/neiro_v5_kv_gen.bin")',
        "print strcat(outtext, decoded)",
    ]
    return "\n".join(o) + "\n"


def main() -> int:
    text = kv_script()
    DST.write_text(text, encoding="utf-8")
    print(f"V5KV {DST.relative_to(ROOT)} ({text.count(chr(10))} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
