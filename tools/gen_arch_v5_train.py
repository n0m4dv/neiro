#!/usr/bin/env python3
"""Генератор v5: честная глубина + ALiBi вместо обучаемой таблицы позиций.

Отличие от train_v4.nr (v4 оставлен без изменений для старых чекпоинтов):
  * H реально передаётся между блоками: Q/K/V слоя l считаются из H, а не
    из E; residual-поток идёт через все 4 блока. В v4 все блоки читали E,
    H перезаписывался, и Wq_1..3/Wk_1..3/Wv_1..3/Wo_1..3/Wf1..3* имели
    ровно нулевой градиент;
  * позиции задаются ALiBi: к QK^T добавляется -slope*(i-j) до softmax,
    causal-часть остаётся. Pp больше не участвует в forward (её градиент
    и раньше был нулевым из-за setat), поэтому longctx не требует
    расширения Pp;
  * slope по умолчанию 0.002; переопределяется NEIROMANTIK_ALIBI. При
    distance 512 bias ~ -1, при 8192 ~ -16 — достаточно мягко, чтобы
    дальние токены оставались достижимы.

Остальной контракт (ids, val, SGD momentum, clip, resume, best/last,
NEIROMANTIK_* env) совпадает с train_v4.nr.

Usage:
  python3 tools/gen_arch_v5_train.py            # models/neiromantik/train_v5.nr
  python3 tools/gen_arch_v5_train.py --check    # проверить актуальность
"""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAYERS = 4
WEIGHTS = (
    ["We", "Pp"]
    + [f"Wq_{l}" for l in range(1, LAYERS + 1)]
    + [f"Wk_{l}" for l in range(1, LAYERS + 1)]
    + [f"Wv_{l}" for l in range(1, LAYERS + 1)]
    + [f"Wo_{l}" for l in range(1, LAYERS + 1)]
    + [f"Wf{l}a" for l in range(1, LAYERS + 1)]
    + [f"Wf{l}b" for l in range(1, LAYERS + 1)]
    + ["Wh"]
)


def train_script() -> str:
    o: list[str] = []

    def b(*parts: str) -> None:
        o.append("\n".join(parts) + "\n")

    b(
        "# models/neiromantik/train_v5.nr — СГЕНЕРИРОВАНО tools/gen_arch_v5_train.py.",
        "# neiromantik-1: LM-imprint предметных/core-корпусов поверх v0.2-ru.",
        "# W=128 — одна выровненная пара «промпт/ответ» на окно; Pp остаётся",
        "# полной (4096 строк), в forward берутся первые W позиций.",
        "#",
        "# Usage: ni models/neiromantik/train_v5.nr [ids] [ids_val] [epochs]",
        "#        [out_dir] [load_dir] [W] [eta] [momentum]",
        "# Env NEIROMANTIK_LR_EFF=x: eta = x*(1-momentum) — эффективный шаг SGD.",
        "# Env NEIROMANTIK_TRAIN_ONLY=Wh,Wh2: обнулить градиенты остальных весов.",
        "# Env NEIROMANTIK_RESUME=1: продолжить эпохи из load_dir/meta.txt.",
        "# best содержит momentum-буферы best-эпохи (безопасно для resume).",
    )

    b(
        "func lab_mm(a, b, gpu)",
        "    if gpu == 1",
        "        return gpumatmul(a, b)",
        "    end",
        "    return matmul(a, b)",
        "end",
        "",
        "func cmap_from_vocab(vocab)",
        "    let cps = codepoints(vocab)",
        "    let cmap = zeros(1114112, 1)",
        "    let i = 0",
        "    while i < rows(cps)",
        "        let cmap = setat(cmap, at(cps, i, 0), 0, i)",
        "        let i = i + 1",
        "    end",
        "    return cmap",
        "end",
        "",
        "func causal_mask(W)",
        "    let S = zeros(W, W)",
        "    let i = 0",
        "    while i < W",
        "        let j = i + 1",
        "        while j < W",
        "            let S = setat(S, i, j, -1000000000)",
        "            let j = j + 1",
        "        end",
        "        let i = i + 1",
        "    end",
        "    return S",
        "end",
        "",
        "# ALiBi без плотной WxW матрицы: две координаты Q/K кодируют",
        "# позицию так, что QK^T содержит c*(j-i); после scale 1/sqrt(D)",
        "# это даёт bias (c/sqrt(D))*(j-i). Работает и в train, и в KV.",
        "func alibi_q(Q, n, start, c)",
        "    let i = 0",
        "    while i < n",
        "        let Q = setat(Q, i, 0, -c * (start + i))",
        "        let Q = setat(Q, i, 1, 1)",
        "        let i = i + 1",
        "    end",
        "    return Q",
        "end",
        "",
        "func alibi_k(K, n, start, c)",
        "    let i = 0",
        "    while i < n",
        "        let K = setat(K, i, 0, 1)",
        "        let K = setat(K, i, 1, c * (start + i))",
        "        let i = i + 1",
        "    end",
        "    return K",
        "end",
        "",
        "func pos_slice(Pp, W, D)",
        "    let Pc = zeros(W, D)",
        "    let i = 0",
        "    while i < W",
        "        let j = 0",
        "        while j < D",
        "            let Pc = setat(Pc, i, j, at(Pp, i, j))",
        "            let j = j + 1",
        "        end",
        "        let i = i + 1",
        "    end",
        "    return Pc",
        "end",
    )

    b(
        "",
        'let ids_path = "kokan/ru_v02/tasks_dlg/ids.nrw"',
        'let val_path = "kokan/ru_v02/tasks_dlg/ids_val.nrw"',
        "let epochs = 20",
        'let out_dir = "kokan/weights/neiromantik-1"',
        'let load_dir = "kokan/weights/neiromantik-v0.2-ru/best"',
        "let cfg_W = 128",
        "let eta0 = 0.02",
        "let momentum = 0.9",
        "if argc() >= 1", "    let ids_path = arg(0)", "end",
        "if argc() >= 2", "    let val_path = arg(1)", "end",
        "if argc() >= 3", "    let epochs = tonum(arg(2))", "end",
        "if argc() >= 4", "    let out_dir = arg(3)", "end",
        "if argc() >= 5", "    let load_dir = arg(4)", "end",
        "if argc() >= 6", "    let cfg_W = tonum(arg(5))", "end",
        "if argc() >= 7", "    let eta0 = tonum(arg(6))", "end",
        "if argc() >= 8", "    let momentum = tonum(arg(7))", "end",
    )

    b(
        "",
        "let seed = 1337",
        'if slen(env("NEIROMANTIK_SEED")) > 0',
        "    let seed = tonum(env(\"NEIROMANTIK_SEED\"))",
        "end",
        "let lab_gpu = 0",
        'if streq(env("NEIROMANTIK_GPU_GEMM"), "1") == 1',
        "    let lab_gpu = 1",
        "end",
        "let clip = 1.0",
        'if slen(env("NEIROMANTIK_CLIP")) > 0',
        "    let clip = tonum(env(\"NEIROMANTIK_CLIP\"))",
        "end",
        "let decay = 1",
        'if slen(env("NEIROMANTIK_DECAY")) > 0',
        "    let decay = tonum(env(\"NEIROMANTIK_DECAY\"))",
        "end",
        "let wd = 0",
        'if slen(env("NEIROMANTIK_WD")) > 0',
        "    let wd = tonum(env(\"NEIROMANTIK_WD\"))",
        "end",
        "# SGD-momentum: V=m*V+eta*g, значит реальный шаг = eta/(1-m).",
        "# NEIROMANTIK_LR_EFF позволяет задавать именно реальный шаг;",
        "# без него поведение старых прогонов не меняется.",
        "let lr_eff = 0",
        'if slen(env("NEIROMANTIK_LR_EFF")) > 0',
        "    let lr_eff = tonum(env(\"NEIROMANTIK_LR_EFF\"))",
        "end",
        "if lr_eff > 0",
        "    let eta0 = lr_eff * (1 - momentum)",
        "end",
        "# Имя подстроки в списке через запятую: пусто = учатся все веса.",
        "let train_only = env(\"NEIROMANTIK_TRAIN_ONLY\")",
        "let lg = 100",
        'if slen(env("NEIROMANTIK_LOG")) > 0',
        "    let lg = tonum(env(\"NEIROMANTIK_LOG\"))",
        "end",
        "let save_every = 0",
        'if slen(env("NEIROMANTIK_SAVE_EVERY")) > 0',
        "    let save_every = tonum(env(\"NEIROMANTIK_SAVE_EVERY\"))",
        "end",
        "# best (по val_loss) или last (последняя эпоха): на маленьких",
        "# task-корпусах val рано уходит в переобучение, а exact-match gates",
        "# меряют знание обучающих пар — иногда нужны веса последней эпохи.",
        "let pick = \"best\"",
        'if streq(env("NEIROMANTIK_PICK"), "last") == 1',
        "    let pick = \"last\"",
        "end",
        "seed(seed)",
    )

    b(
        "",
        "let ids = load(ids_path)",
        "let ids_val = load(val_path)",
        "let ntext = rows(ids)",
        "let nval = rows(ids_val)",
        "let bpe_offset = 4096",
        "# id 2301 не встречается ни в одной task-паре (V=2304): паддинг",
        "# выведен из crossentropy и аккуратности, иначе ~2/3 окна — это",
        "# идеально предсказуемые пробелы и метрика врёт.",
        "let pad_id = 2301",
        "let nl_id = 10",
        'if slen(env("NEIROMANTIK_NL_ID")) > 0',
        '    let nl_id = tonum(env("NEIROMANTIK_NL_ID"))',
        "end",
        "let ans_only = 0",
        'if streq(env("NEIROMANTIK_ANSWER_ONLY"), "1") == 1',
        "    let ans_only = 1",
        "end",
        "let V = 0",
        "let ii = 0",
        "while ii < ntext",
        "    let cp = at(ids, ii, 0)",
        "    if cp - bpe_offset + 1 > V", "        let V = cp - bpe_offset + 1", "    end",
        "    let ii = ii + 1",
        "end",
        "let W = cfg_W",
        "let nwin = floor(ntext / W)",
        "let nvalwin = floor(nval / W)",
        "if matcap() < W * W",
        '    print "V5: FATAL matcap < W*W"',
        "    exit(1)",
        "end",
        "let best = 1000000000",
        "let best_epoch = 0",
        "# Возобновление: epoch=N у промежуточного чекпоинта, best_epoch=N у best.",
        "let start_epoch = 0",
        'if streq(env("NEIROMANTIK_RESUME"), "1") == 1',
        "    let mh = exec(strcat(\"test -f \", strcat(load_dir, \"/meta.txt\")))",
        "    if mh == 0",
        '        let mt = read_text(strcat(load_dir, "/meta.txt"))',
        '        let pb = strfind(mt, "\\nbest_epoch=")',
        "        if pb >= 0",
        "            let start_epoch = tonum(substr(mt, pb + 13, 16))",
        "        else",
        '            let pe = strfind(mt, "\\nepoch=")',
        "            if pe >= 0",
        "                let start_epoch = tonum(substr(mt, pe + 8, 16))",
        "            end",
        "        end",
        '        let pv = strfind(mt, "\\nval_loss=")',
        "        if pv >= 0",
        "            let best = tonum(substr(mt, pv + 11, 16))",
        "        end",
        "    end",
        "end",
        'print "V5: ids=", ntext, " val_ids=", nval, " Vmax=", V, " W=", W, " wins=", nwin, " val_wins=", nvalwin, " epochs=", epochs, " eta=", eta0, " mom=", momentum, " eff_lr=", eta0 / (1 - momentum), " lr_eff_env=", lr_eff, " resume=", start_epoch, " ans_only=", ans_only, " nl_id=", nl_id, " load=", load_dir',
    )

    # weights + optimizer state
    for w in WEIGHTS:
        b(f"let {w} = zeros(1, 1)")
    for w in WEIGHTS:
        b(f"let V{w} = zeros(1, 1)")
    for w in WEIGHTS:
        b(f"let G{w} = zeros(1, 1)")
    b(
        'print "V5: loading ", load_dir',
        "let hm = exec(strcat(\"test -f \", strcat(load_dir, \"/Wh.nrw\")))",
        "if hm != 0",
        '    print "V5: FATAL нет весов в ", load_dir',
        "    exit(1)",
        "end",
    )
    for w in WEIGHTS:
        b(f"let {w} = load(strcat(load_dir, \"/{w}.nrw\"))")
    b(
        "let D = cols(We)",
        "let Dff = cols(Wf1a)",
        "let V = rows(We)",
        "# vocab ВСЕГДА покрывает все строки We: на маленьком корпусе",
        "# укороченный vocab.txt ломал generate_v2 в первом же matmul.",
        'let vocab = ""',
        "let vi = 0",
        "while vi < V",
        "    let vocab = strcat(vocab, chr(bpe_offset + vi))",
        "    let vi = vi + 1",
        "end",
    )
    for w in WEIGHTS:
        b(f"let V{w} = scalem({w}, 0)")
    b(
        "let hv = exec(strcat(\"test -f \", strcat(load_dir, \"/VWe.nrw\")))",
        "if hv == 0",
    )
    for w in WEIGHTS:
        b(f"    let V{w} = load(strcat(load_dir, \"/V{w}.nrw\"))")
    b("end")
    for w in WEIGHTS:
        b(f"let G{w} = scalem({w}, 0)")
    b(
        "let alibi = 0.002",
        'if slen(env("NEIROMANTIK_ALIBI")) > 0',
        '    let alibi = tonum(env("NEIROMANTIK_ALIBI"))',
        "end",
        "# v5: Pp больше не нужна; ALiBi кодируется в Q/K, нужен только causal.",
        "let alibi_c = alibi * sqrt(D)",
        "let Cmask = causal_mask(W)",
        "let cmap = cmap_from_vocab(vocab)",
        "let sc = 1 / sqrt(D)",
        "let t0 = time()",
        "exec(strcat(\"mkdir -p \", out_dir))",
    )
    for w in WEIGHTS:
        b(f"let b{w} = {w}")
    # momentum-буферы best-эпохи: без них resume из best стартует с чужим
    # состоянием оптимизатора (ровно так сгорел task2 при eta=0.05).
    for w in WEIGHTS:
        b(f"let bV{w} = V{w}")

    # ---- training loop ----
    b(
        "",
        "let t = start_epoch",
        "while t < epochs",
        "    let eta = eta0 * pow(decay, t)",
        "    let wi = 0",
        "    let loss_sum = 0",
        "    let correct_sum = 0",
        "    let total_sum = 0",
        "    while wi < nwin",
        "        let st = wi * W",
        "        tape_start()",
        "        gc()",
        "        let X = zeros(W, V)",
        "        let Y = zeros(W, V)",
        "        let M = zeros(W, 1)",
        "        let seen_nl = 0",
        "        let ti = 0",
        "        while ti < W",
        "            let vc = at(cmap, at(ids, st + ti, 0), 0)",
        "            let X = setat(X, ti, vc, 1)",
        "            let nx = st + ti + 1",
        "            if nx >= ntext", "                let nx = ntext - 1", "            end",
        "            let rawn = at(ids, nx, 0) - bpe_offset",
        "            if rawn == nl_id",
        "                if seen_nl == 0", "                    let seen_nl = 1", "                end",
        "            end",
        "            if rawn != pad_id",
        "                let nc = at(cmap, at(ids, nx, 0), 0)",
        "                let Y = setat(Y, ti, nc, 1)",
        "                if ans_only == 0", "                    let M = setat(M, ti, 0, 1)", "                end",
        "                if ans_only == 1",
        "                    if seen_nl == 1", "                        let M = setat(M, ti, 0, 1)", "                    end",
        "                end",
        "            end",
        "            let ti = ti + 1",
        "        end",
        "        let E = lab_mm(X, We, lab_gpu)",
        "        let H = E",
    )
    for l in range(1, LAYERS + 1):
        b(
            f"        let Q = lab_mm(H, Wq_{l}, lab_gpu)",
            f"        let K = lab_mm(H, Wk_{l}, lab_gpu)",
            "        let Q = alibi_q(Q, W, 0, alibi_c)",
            "        let K = alibi_k(K, W, 0, alibi_c)",
            f"        let Vv = lab_mm(H, Wv_{l}, lab_gpu)",
            "        let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)",
            "        let A = softmax(addm(S, Cmask))",
            "        let C = lab_mm(A, Vv, lab_gpu)",
            f"        let H = addm(H, lab_mm(C, Wo_{l}, lab_gpu))",
            f"        let F = lab_mm(relu(lab_mm(H, Wf{l}a, lab_gpu)), Wf{l}b, lab_gpu)",
            "        let H = addm(H, F)",
        )
    b(
        "        let Z = lab_mm(H, Wh, lab_gpu)",
        "        let Pr = softmax(Z)",
        "        let closs = masked_crossentropy(Pr, Y, M)",
        "        backward(closs, ones(1, 1))",
        "        let loss_sum = loss_sum + at(closs, 0, 0)",
    )
    for w in WEIGHTS:
        b(f"        let G{w} = grad_of({w})")
    # Линейный/imprint-режим: обнуляем градиенты вне whitelist до клипа,
    # чтобы и норма градиента, и шаг считались только по trainable-весам.
    b("        if slen(train_only) > 0")
    for w in WEIGHTS:
        b(
            f'            if strfind(train_only, "{w}") < 0',
            f"                let G{w} = scalem(G{w}, 0)",
            "            end",
        )
    b("        end")
    b(
        "        let ti = 0",
        "        while ti < W",
        "            let pred = argmaxrow(Pr, ti)",
        "            let nx = st + ti + 1",
        "            if nx >= ntext", "                let nx = ntext - 1", "            end",
        "            let rawn = at(ids, nx, 0) - bpe_offset",
        "            if rawn != pad_id",
        "                let want = at(cmap, at(ids, nx, 0), 0)",
        "                if pred == want", "                    let correct_sum = correct_sum + 1", "                end",
        "                let total_sum = total_sum + 1",
        "            end",
        "            let ti = ti + 1",
        "        end",
        # clip
        "        let g2 = 0",
    )
    for w in WEIGHTS:
        b(f"        let g2 = g2 + at(sum(sum(mulm(G{w}, G{w}), 1), 0), 0, 0)")
    b(
        "        let gn = sqrt(g2)",
        "        let gscale = 1",
        "        if gn > clip", "            let gscale = clip / gn", "        end",
    )
    for w in WEIGHTS:
        b(
            f"        let V{w} = addm(scalem(V{w}, momentum), scalem(G{w}, eta * gscale))",
            f"        let {w} = subm({w}, V{w})",
        )
    b(
        "        let wi = wi + 1",
        "        if wi % lg == 0",
        '            print "V5 progress epoch=", t, " win=", wi, "/", nwin, " loss=", loss_sum / wi, " elapsed=", time() - t0',
        "        end",
        "    end",
    )

    # AdamW fallback is simplified: SGD path is the tested one; keep flag
    # documented but use plain momentum scaling there too.
    b(
        "    tape_stop()",
        "    let v_loss_sum = 0",
        "    let v_correct_sum = 0",
        "    let v_total_sum = 0",
        "    let vwi = 0",
        "    while vwi < nvalwin",
        "        let st = vwi * W",
        "        gc()",
        "        let X = zeros(W, V)",
        "        let Y = zeros(W, V)",
        "        let M = zeros(W, 1)",
        "        let ti = 0",
        "        while ti < W",
        "            let vc = at(cmap, at(ids_val, st + ti, 0), 0)",
        "            let X = setat(X, ti, vc, 1)",
        "            let nx = st + ti + 1",
        "            if nx >= nval", "                let nx = nval - 1", "            end",
        "            let rawn = at(ids_val, nx, 0) - bpe_offset",
        "            if rawn != pad_id",
        "                let nc = at(cmap, at(ids_val, nx, 0), 0)",
        "                let Y = setat(Y, ti, nc, 1)",
        "                let M = setat(M, ti, 0, 1)",
        "            end",
        "            let ti = ti + 1",
        "        end",
        "        let E = lab_mm(X, We, lab_gpu)",
        "        let H = E",
    )
    for l in range(1, LAYERS + 1):
        b(
            f"        let Q = lab_mm(H, Wq_{l}, lab_gpu)",
            f"        let K = lab_mm(H, Wk_{l}, lab_gpu)",
            "        let Q = alibi_q(Q, W, 0, alibi_c)",
            "        let K = alibi_k(K, W, 0, alibi_c)",
            f"        let Vv = lab_mm(H, Wv_{l}, lab_gpu)",
            "        let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)",
            "        let A = softmax(addm(S, Cmask))",
            "        let C = lab_mm(A, Vv, lab_gpu)",
            f"        let H = addm(H, lab_mm(C, Wo_{l}, lab_gpu))",
            f"        let F = lab_mm(relu(lab_mm(H, Wf{l}a, lab_gpu)), Wf{l}b, lab_gpu)",
            "        let H = addm(H, F)",
        )
    b(
        "        let Z = lab_mm(H, Wh, lab_gpu)",
        "        let Pr = softmax(Z)",
        "        let closs = masked_crossentropy(Pr, Y, M)",
        "        let v_loss_sum = v_loss_sum + at(closs, 0, 0)",
        "        let ti = 0",
        "        while ti < W",
        "            let pred = argmaxrow(Pr, ti)",
        "            let nx = st + ti + 1",
        "            if nx >= nval", "                let nx = nval - 1", "            end",
        "            let rawn = at(ids_val, nx, 0) - bpe_offset",
        "            if rawn != pad_id",
        "                let want = at(cmap, at(ids_val, nx, 0), 0)",
        "                if pred == want", "                    let v_correct_sum = v_correct_sum + 1", "                end",
        "                let v_total_sum = v_total_sum + 1",
        "            end",
        "            let ti = ti + 1",
        "        end",
        "        let vwi = vwi + 1",
        "    end",
        "    let loss_v = loss_sum / nwin",
        "    let acc = correct_sum / total_sum",
        "    let val_loss = v_loss_sum / nvalwin",
        "    let val_acc = v_correct_sum / v_total_sum",
        '    print "V5 epoch=", t + 1, " loss=", loss_v, " val_loss=", val_loss, " acc=", acc, " val_acc=", val_acc, " ppl=", exp(val_loss), " elapsed=", time() - t0',
        "    if save_every > 0",
        "        if floor((t + 1) / save_every) * save_every == t + 1",
        '            let cdir = strcat(out_dir, strcat("/epoch_", itos(t + 1)))',
        '            exec(strcat("mkdir -p ", cdir))',
    )
    for w in WEIGHTS:
        b(
            f'            let tmp = strcat(cdir, "/{w}.nrw.tmp")',
            f"            save({w}, tmp)",
            f'            let dst = strcat(cdir, "/{w}.nrw")',
            '            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))',
        )
    for w in WEIGHTS:
        b(
            f'            let tmp = strcat(cdir, "/V{w}.nrw.tmp")',
            f"            save(V{w}, tmp)",
            f'            let dst = strcat(cdir, "/V{w}.nrw")',
            '            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))',
        )
    b(
        '            let vt = strcat(cdir, "/vocab.txt.tmp")',
        "            write_text(vt, vocab)",
        '            let vd = strcat(cdir, "/vocab.txt")',
        '            exec(strcat("mv ", strcat(strcat(vt, " "), vd)))',
        '            let mt = strcat(cdir, "/meta.txt.tmp")',
        '            let cmeta = "name=neiromantik-1\\narch=4block-ffn\\ntok=bpe-ids\\n"',
        '            let cmeta = strcat(cmeta, "epoch=")',
        "            let cmeta = strcat(cmeta, itos(t + 1))",
        '            let cmeta = strcat(cmeta, "\\n")',
        "            write_text(mt, cmeta)",
        '            let md = strcat(cdir, "/meta.txt")',
        '            exec(strcat("mv ", strcat(strcat(mt, " "), md)))',
        '            print "V5 checkpoint -> ", cdir',
        "        end",
        "    end",
        "    if val_loss < best",
        "        let best = val_loss",
        "        let best_epoch = t + 1",
    )
    for w in WEIGHTS:
        b(f"        let b{w} = {w}")
    for w in WEIGHTS:
        b(f"        let bV{w} = V{w}")
    # v0.7.0.2: немедленный atomарный сброс best на диск. Иначе best
    # существует только в памяти до конца прогона: при росте val_loss
    # (катастрофическое забывание) или рестарте ранний минимум теряется.
    b(
        '        let bdir = strcat(out_dir, "/best")',
        '        exec(strcat("mkdir -p ", bdir))',
    )
    for w in WEIGHTS:
        b(
            f'        let btmp = strcat(bdir, "/{w}.nrw.tmp")',
            f"        save(b{w}, btmp)",
            f'        let bdst = strcat(bdir, "/{w}.nrw")',
            '        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))',
        )
    for w in WEIGHTS:
        b(
            f'        let btmp = strcat(bdir, "/V{w}.nrw.tmp")',
            f"        save(bV{w}, btmp)",
            f'        let bdst = strcat(bdir, "/V{w}.nrw")',
            '        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))',
        )
    b(
        '        let bmeta = "name=neiromantik-1\\narch=4block-ffn\\ntok=bpe-ids\\n"',
        '        let bmeta = strcat(bmeta, "\\nbest_epoch=")',
        "        let bmeta = strcat(bmeta, itos(t + 1))",
        '        let bmeta = strcat(bmeta, "\\nepoch=")',
        "        let bmeta = strcat(bmeta, itos(t + 1))",
        '        let bmeta = strcat(bmeta, "\\nval_loss=")',
        "        let bmeta = strcat(bmeta, tostr(val_loss))",
        '        let bmeta = strcat(bmeta, "\\npick=best\\n")',
        '        let bvt = strcat(bdir, "/vocab.txt.tmp")',
        "        write_text(bvt, vocab)",
        '        let bvd = strcat(bdir, "/vocab.txt")',
        '        exec(strcat("mv ", strcat(strcat(bvt, " "), bvd)))',
        '        let bmt = strcat(bdir, "/meta.txt.tmp")',
        "        write_text(bmt, bmeta)",
        '        let bmd = strcat(bdir, "/meta.txt")',
        '        exec(strcat("mv ", strcat(strcat(bmt, " "), bmd)))',
        '        print "V5 best -> ", bdir, " epoch=", t + 1, " val_loss=", val_loss',
    )
    b("    end", "    let t = t + 1", "end")

    # ---- save best (или last) ----
    b("")
    b(
        'if streq(pick, "last") == 1',
        "    let best = val_loss",
        "    let best_epoch = epochs",
    )
    for w in WEIGHTS:
        b(f"    let b{w} = {w}")
    for w in WEIGHTS:
        b(f"    let bV{w} = V{w}")
    b("end")
    b(
        'print "RESULT v5 loss=", loss_v, " val_loss=", best, " ppl=", exp(best), " epoch=", best_epoch, " elapsed=", time() - t0, " wins=", nwin, " val_wins=", nvalwin',
        'let bdir = strcat(out_dir, "/best")',
        'exec(strcat("mkdir -p ", bdir))',
    )
    for w in WEIGHTS:
        b(
            f"let tmp = strcat(bdir, \"/{w}.nrw.tmp\")",
            f"save(b{w}, tmp)",
            f'let dst = strcat(bdir, "/{w}.nrw")',
            'exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))',
        )
    for w in WEIGHTS:
        b(
            f"let tmp = strcat(bdir, \"/V{w}.nrw.tmp\")",
            f"save(bV{w}, tmp)",
            f'let dst = strcat(bdir, "/V{w}.nrw")',
            'exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))',
        )
    b(
        'let meta = "name=neiromantik-1\\narch=4block-ffn\\ntok=bpe-ids\\nbased_on=neiromantik-v0.2-ru\\n"',
    )
    for key, val in [
        ("W", "itos(W)"), ("T_gen", "itos(rows(bPp))"), ("V", "itos(V)"),
        ("D", "itos(D)"), ("Dff", "itos(Dff)"), ("epochs", "itos(epochs)"),
        ("best_epoch", "itos(best_epoch)"), ("pick", "pick"), ("val_loss", "tostr(best)"),
        ("ppl", "tostr(exp(best))"), ("eta", "tostr(eta0)"),
        ("eff_lr", "tostr(eta0 / (1 - momentum))"),
        ("lr_eff_env", "tostr(lr_eff)"),
        ("train_only", "train_only"), ("resume", "itos(start_epoch)"),
        ("momentum", "tostr(momentum)"), ("decay", "tostr(decay)"), ("seed", "itos(seed)"),
        ("train_windows", "itos(nwin)"), ("val_windows", "itos(nvalwin)"),
        ("ids", "ids_path"), ("load_dir", "load_dir"),
    ]:
        b(
            f'let meta = strcat(meta, "\\n{key}=")',
            f"let meta = strcat(meta, {val})",
        )
    b(
        'let meta = strcat(meta, "\\n")',
        'let vt = strcat(bdir, "/vocab.txt.tmp")',
        "write_text(vt, vocab)",
        'let vd = strcat(bdir, "/vocab.txt")',
        'exec(strcat("mv ", strcat(strcat(vt, " "), vd)))',
        'let mt = strcat(bdir, "/meta.txt.tmp")',
        "write_text(mt, meta)",
        'let md = strcat(bdir, "/meta.txt")',
        'exec(strcat("mv ", strcat(strcat(mt, " "), md)))',
        'print "V5 saved -> ", bdir',
    )
    return "".join(o)


def main() -> int:
    target = ROOT / "models/neiromantik/train_v5.nr"
    text = train_script()
    if "--check" in sys.argv:
        if not target.exists() or target.read_text(encoding="utf-8") != text:
            print(f"ARCH V5 CHECK FAIL: {target.relative_to(ROOT)} устарел")
            return 1
        print(f"ARCH V5 CHECK OK ({len(WEIGHTS)} matrices)")
        return 0
    target.write_text(text, encoding="utf-8")
    print(f"generated {target.relative_to(ROOT)} ({len(WEIGHTS)} matrices)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
