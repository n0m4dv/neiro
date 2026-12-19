#!/usr/bin/env python3
"""Генератор inference-ветки с KV-кэшем и tiled `attn()` (v0.7.0.5).

Выход: `models/neiromantik/generate_kv.nr`.

Зачем: штатный `generate_v2.nr` на каждом шаге пересчитывает ВСЕ K/V и
плотную `ctxn×ctxn` матрицу оценок, а при `ctxn > rows(Pp)` просто обрезает
прошлый контекст до 4096 токенов. Это делает длинный контекст недоступным
и дорогим. `attn(q,k,v)` из 0.7.0.0 считает те же оценки тайлами 512 строк
и не требует плотной матрицы; с 0.7.0.4 у него есть 4-й аргумент `n`,
ограничивающий видимую часть ключей. Это позволяет держать K/V-кэш
предвыделенного размера `cap = n0 + steps` и не копировать его целиком на
каждом шаге генерации.

Как сделано:
  * BPE-кодек, аргументы CLI и загрузка весов берутся из проверенного
    `tools/gen_arch_v2.py` (до цикла генерации) — правила gates не меняем;
  * K/V всех слоёв зависят только от embedding токена (`E = X·We + Pc`),
    поэтому сначала одним проходом заполняем кэш промпта, а затем считаем
    attention только для последнего токена и каждого нового токена;
  * `setat()` в neiro меняет матрицу на месте, поэтому кэш не копируется:
    каждая новая строка записывается в предвыделенную матрицу;
  * с 0.7.0.5 промпт заполняется пачками по `FILL_BATCH=512` токенов:
    matmul(X[512,V], We[D,V]) вместо 512 отдельных matvec. Это не меняет
    результат (строки считаются тем же matmul), но убирает лишние
    вызовы интерпретатора — на 4096 токенах замер 49.7 с -> 42.2 с;
  * позиции берутся из `Pp[s % rows(Pp)]`. Это честно описанный прототип:
    при s >= rows(Pp) позиции «заворачиваются», полный T-context требует
    длинной матрицы Pp и отдельного обучения.

Usage: python3 tools/gen_arch_kv.py
       ./ni models/neiromantik/generate_kv.nr MODEL PROMPT STEPS ...
"""

from __future__ import annotations

from pathlib import Path

from gen_arch_v2 import generate_script

ROOT = Path(__file__).resolve().parent.parent
MARK = "let s = 0\nwhile s < steps"


def embed_block(indent: str = "") -> list[str]:
    """Вектор токена `s`: one-hot + позиционное вложение."""
    p = indent
    return [
        p + "let tok = at(outgen, s, 0)",
        p + "let X = zeros(1, V)",
        p + "if tok < V",
        p + "    let X = setat(X, 0, tok, 1)",
        p + "end",
        p + "let pidx = s % Tpos",
        p + "let Pc = zeros(1, D)",
        p + "let jj = 0",
        p + "while jj < D",
        p + "    let Pc = setat(Pc, 0, jj, at(Pp, pidx, jj))",
        p + "    let jj = jj + 1",
        p + "end",
        p + "let E = addm(matmul(X, We), Pc)",
    ]


FILL_BATCH = 512


def fill_block(batch: int) -> list[str]:
    """K/V промпта пачками: matmul(bs×V, V×D) вместо bs matvec-вызовов."""
    o = [
        "# Проход 1: K/V для всех токенов промпта (in-place, без копирования).",
        f"let FILL_BATCH = {batch}",
        "let s = 0", "while s < n0",
        f"    let bs = {batch}",
        "    if s + bs > n0", "        let bs = n0 - s", "    end",
        "    let X = zeros(bs, V)",
        "    let Pc = zeros(bs, D)",
        "    let ii = 0", "    while ii < bs",
        "        let tok = at(outgen, s + ii, 0)",
        "        if tok < V",
        "            let X = setat(X, ii, tok, 1)",
        "        end",
        "        let pidx = (s + ii) % Tpos",
        "        let jj = 0", "        while jj < D",
        "            let Pc = setat(Pc, ii, jj, at(Pp, pidx, jj))",
        "            let jj = jj + 1", "        end",
        "        let ii = ii + 1", "    end",
        "    let E = addm(matmul(X, We), Pc)",
    ]
    for layer in range(1, 5):
        o += [
            f"    let K{layer} = matmul(E, Wk_{layer})",
            f"    let V{layer} = matmul(E, Wv_{layer})",
            "    let ii = 0", "    while ii < bs",
            "        let jj = 0", "        while jj < D",
            f"            let Kc{layer} = setat(Kc{layer}, s + ii, jj, at(K{layer}, ii, jj))",
            f"            let Vc{layer} = setat(Vc{layer}, s + ii, jj, at(V{layer}, ii, jj))",
            "            let jj = jj + 1", "        end",
            "        let ii = ii + 1", "    end",
        ]
    o += ["    let s = s + bs", "end"]
    return o


def qkv_block(layer: int, indent: str = "") -> list[str]:
    p = indent
    return [
        p + f"let Q{layer} = matmul(E, Wq_{layer})",
        p + f"let K{layer} = matmul(E, Wk_{layer})",
        p + f"let V{layer} = matmul(E, Wv_{layer})",
    ]


def kv_only_block(layer: int, indent: str = "") -> list[str]:
    """При заполнении кэша прошлым токенам Q не нужен."""
    p = indent
    return [
        p + f"let K{layer} = matmul(E, Wk_{layer})",
        p + f"let V{layer} = matmul(E, Wv_{layer})",
    ]


def q_only_block(layer: int, indent: str = "") -> list[str]:
    """Последний токен промпта: K/V уже в кэше, нужен только Q."""
    p = indent
    return [p + f"let Q{layer} = matmul(E, Wq_{layer})"]


def store_block(layer: int, indent: str = "") -> list[str]:
    """Записать K/V текущего токена в строку s предвыделенного кэша."""
    p = indent
    return [
        p + "let jj = 0",
        p + "while jj < D",
        p + f"    let Kc{layer} = setat(Kc{layer}, s, jj, at(K{layer}, 0, jj))",
        p + f"    let Vc{layer} = setat(Vc{layer}, s, jj, at(V{layer}, 0, jj))",
        p + "    let jj = jj + 1",
        p + "end",
    ]


def attention_block(nvalid: str, indent: str = "") -> list[str]:
    """В v2 все 4 головы читают одно E; H живёт только внутри FFN."""
    p = indent
    out: list[str] = []
    for layer in range(1, 5):
        out += [
            p + f"let C = attn(Q{layer}, Kc{layer}, Vc{layer}, {nvalid})",
            p + f"let H{layer} = addm(E, matmul(C, Wo_{layer}))",
            p + f"let F = matmul(relu(matmul(H{layer}, Wf{layer}a)), Wf{layer}b)",
            p + f"let H{layer} = addm(H{layer}, F)",
        ]
    out += [p + "let Z = matmul(H4, Wh)"]
    return out


def kv_script() -> str:
    src = generate_script()
    if MARK not in src:
        raise SystemExit("gen_arch_kv: не найден маркер цикла в generate_v2")
    o: list[str] = [src.split(MARK, 1)[0].rstrip("\n"), "",
                    "# ---- v0.7.0.5: KV-cache + batched fill + tiled attn (СГЕНЕРИРОВАНО gen_arch_kv.py) ----",
                    "# ВАЖНО: режим не меняет веса и не обучает; inference-only.",
                    "let Tpos = rows(Pp)",
                    "if Tpos < 1", "    let Tpos = 1", "end",
                    "let cap = n0 + steps",
                    "if cap < 1", "    let cap = 1", "end",
                    ]
    for layer in range(1, 5):
        o += [f"let Kc{layer} = zeros(cap, D)",
              f"let Vc{layer} = zeros(cap, D)"]
    o += ["let outgen = zeros(cap, 1)", "let ip = 0",
          "while ip < n0",
          "    let outgen = setat(outgen, ip, 0, at(gen, ip, 0))",
          "    let ip = ip + 1", "end",
          ]
    o += fill_block(FILL_BATCH)
    o += ["# Проход 2: внимание только к последнему токену промпта.",
          "# K/V последнего токена уже в кэше; пересчитываем только его Q.",
          "let s = n0 - 1", "if s < 0", "    let s = 0", "end"]
    o += embed_block()
    for layer in range(1, 5):
        o += q_only_block(layer)
    o += attention_block("n0")

    # Новые токены: сначала предсказание из уже посчитанного Z, затем запись
    # K/V нового токена в кэш и пересчёт Z для следующего шага.
    o += [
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
        # gcount уже увеличен: только что предсказанный токен занимает
        # индекс gcount-1 и становится новой (последней) строкой кэша.
        "        let s = gcount - 1",
    ]
    o += embed_block("        ")
    for layer in range(1, 5):
        o += qkv_block(layer, "        ")
        o += store_block(layer, "        ")
    o += attention_block("gcount", "        ")
    o += [
        "    end",
        "end",
        "# Декодируем только новые токены — как и в generate_v2.nr",
        "let tail = zeros(gcount - n0, 1)", "let ti = 0",
        "while ti < gcount - n0",
        "    let tail = setat(tail, ti, 0, at(outgen, n0 + ti, 0))",
        "    let ti = ti + 1", "end",
        "let all_bytes = bpe_decode_ids(tail, pairs)",
        "if stop_nl == 1",
        "    let cut = rows(all_bytes)", "    let bi = 0",
        "    while bi < rows(all_bytes)",
        "        if at(all_bytes, bi, 0) == 10",
        "            let cut = bi", "            break", "        end",
        "        let bi = bi + 1", "    end",
        "    let trimmed = zeros(cut, 1)", "    let bi = 0",
        "    while bi < cut",
        "        let trimmed = setat(trimmed, bi, 0, at(all_bytes, bi, 0))",
        "        let bi = bi + 1", "    end",
        "    let all_bytes = trimmed", "end",
        'let decoded = bytes_to_text(all_bytes, "/tmp/opencode/neiro_kv_gen.bin")',
        "print strcat(outtext, decoded)",
    ]
    return "\n".join(o) + "\n"


def main() -> int:
    target = ROOT / "models" / "neiromantik" / "generate_kv.nr"
    target.parent.mkdir(parents=True, exist_ok=True)
    text = kv_script()
    target.write_text(text, encoding="utf-8")
    print(f"generated {target.relative_to(ROOT)} ({text.count(chr(10))} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
