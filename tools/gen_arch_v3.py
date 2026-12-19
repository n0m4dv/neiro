#!/usr/bin/env python3
"""Генератор v0.2-ru: train_v3.nr — chunked long-window обучение на neiro.

Почему не train_v2.nr напрямую:
  плотная attention-матрица при T=61440 — 3.78e9 элементов (30 ГБ f64),
  упирается в MAXMATELEM (поднят до 2^32) и в 57.9 ГБ RAM. train_v3.nr
  держит T как ОКНО ДАННЫХ/ШАГА ОПТИМИЗАТОРА, а внимание считает чанками
  W×W; градиенты всех чанков накапливаются, optimizer-step делается один
  на окно. Рецептивное поле attention = W, а не T — это явно фиксируется
  в meta.txt и документации, чтобы не выдавать блок-локальный режим за
  полный 61k-context.

Usage:
  python3 tools/gen_arch_v3.py            # записать models/neiromantik/train_v3.nr
  python3 tools/gen_arch_v3.py --check    # проверить, что файл актуален
  python3 tools/gen_arch_v3.py --t245760 --out models/neiromantik/train_v3t.nr
  python3 tools/gen_arch_v3.py --t245760 --shard --out models/neiromantik/train_v3ts.nr
"""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAYERS = 4
WQ = [f"Wq_{l}" for l in range(1, LAYERS + 1)]
WK = [f"Wk_{l}" for l in range(1, LAYERS + 1)]
WV = [f"Wv_{l}" for l in range(1, LAYERS + 1)]
WO = [f"Wo_{l}" for l in range(1, LAYERS + 1)]
WF_A = [f"Wf{l}a" for l in range(1, LAYERS + 1)]
WF_B = [f"Wf{l}b" for l in range(1, LAYERS + 1)]
WEIGHTS = ["We", "Pp"] + WQ + WK + WV + WO + WF_A + WF_B + ["Wh"]


def lines(*parts: str) -> str:
    return "\n".join(parts) + "\n"


def train_script(fixed_vocab: bool = False) -> str:
    """fixed_vocab=True — добавлять env-оверрайд NEIROMANTIK_V (для book-stream:
    кусок книги может не содержать все BPE-ID, а resume шага требует V=2304)."""
    o: list[str] = []

    def e(s: str) -> None:
        o.append(s if s.endswith("\n") else s + "\n")

    def a(s: str) -> None:
        e(s)

    def b(*parts: str) -> None:
        e("\n".join(parts))

    e(lines(
        "# models/neiromantik/train_v3.nr — СГЕНЕРИРОВАНО tools/gen_arch_v3.py.",
        "# Линия neiromantik-v0.2-ru: обучение с нуля на русском, chunked window.",
        "# T — окно данных и один optimizer-step; W — ширина attention-чанка.",
        "# Внимание локально внутри чанка (рецептивное поле W), градиенты",
        "# накапливаются по всем чанкам окна. Полный T-контекст НЕ заявлен.",
        "#",
        "# Usage: ni models/neiromantik/train_v3.nr [ids.nrw] [epochs] [out_dir]",
        "#        [fresh|resume|best] [D] [Dff] [T] [eta0] [momentum] [W]",
        "# Env: NEIROMANTIK_OPT=adamw, NEIROMANTIK_SCHED=cosine,",
        "#      NEIROMANTIK_WARMUP, WD, CLIP, SEED, LS, METRIC_RESET, PROF,",
        "#      NEIROMANTIK_GPU_GEMM=1 — это тот же gpu-мост, что и в v2.",
    ))

    # --- функции (те же, что в v2; скопированы для независимости генератора) ---
    e(lines(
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
        "func lab_cos(x)",
        "    let pi = 3.141592653589793",
        "    let y = x",
        "    while y > pi",
        "        let y = y - 2 * pi",
        "    end",
        "    while y < -pi",
        "        let y = y + 2 * pi",
        "    end",
        "    let t = y * y",
        "    let term = 1",
        "    let s = 1",
        "    let k = 1",
        "    while k <= 6",
        "        let term = -term * t / ((2 * k - 1) * (2 * k))",
        "        let s = s + term",
        "        let k = k + 1",
        "    end",
        "    return s",
        "end",
        "",
        "func lab_adam_delta(m, v, W, bc1, bc2, wd, eps)",
        "    let R = zeros(rows(W), cols(W))",
        "    let i = 0",
        "    while i < rows(W)",
        "        let j = 0",
        "        while j < cols(W)",
        "            let mh = at(m, i, j) * bc1",
        "            let vh = at(v, i, j) * bc2",
        "            let d = sqrt(vh) + eps",
        "            let r = mh / d + wd * at(W, i, j)",
        "            let R = setat(R, i, j, r)",
        "            let j = j + 1",
        "        end",
        "        let i = i + 1",
        "    end",
        "    return R",
        "end",
        "",
        "func causal_mask(S, W)",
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
        "func lab_mm(a, b, gpu)",
        "    if gpu == 1",
        "        return gpumatmul(a, b)",
        "    end",
        "    return matmul(a, b)",
        "end",
    ))

    # --- CLI / env ---
    e(lines(
        "",
        "let ids_path = \"kokan/ru_v02/ids/ids.nrw\"",
        "let max_epoch = 2",
        "let out_dir = \"kokan/weights/neiromantik-v0.2-ru\"",
        "let load_dir = out_dir",
        "let resume = 0",
        "let cfg_D = 256",
        "let cfg_Dff = 512",
        "let cfg_T = 61440",
        "let cfg_W = 4096",
        "let cfg_accum = 3",
        "let cfg_eta0 = 0.0003",
        "let cfg_momentum = 0.9",
        "if argc() >= 1", "    let ids_path = arg(0)", "end",
        "if argc() >= 2", "    let max_epoch = tonum(arg(1))", "end",
        "if argc() >= 3", "    let out_dir = arg(2)", "end",
        "if argc() >= 4",
        "    if streq(arg(3), \"resume\") == 1", "        let resume = 1", "    end",
        "    if streq(arg(3), \"1\") == 1", "        let resume = 1", "    end",
        "    if streq(arg(3), \"best\") == 1",
        "        let resume = 1",
        "        let load_dir = strcat(out_dir, \"/best\")",
        "    end",
        "end",
        "if argc() >= 5",
        "    let cfg_D = tonum(arg(4))",
        "    if cfg_D < 8", "        let cfg_D = 8", "    end",
        "end",
        "if argc() >= 6",
        "    let cfg_Dff = tonum(arg(5))",
        "    if cfg_Dff < 8", "        let cfg_Dff = 8", "    end",
        "end",
        "if argc() >= 7",
        "    let cfg_T = tonum(arg(6))",
        "    if cfg_T < 8", "        let cfg_T = 8", "    end",
        "end",
        "if argc() >= 8",
        "    let cfg_eta0 = tonum(arg(7))",
        "    if cfg_eta0 <= 0", "        let cfg_eta0 = 0.0003", "    end",
        "end",
        "if argc() >= 9",
        "    let cfg_momentum = tonum(arg(8))",
        "    if cfg_momentum < 0", "        let cfg_momentum = 0.9", "    end",
        "end",
        "if argc() >= 10",
        "    let cfg_W = tonum(arg(9))",
        "    if cfg_W < 8", "        let cfg_W = 8", "    end",
        "end",
        "if argc() >= 11",
        "    let cfg_accum = tonum(arg(10))",
        "    if cfg_accum < 1", "        let cfg_accum = 1", "    end",
        "end",
    ))

    e(lines(
        "let lab_seed = 1337",
        "if slen(env(\"NEIROMANTIK_SEED\")) > 0",
        "    let lab_seed = tonum(env(\"NEIROMANTIK_SEED\"))",
        "end",
        "let lab_adamw = 0",
        "if streq(env(\"NEIROMANTIK_OPT\"), \"adamw\") == 1", "    let lab_adamw = 1", "end",
        "let lab_cos = 0",
        "if streq(env(\"NEIROMANTIK_SCHED\"), \"cosine\") == 1", "    let lab_cos = 1", "end",
        "let lab_warm = 1",
        "if slen(env(\"NEIROMANTIK_WARMUP\")) > 0",
        "    let lab_warm = tonum(env(\"NEIROMANTIK_WARMUP\"))",
        "    if lab_warm < 0", "        let lab_warm = 0", "    end",
        "end",
        "let lab_gpu = 0",
        "if streq(env(\"NEIROMANTIK_GPU_GEMM\"), \"1\") == 1", "    let lab_gpu = 1", "end",
        "let prof = 0",
        "if streq(env(\"NEIROMANTIK_PROF\"), \"1\") == 1", "    let prof = 1", "end",
        "let metric_reset = 0",
        "if streq(env(\"NEIROMANTIK_METRIC_RESET\"), \"1\") == 1", "    let metric_reset = 1", "end",
        "let cfg_clip = 1.0",
        "if slen(env(\"NEIROMANTIK_CLIP\")) > 0", "    let cfg_clip = tonum(env(\"NEIROMANTIK_CLIP\"))", "end",
        "let cfg_wd = 0",
        "if slen(env(\"NEIROMANTIK_WD\")) > 0", "    let cfg_wd = tonum(env(\"NEIROMANTIK_WD\"))", "end",
        "let beta1 = 0.9",
        "let beta2 = 0.999",
        "let adam_eps = 0.000001",
        "let opt_step = 0",
    ))

    # --- ids / vocab / T / W ---
    e(lines(
        "",
        "let ids = load(ids_path)",
        "let ntext = rows(ids)",
        "let bpe_offset = 4096",
        "let V = 0",
        "let ii = 0",
        "while ii < ntext",
        "    let cp = at(ids, ii, 0)",
        "    if cp - bpe_offset + 1 > V", "        let V = cp - bpe_offset + 1", "    end",
        "    let ii = ii + 1",
        "end",
    ))
    if fixed_vocab:
        e(lines(
            "if slen(env(\"NEIROMANTIK_V\")) > 0",
            "    let V = tonum(env(\"NEIROMANTIK_V\"))",
            "end",
        ))
    e(lines(
        "let vocab = \"\"",
        "let vi = 0",
        "while vi < V",
        "    let vocab = strcat(vocab, chr(bpe_offset + vi))",
        "    let vi = vi + 1",
        "end",
        "print \"V3: ids=\", ntext, \" V=\", V, \" BPE_OFFSET=\", bpe_offset",
        "let T = cfg_T",
        "if T > ntext - 1", "    let T = ntext - 1", "end",
        "if T < 2", "    let T = 2", "end",
        "let W = cfg_W",
        "if W > T", "    let W = T", "end",
        "if W < 2", "    let W = 2", "end",
        "let nchunks = floor(T / W)",
        "if nchunks < 1", "    let nchunks = 1", "end",
        "let W = floor(T / nchunks)",
        "let D = cfg_D",
        "let Dff = cfg_Dff",
        "let eta0 = cfg_eta0",
        "let momentum = cfg_momentum",
        "let grad_clip = cfg_clip",
        "let wd = cfg_wd",
        "if matcap() < W * W",
        "    print \"V3: FATAL matcap < W*W\"",
        "    exit(1)",
        "end",
    ))

    # --- weights ---
    e("\n# --- веса, оптимизатор и накопители градиентов ---")
    for w in WEIGHTS:
        e(f"let {w} = zeros(1, 1)")
    for w in WEIGHTS:
        e(f"let V{w} = zeros(1, 1)")
    for w in WEIGHTS:
        e(f"let S{w} = zeros(1, 1)")
    for w in WEIGHTS:
        e(f"let G{w} = zeros(1, 1)")
    e(lines(
        "let can_resume = 0",
        "if resume == 1",
        "    let h = exec(strcat(\"test -f \", strcat(load_dir, \"/Wh.nrw\")))",
        "    if h == 0", "        let can_resume = 1", "    end",
        "end",
        "if can_resume == 1",
        "    print \"V3: resuming from \", load_dir",
    ))
    for w in WEIGHTS:
        e(f"    let {w} = load(strcat(load_dir, \"/{w}.nrw\"))")
    e(lines(
        "    let V = rows(We)",
        "    let D = cols(We)",
        "    let Dff = cols(Wf1a)",
        "    if rows(Pp) != W",
        "        print \"V3: WARNING Pp rows=\", rows(Pp), \" != W=\", W",
        "    end",
        "    let html = exec(strcat(\"test -f \", strcat(load_dir, \"/VWe.nrw\")))",
        "    if html == 0",
    ))
    for w in WEIGHTS:
        e(f"        let V{w} = load(strcat(load_dir, \"/V{w}.nrw\"))")
    e("    end")
    e("    let hsm = exec(strcat(\"test -f \", strcat(load_dir, \"/SWe.nrw\")))")
    e("    if hsm == 0")
    for w in WEIGHTS:
        e(f"        let S{w} = load(strcat(load_dir, \"/S{w}.nrw\"))")
    e(lines(
        "    end",
        "    let hm = exec(strcat(\"test -f \", strcat(load_dir, \"/meta.txt\")))",
        "    if hm == 0",
        "        let mt = read_text(strcat(load_dir, \"/meta.txt\"))",
        "        let po = strfind(mt, \"opt_step=\")",
        "        if po >= 0", "            let opt_step = tonum(substr(mt, po + 9, 16))", "        end",
        "    end",
        "else",
        "    seed(lab_seed)",
        "    let We = random(V, D, 0.02)",
        "    let Pp = random(W, D, 0.02)",
    ))
    for l in range(1, LAYERS + 1):
        e(lines(
            f"    let Wq_{l} = random(D, D, 0.02)",
            f"    let Wk_{l} = random(D, D, 0.02)",
            f"    let Wv_{l} = random(D, D, 0.02)",
            f"    let Wo_{l} = random(D, D, 0.02)",
            f"    let Wf{l}a = random(D, Dff, 0.02)",
            f"    let Wf{l}b = random(Dff, D, 0.02)",
        ))
    e("    let Wh = random(D, V, 0.02)")
    for w in WEIGHTS:
        e(f"    let V{w} = scalem({w}, 0)")
        e(f"    let S{w} = scalem({w}, 0)")
    e("end")
    for w in WEIGHTS:
        e(f"let G{w} = scalem({w}, 0)")
    e(lines(
        "print \"V3: D=\", D, \" Dff=\", Dff, \" T=\", T, \" W=\", W, \" chunks=\", nchunks, \" V=\", V, \" layers=\", 4, \" adamw=\", lab_adamw, \" cosine=\", lab_cos, \" gpu=\", lab_gpu, \" seed=\", lab_seed",
    ))

    # --- окна и маска ---
    e(lines(
        "",
        "let stride = T",
        "let sc = 1 / sqrt(D)",
        "let Cmask = zeros(W, W)",
        "let mi = 0",
        "while mi < W",
        "    let mj = mi + 1",
        "    while mj < W",
        "        let Cmask = setat(Cmask, mi, mj, -1000000000)",
        "        let mj = mj + 1",
        "    end",
        "    let mi = mi + 1",
        "end",
        "let win_total = 0",
        "let wstart = 0",
        "while wstart + T < ntext",
        "    let win_total = win_total + 1",
        "    let wstart = wstart + stride",
        "end",
        "let val_wins = 0",
        "if win_total > 1",
        "    let val_wins = floor(win_total / 10)",
        "    if val_wins < 1", "        let val_wins = 1", "    end",
        "end",
        "let train_wins = win_total - val_wins",
        "if train_wins < 1",
        "    let train_wins = win_total",
        "    let val_wins = 0",
        "end",
        "print \"V3: windows=\", win_total, \" train=\", train_wins, \" val=\", val_wins",
        "let cmap = cmap_from_vocab(vocab)",
    ))

    # --- best copies / epoch vars ---
    e("")
    for w in WEIGHTS:
        e(f"let b{w} = {w}")
    e(lines(
        "let epoch = 0",
        "let t0 = time()",
        "let best_seen = 1000000000",
        "let best_epoch = 0",
        "let best_loss_v = 0",
        "let best_acc = 0",
        "let best_val_acc = 0",
        "let loss_v = 1",
        "let val_loss = 1",
        "let acc = 0",
        "let val_acc = 0",
        "let lr_last = eta0",
        "exec(strcat(\"mkdir -p \", out_dir))",
        "let hpath = strcat(out_dir, \"/history.txt\")",
        "let bdir = strcat(out_dir, \"/best\")",
        "let mpath = strcat(out_dir, \"/metric.txt\")",
        "let prev = 1000000000",
        "if exec(strcat(\"test -f \", mpath)) == 0",
        "    let prev = tonum(read_text(mpath))",
        "    if metric_reset == 1",
        "        print \"V3: metric reset from \", prev",
        "        let prev = 1000000000",
        "    end",
        "end",
    ))

    # --- training loop: window -> chunks -> grad accum -> step every accum chunks ---
    b('', 'let accum = cfg_accum', 'if accum > nchunks', '    let accum = nchunks', 'end', 'if accum < 1', '    let accum = 1', 'end', 'print "V3: accum_chunks=", accum, " steps_per_window=", floor((nchunks + accum - 1) / accum)', '', 'while epoch < max_epoch', '    let start = 0', '    let wi = 0', '    let pwin = 0', '    let loss_sum = 0', '    let correct_sum = 0', '    let total_sum = 0', '    while wi < train_wins', '        let chk = 0', '        let accn = 0', '        while chk < nchunks', '            if accn == 0', '                let win_loss = 0')
    a('                let GWe = scalem(GWe, 0)')
    a('                let GPp = scalem(GPp, 0)')
    a('                let GWq_1 = scalem(GWq_1, 0)')
    a('                let GWq_2 = scalem(GWq_2, 0)')
    a('                let GWq_3 = scalem(GWq_3, 0)')
    a('                let GWq_4 = scalem(GWq_4, 0)')
    a('                let GWk_1 = scalem(GWk_1, 0)')
    a('                let GWk_2 = scalem(GWk_2, 0)')
    a('                let GWk_3 = scalem(GWk_3, 0)')
    a('                let GWk_4 = scalem(GWk_4, 0)')
    a('                let GWv_1 = scalem(GWv_1, 0)')
    a('                let GWv_2 = scalem(GWv_2, 0)')
    a('                let GWv_3 = scalem(GWv_3, 0)')
    a('                let GWv_4 = scalem(GWv_4, 0)')
    a('                let GWo_1 = scalem(GWo_1, 0)')
    a('                let GWo_2 = scalem(GWo_2, 0)')
    a('                let GWo_3 = scalem(GWo_3, 0)')
    a('                let GWo_4 = scalem(GWo_4, 0)')
    a('                let GWf1a = scalem(GWf1a, 0)')
    a('                let GWf2a = scalem(GWf2a, 0)')
    a('                let GWf3a = scalem(GWf3a, 0)')
    a('                let GWf4a = scalem(GWf4a, 0)')
    a('                let GWf1b = scalem(GWf1b, 0)')
    a('                let GWf2b = scalem(GWf2b, 0)')
    a('                let GWf3b = scalem(GWf3b, 0)')
    a('                let GWf4b = scalem(GWf4b, 0)')
    a('                let GWh = scalem(GWh, 0)')
    b('            end', '            let cstart = start + chk * W', '            tape_start()', '            gc()', '            let X = zeros(W, V)', '            let Y = zeros(W, V)', '            let ti = 0', '            while ti < W', '                let vc = at(cmap, at(ids, cstart + ti, 0), 0)', '                let nc = at(cmap, at(ids, cstart + ti + 1, 0), 0)', '                let X = setat(X, ti, vc, 1)', '                let Y = setat(Y, ti, nc, 1)', '                let ti = ti + 1', '            end', '            let E = addm(lab_mm(X, We, lab_gpu), Pp)')
    b('            let Q = lab_mm(E, Wq_1, lab_gpu)', '            let K = lab_mm(E, Wk_1, lab_gpu)', '            let Vv = lab_mm(E, Wv_1, lab_gpu)', '            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)', '            let A = softmax(addm(S, Cmask))', '            let C = lab_mm(A, Vv, lab_gpu)', '            let H = addm(E, lab_mm(C, Wo_1, lab_gpu))', '            let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu)), Wf1b, lab_gpu)', '            let H = addm(H, F)', '            # блок 1 закончен')
    b('            let Q = lab_mm(E, Wq_2, lab_gpu)', '            let K = lab_mm(E, Wk_2, lab_gpu)', '            let Vv = lab_mm(E, Wv_2, lab_gpu)', '            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)', '            let A = softmax(addm(S, Cmask))', '            let C = lab_mm(A, Vv, lab_gpu)', '            let H = addm(E, lab_mm(C, Wo_2, lab_gpu))', '            let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu)), Wf2b, lab_gpu)', '            let H = addm(H, F)', '            # блок 2 закончен')
    b('            let Q = lab_mm(E, Wq_3, lab_gpu)', '            let K = lab_mm(E, Wk_3, lab_gpu)', '            let Vv = lab_mm(E, Wv_3, lab_gpu)', '            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)', '            let A = softmax(addm(S, Cmask))', '            let C = lab_mm(A, Vv, lab_gpu)', '            let H = addm(E, lab_mm(C, Wo_3, lab_gpu))', '            let F = lab_mm(relu(lab_mm(H, Wf3a, lab_gpu)), Wf3b, lab_gpu)', '            let H = addm(H, F)', '            # блок 3 закончен')
    b('            let Q = lab_mm(E, Wq_4, lab_gpu)', '            let K = lab_mm(E, Wk_4, lab_gpu)', '            let Vv = lab_mm(E, Wv_4, lab_gpu)', '            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)', '            let A = softmax(addm(S, Cmask))', '            let C = lab_mm(A, Vv, lab_gpu)', '            let H = addm(E, lab_mm(C, Wo_4, lab_gpu))', '            let F = lab_mm(relu(lab_mm(H, Wf4a, lab_gpu)), Wf4b, lab_gpu)', '            let H = addm(H, F)', '            # блок 4 закончен')
    b('            let Z = lab_mm(H, Wh, lab_gpu)', '            let Pr = softmax(Z)', '            let closs = crossentropy(Pr, Y)', '            backward(closs, ones(1, 1))', '            let win_loss = win_loss + at(closs, 0, 0)')
    a('            let GWe = addm(GWe, grad_of(We))')
    a('            let GPp = addm(GPp, grad_of(Pp))')
    a('            let GWq_1 = addm(GWq_1, grad_of(Wq_1))')
    a('            let GWq_2 = addm(GWq_2, grad_of(Wq_2))')
    a('            let GWq_3 = addm(GWq_3, grad_of(Wq_3))')
    a('            let GWq_4 = addm(GWq_4, grad_of(Wq_4))')
    a('            let GWk_1 = addm(GWk_1, grad_of(Wk_1))')
    a('            let GWk_2 = addm(GWk_2, grad_of(Wk_2))')
    a('            let GWk_3 = addm(GWk_3, grad_of(Wk_3))')
    a('            let GWk_4 = addm(GWk_4, grad_of(Wk_4))')
    a('            let GWv_1 = addm(GWv_1, grad_of(Wv_1))')
    a('            let GWv_2 = addm(GWv_2, grad_of(Wv_2))')
    a('            let GWv_3 = addm(GWv_3, grad_of(Wv_3))')
    a('            let GWv_4 = addm(GWv_4, grad_of(Wv_4))')
    a('            let GWo_1 = addm(GWo_1, grad_of(Wo_1))')
    a('            let GWo_2 = addm(GWo_2, grad_of(Wo_2))')
    a('            let GWo_3 = addm(GWo_3, grad_of(Wo_3))')
    a('            let GWo_4 = addm(GWo_4, grad_of(Wo_4))')
    a('            let GWf1a = addm(GWf1a, grad_of(Wf1a))')
    a('            let GWf2a = addm(GWf2a, grad_of(Wf2a))')
    a('            let GWf3a = addm(GWf3a, grad_of(Wf3a))')
    a('            let GWf4a = addm(GWf4a, grad_of(Wf4a))')
    a('            let GWf1b = addm(GWf1b, grad_of(Wf1b))')
    a('            let GWf2b = addm(GWf2b, grad_of(Wf2b))')
    a('            let GWf3b = addm(GWf3b, grad_of(Wf3b))')
    a('            let GWf4b = addm(GWf4b, grad_of(Wf4b))')
    a('            let GWh = addm(GWh, grad_of(Wh))')
    b('            let ti = 0', '            while ti < W', '                let pred = argmaxrow(Pr, ti)', '                let want = at(cmap, at(ids, cstart + ti + 1, 0), 0)', '                if pred == want', '                    let correct_sum = correct_sum + 1', '                end', '                let ti = ti + 1', '            end', '            let total_sum = total_sum + W', '            let chk = chk + 1', '            let accn = accn + 1', '            let do_step = 0', '            if accn >= accum', '                let do_step = 1', '            end', '            if chk >= nchunks', '                let do_step = 1', '            end', '            if do_step == 1', '                let total_epochs = max_epoch', '                if total_epochs < 1', '                    let total_epochs = 1', '                end', '                let epf = epoch', '                if epf < lab_warm', '                    let eta_t = eta0 * (epf + 1) / lab_warm', '                else', '                    if lab_cos == 1', '                        let frac = (epf - lab_warm) / (total_epochs - lab_warm)', '                        if frac > 1', '                            let frac = 1', '                        end', '                        let eta_t = eta0 * (0.05 + 0.95 * (1 + lab_cos(3.141592653589793 * frac)) / 2)', '                    else', '                        let eta_t = eta0 * (1 - 0.9 * epf / total_epochs)', '                    end', '                end', '                let lr_last = eta_t', '                let inv_acc = 1 / accn')
    a('                let gWe = scalem(GWe, inv_acc)')
    a('                let gPp = scalem(GPp, inv_acc)')
    a('                let gWq_1 = scalem(GWq_1, inv_acc)')
    a('                let gWq_2 = scalem(GWq_2, inv_acc)')
    a('                let gWq_3 = scalem(GWq_3, inv_acc)')
    a('                let gWq_4 = scalem(GWq_4, inv_acc)')
    a('                let gWk_1 = scalem(GWk_1, inv_acc)')
    a('                let gWk_2 = scalem(GWk_2, inv_acc)')
    a('                let gWk_3 = scalem(GWk_3, inv_acc)')
    a('                let gWk_4 = scalem(GWk_4, inv_acc)')
    a('                let gWv_1 = scalem(GWv_1, inv_acc)')
    a('                let gWv_2 = scalem(GWv_2, inv_acc)')
    a('                let gWv_3 = scalem(GWv_3, inv_acc)')
    a('                let gWv_4 = scalem(GWv_4, inv_acc)')
    a('                let gWo_1 = scalem(GWo_1, inv_acc)')
    a('                let gWo_2 = scalem(GWo_2, inv_acc)')
    a('                let gWo_3 = scalem(GWo_3, inv_acc)')
    a('                let gWo_4 = scalem(GWo_4, inv_acc)')
    a('                let gWf1a = scalem(GWf1a, inv_acc)')
    a('                let gWf2a = scalem(GWf2a, inv_acc)')
    a('                let gWf3a = scalem(GWf3a, inv_acc)')
    a('                let gWf4a = scalem(GWf4a, inv_acc)')
    a('                let gWf1b = scalem(GWf1b, inv_acc)')
    a('                let gWf2b = scalem(GWf2b, inv_acc)')
    a('                let gWf3b = scalem(GWf3b, inv_acc)')
    a('                let gWf4b = scalem(GWf4b, inv_acc)')
    a('                let gWh = scalem(GWh, inv_acc)')
    a('                let g2 = 0')
    a('                let g2 = g2 + at(sum(sum(mulm(gWe, gWe), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gPp, gPp), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWq_1, gWq_1), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWq_2, gWq_2), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWq_3, gWq_3), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWq_4, gWq_4), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWk_1, gWk_1), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWk_2, gWk_2), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWk_3, gWk_3), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWk_4, gWk_4), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWv_1, gWv_1), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWv_2, gWv_2), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWv_3, gWv_3), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWv_4, gWv_4), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWo_1, gWo_1), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWo_2, gWo_2), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWo_3, gWo_3), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWo_4, gWo_4), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf1a, gWf1a), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf2a, gWf2a), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf3a, gWf3a), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf4a, gWf4a), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf1b, gWf1b), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf2b, gWf2b), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf3b, gWf3b), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWf4b, gWf4b), 1), 0), 0, 0)')
    a('                let g2 = g2 + at(sum(sum(mulm(gWh, gWh), 1), 0), 0, 0)')
    b('                let gn = sqrt(g2)', '                let gscale = 1', '                if gn > grad_clip', '                    let gscale = grad_clip / gn', '                end', '                let step = eta_t * gscale', '                if lab_adamw == 1', '                    let opt_step = opt_step + 1', '                    let bc1 = 1 / (1 - pow(beta1, opt_step))', '                    let bc2 = 1 / (1 - pow(beta2, opt_step))')
    b('                    let VWe = addm(scalem(VWe, beta1), scalem(gWe, (1 - beta1) * gscale))', '                    let SWe = addm(scalem(SWe, beta2), scalem(mulm(gWe, gWe), (1 - beta2) * gscale * gscale))', '                    let dWe = lab_adam_delta(VWe, SWe, We, bc1, bc2, wd, adam_eps)', '                    let We = subm(We, scalem(dWe, eta_t))')
    b('                    let VPp = addm(scalem(VPp, beta1), scalem(gPp, (1 - beta1) * gscale))', '                    let SPp = addm(scalem(SPp, beta2), scalem(mulm(gPp, gPp), (1 - beta2) * gscale * gscale))', '                    let dPp = lab_adam_delta(VPp, SPp, Pp, bc1, bc2, wd, adam_eps)', '                    let Pp = subm(Pp, scalem(dPp, eta_t))')
    b('                    let VWq_1 = addm(scalem(VWq_1, beta1), scalem(gWq_1, (1 - beta1) * gscale))', '                    let SWq_1 = addm(scalem(SWq_1, beta2), scalem(mulm(gWq_1, gWq_1), (1 - beta2) * gscale * gscale))', '                    let dWq_1 = lab_adam_delta(VWq_1, SWq_1, Wq_1, bc1, bc2, wd, adam_eps)', '                    let Wq_1 = subm(Wq_1, scalem(dWq_1, eta_t))')
    b('                    let VWq_2 = addm(scalem(VWq_2, beta1), scalem(gWq_2, (1 - beta1) * gscale))', '                    let SWq_2 = addm(scalem(SWq_2, beta2), scalem(mulm(gWq_2, gWq_2), (1 - beta2) * gscale * gscale))', '                    let dWq_2 = lab_adam_delta(VWq_2, SWq_2, Wq_2, bc1, bc2, wd, adam_eps)', '                    let Wq_2 = subm(Wq_2, scalem(dWq_2, eta_t))')
    b('                    let VWq_3 = addm(scalem(VWq_3, beta1), scalem(gWq_3, (1 - beta1) * gscale))', '                    let SWq_3 = addm(scalem(SWq_3, beta2), scalem(mulm(gWq_3, gWq_3), (1 - beta2) * gscale * gscale))', '                    let dWq_3 = lab_adam_delta(VWq_3, SWq_3, Wq_3, bc1, bc2, wd, adam_eps)', '                    let Wq_3 = subm(Wq_3, scalem(dWq_3, eta_t))')
    b('                    let VWq_4 = addm(scalem(VWq_4, beta1), scalem(gWq_4, (1 - beta1) * gscale))', '                    let SWq_4 = addm(scalem(SWq_4, beta2), scalem(mulm(gWq_4, gWq_4), (1 - beta2) * gscale * gscale))', '                    let dWq_4 = lab_adam_delta(VWq_4, SWq_4, Wq_4, bc1, bc2, wd, adam_eps)', '                    let Wq_4 = subm(Wq_4, scalem(dWq_4, eta_t))')
    b('                    let VWk_1 = addm(scalem(VWk_1, beta1), scalem(gWk_1, (1 - beta1) * gscale))', '                    let SWk_1 = addm(scalem(SWk_1, beta2), scalem(mulm(gWk_1, gWk_1), (1 - beta2) * gscale * gscale))', '                    let dWk_1 = lab_adam_delta(VWk_1, SWk_1, Wk_1, bc1, bc2, wd, adam_eps)', '                    let Wk_1 = subm(Wk_1, scalem(dWk_1, eta_t))')
    b('                    let VWk_2 = addm(scalem(VWk_2, beta1), scalem(gWk_2, (1 - beta1) * gscale))', '                    let SWk_2 = addm(scalem(SWk_2, beta2), scalem(mulm(gWk_2, gWk_2), (1 - beta2) * gscale * gscale))', '                    let dWk_2 = lab_adam_delta(VWk_2, SWk_2, Wk_2, bc1, bc2, wd, adam_eps)', '                    let Wk_2 = subm(Wk_2, scalem(dWk_2, eta_t))')
    b('                    let VWk_3 = addm(scalem(VWk_3, beta1), scalem(gWk_3, (1 - beta1) * gscale))', '                    let SWk_3 = addm(scalem(SWk_3, beta2), scalem(mulm(gWk_3, gWk_3), (1 - beta2) * gscale * gscale))', '                    let dWk_3 = lab_adam_delta(VWk_3, SWk_3, Wk_3, bc1, bc2, wd, adam_eps)', '                    let Wk_3 = subm(Wk_3, scalem(dWk_3, eta_t))')
    b('                    let VWk_4 = addm(scalem(VWk_4, beta1), scalem(gWk_4, (1 - beta1) * gscale))', '                    let SWk_4 = addm(scalem(SWk_4, beta2), scalem(mulm(gWk_4, gWk_4), (1 - beta2) * gscale * gscale))', '                    let dWk_4 = lab_adam_delta(VWk_4, SWk_4, Wk_4, bc1, bc2, wd, adam_eps)', '                    let Wk_4 = subm(Wk_4, scalem(dWk_4, eta_t))')
    b('                    let VWv_1 = addm(scalem(VWv_1, beta1), scalem(gWv_1, (1 - beta1) * gscale))', '                    let SWv_1 = addm(scalem(SWv_1, beta2), scalem(mulm(gWv_1, gWv_1), (1 - beta2) * gscale * gscale))', '                    let dWv_1 = lab_adam_delta(VWv_1, SWv_1, Wv_1, bc1, bc2, wd, adam_eps)', '                    let Wv_1 = subm(Wv_1, scalem(dWv_1, eta_t))')
    b('                    let VWv_2 = addm(scalem(VWv_2, beta1), scalem(gWv_2, (1 - beta1) * gscale))', '                    let SWv_2 = addm(scalem(SWv_2, beta2), scalem(mulm(gWv_2, gWv_2), (1 - beta2) * gscale * gscale))', '                    let dWv_2 = lab_adam_delta(VWv_2, SWv_2, Wv_2, bc1, bc2, wd, adam_eps)', '                    let Wv_2 = subm(Wv_2, scalem(dWv_2, eta_t))')
    b('                    let VWv_3 = addm(scalem(VWv_3, beta1), scalem(gWv_3, (1 - beta1) * gscale))', '                    let SWv_3 = addm(scalem(SWv_3, beta2), scalem(mulm(gWv_3, gWv_3), (1 - beta2) * gscale * gscale))', '                    let dWv_3 = lab_adam_delta(VWv_3, SWv_3, Wv_3, bc1, bc2, wd, adam_eps)', '                    let Wv_3 = subm(Wv_3, scalem(dWv_3, eta_t))')
    b('                    let VWv_4 = addm(scalem(VWv_4, beta1), scalem(gWv_4, (1 - beta1) * gscale))', '                    let SWv_4 = addm(scalem(SWv_4, beta2), scalem(mulm(gWv_4, gWv_4), (1 - beta2) * gscale * gscale))', '                    let dWv_4 = lab_adam_delta(VWv_4, SWv_4, Wv_4, bc1, bc2, wd, adam_eps)', '                    let Wv_4 = subm(Wv_4, scalem(dWv_4, eta_t))')
    b('                    let VWo_1 = addm(scalem(VWo_1, beta1), scalem(gWo_1, (1 - beta1) * gscale))', '                    let SWo_1 = addm(scalem(SWo_1, beta2), scalem(mulm(gWo_1, gWo_1), (1 - beta2) * gscale * gscale))', '                    let dWo_1 = lab_adam_delta(VWo_1, SWo_1, Wo_1, bc1, bc2, wd, adam_eps)', '                    let Wo_1 = subm(Wo_1, scalem(dWo_1, eta_t))')
    b('                    let VWo_2 = addm(scalem(VWo_2, beta1), scalem(gWo_2, (1 - beta1) * gscale))', '                    let SWo_2 = addm(scalem(SWo_2, beta2), scalem(mulm(gWo_2, gWo_2), (1 - beta2) * gscale * gscale))', '                    let dWo_2 = lab_adam_delta(VWo_2, SWo_2, Wo_2, bc1, bc2, wd, adam_eps)', '                    let Wo_2 = subm(Wo_2, scalem(dWo_2, eta_t))')
    b('                    let VWo_3 = addm(scalem(VWo_3, beta1), scalem(gWo_3, (1 - beta1) * gscale))', '                    let SWo_3 = addm(scalem(SWo_3, beta2), scalem(mulm(gWo_3, gWo_3), (1 - beta2) * gscale * gscale))', '                    let dWo_3 = lab_adam_delta(VWo_3, SWo_3, Wo_3, bc1, bc2, wd, adam_eps)', '                    let Wo_3 = subm(Wo_3, scalem(dWo_3, eta_t))')
    b('                    let VWo_4 = addm(scalem(VWo_4, beta1), scalem(gWo_4, (1 - beta1) * gscale))', '                    let SWo_4 = addm(scalem(SWo_4, beta2), scalem(mulm(gWo_4, gWo_4), (1 - beta2) * gscale * gscale))', '                    let dWo_4 = lab_adam_delta(VWo_4, SWo_4, Wo_4, bc1, bc2, wd, adam_eps)', '                    let Wo_4 = subm(Wo_4, scalem(dWo_4, eta_t))')
    b('                    let VWf1a = addm(scalem(VWf1a, beta1), scalem(gWf1a, (1 - beta1) * gscale))', '                    let SWf1a = addm(scalem(SWf1a, beta2), scalem(mulm(gWf1a, gWf1a), (1 - beta2) * gscale * gscale))', '                    let dWf1a = lab_adam_delta(VWf1a, SWf1a, Wf1a, bc1, bc2, wd, adam_eps)', '                    let Wf1a = subm(Wf1a, scalem(dWf1a, eta_t))')
    b('                    let VWf2a = addm(scalem(VWf2a, beta1), scalem(gWf2a, (1 - beta1) * gscale))', '                    let SWf2a = addm(scalem(SWf2a, beta2), scalem(mulm(gWf2a, gWf2a), (1 - beta2) * gscale * gscale))', '                    let dWf2a = lab_adam_delta(VWf2a, SWf2a, Wf2a, bc1, bc2, wd, adam_eps)', '                    let Wf2a = subm(Wf2a, scalem(dWf2a, eta_t))')
    b('                    let VWf3a = addm(scalem(VWf3a, beta1), scalem(gWf3a, (1 - beta1) * gscale))', '                    let SWf3a = addm(scalem(SWf3a, beta2), scalem(mulm(gWf3a, gWf3a), (1 - beta2) * gscale * gscale))', '                    let dWf3a = lab_adam_delta(VWf3a, SWf3a, Wf3a, bc1, bc2, wd, adam_eps)', '                    let Wf3a = subm(Wf3a, scalem(dWf3a, eta_t))')
    b('                    let VWf4a = addm(scalem(VWf4a, beta1), scalem(gWf4a, (1 - beta1) * gscale))', '                    let SWf4a = addm(scalem(SWf4a, beta2), scalem(mulm(gWf4a, gWf4a), (1 - beta2) * gscale * gscale))', '                    let dWf4a = lab_adam_delta(VWf4a, SWf4a, Wf4a, bc1, bc2, wd, adam_eps)', '                    let Wf4a = subm(Wf4a, scalem(dWf4a, eta_t))')
    b('                    let VWf1b = addm(scalem(VWf1b, beta1), scalem(gWf1b, (1 - beta1) * gscale))', '                    let SWf1b = addm(scalem(SWf1b, beta2), scalem(mulm(gWf1b, gWf1b), (1 - beta2) * gscale * gscale))', '                    let dWf1b = lab_adam_delta(VWf1b, SWf1b, Wf1b, bc1, bc2, wd, adam_eps)', '                    let Wf1b = subm(Wf1b, scalem(dWf1b, eta_t))')
    b('                    let VWf2b = addm(scalem(VWf2b, beta1), scalem(gWf2b, (1 - beta1) * gscale))', '                    let SWf2b = addm(scalem(SWf2b, beta2), scalem(mulm(gWf2b, gWf2b), (1 - beta2) * gscale * gscale))', '                    let dWf2b = lab_adam_delta(VWf2b, SWf2b, Wf2b, bc1, bc2, wd, adam_eps)', '                    let Wf2b = subm(Wf2b, scalem(dWf2b, eta_t))')
    b('                    let VWf3b = addm(scalem(VWf3b, beta1), scalem(gWf3b, (1 - beta1) * gscale))', '                    let SWf3b = addm(scalem(SWf3b, beta2), scalem(mulm(gWf3b, gWf3b), (1 - beta2) * gscale * gscale))', '                    let dWf3b = lab_adam_delta(VWf3b, SWf3b, Wf3b, bc1, bc2, wd, adam_eps)', '                    let Wf3b = subm(Wf3b, scalem(dWf3b, eta_t))')
    b('                    let VWf4b = addm(scalem(VWf4b, beta1), scalem(gWf4b, (1 - beta1) * gscale))', '                    let SWf4b = addm(scalem(SWf4b, beta2), scalem(mulm(gWf4b, gWf4b), (1 - beta2) * gscale * gscale))', '                    let dWf4b = lab_adam_delta(VWf4b, SWf4b, Wf4b, bc1, bc2, wd, adam_eps)', '                    let Wf4b = subm(Wf4b, scalem(dWf4b, eta_t))')
    b('                    let VWh = addm(scalem(VWh, beta1), scalem(gWh, (1 - beta1) * gscale))', '                    let SWh = addm(scalem(SWh, beta2), scalem(mulm(gWh, gWh), (1 - beta2) * gscale * gscale))', '                    let dWh = lab_adam_delta(VWh, SWh, Wh, bc1, bc2, wd, adam_eps)', '                    let Wh = subm(Wh, scalem(dWh, eta_t))')
    a('                else')
    b('                    let VWe = addm(scalem(VWe, momentum), scalem(gWe, step))', '                    let We = subm(We, VWe)')
    b('                    let VPp = addm(scalem(VPp, momentum), scalem(gPp, step))', '                    let Pp = subm(Pp, VPp)')
    b('                    let VWq_1 = addm(scalem(VWq_1, momentum), scalem(gWq_1, step))', '                    let Wq_1 = subm(Wq_1, VWq_1)')
    b('                    let VWq_2 = addm(scalem(VWq_2, momentum), scalem(gWq_2, step))', '                    let Wq_2 = subm(Wq_2, VWq_2)')
    b('                    let VWq_3 = addm(scalem(VWq_3, momentum), scalem(gWq_3, step))', '                    let Wq_3 = subm(Wq_3, VWq_3)')
    b('                    let VWq_4 = addm(scalem(VWq_4, momentum), scalem(gWq_4, step))', '                    let Wq_4 = subm(Wq_4, VWq_4)')
    b('                    let VWk_1 = addm(scalem(VWk_1, momentum), scalem(gWk_1, step))', '                    let Wk_1 = subm(Wk_1, VWk_1)')
    b('                    let VWk_2 = addm(scalem(VWk_2, momentum), scalem(gWk_2, step))', '                    let Wk_2 = subm(Wk_2, VWk_2)')
    b('                    let VWk_3 = addm(scalem(VWk_3, momentum), scalem(gWk_3, step))', '                    let Wk_3 = subm(Wk_3, VWk_3)')
    b('                    let VWk_4 = addm(scalem(VWk_4, momentum), scalem(gWk_4, step))', '                    let Wk_4 = subm(Wk_4, VWk_4)')
    b('                    let VWv_1 = addm(scalem(VWv_1, momentum), scalem(gWv_1, step))', '                    let Wv_1 = subm(Wv_1, VWv_1)')
    b('                    let VWv_2 = addm(scalem(VWv_2, momentum), scalem(gWv_2, step))', '                    let Wv_2 = subm(Wv_2, VWv_2)')
    b('                    let VWv_3 = addm(scalem(VWv_3, momentum), scalem(gWv_3, step))', '                    let Wv_3 = subm(Wv_3, VWv_3)')
    b('                    let VWv_4 = addm(scalem(VWv_4, momentum), scalem(gWv_4, step))', '                    let Wv_4 = subm(Wv_4, VWv_4)')
    b('                    let VWo_1 = addm(scalem(VWo_1, momentum), scalem(gWo_1, step))', '                    let Wo_1 = subm(Wo_1, VWo_1)')
    b('                    let VWo_2 = addm(scalem(VWo_2, momentum), scalem(gWo_2, step))', '                    let Wo_2 = subm(Wo_2, VWo_2)')
    b('                    let VWo_3 = addm(scalem(VWo_3, momentum), scalem(gWo_3, step))', '                    let Wo_3 = subm(Wo_3, VWo_3)')
    b('                    let VWo_4 = addm(scalem(VWo_4, momentum), scalem(gWo_4, step))', '                    let Wo_4 = subm(Wo_4, VWo_4)')
    b('                    let VWf1a = addm(scalem(VWf1a, momentum), scalem(gWf1a, step))', '                    let Wf1a = subm(Wf1a, VWf1a)')
    b('                    let VWf2a = addm(scalem(VWf2a, momentum), scalem(gWf2a, step))', '                    let Wf2a = subm(Wf2a, VWf2a)')
    b('                    let VWf3a = addm(scalem(VWf3a, momentum), scalem(gWf3a, step))', '                    let Wf3a = subm(Wf3a, VWf3a)')
    b('                    let VWf4a = addm(scalem(VWf4a, momentum), scalem(gWf4a, step))', '                    let Wf4a = subm(Wf4a, VWf4a)')
    b('                    let VWf1b = addm(scalem(VWf1b, momentum), scalem(gWf1b, step))', '                    let Wf1b = subm(Wf1b, VWf1b)')
    b('                    let VWf2b = addm(scalem(VWf2b, momentum), scalem(gWf2b, step))', '                    let Wf2b = subm(Wf2b, VWf2b)')
    b('                    let VWf3b = addm(scalem(VWf3b, momentum), scalem(gWf3b, step))', '                    let Wf3b = subm(Wf3b, VWf3b)')
    b('                    let VWf4b = addm(scalem(VWf4b, momentum), scalem(gWf4b, step))', '                    let Wf4b = subm(Wf4b, VWf4b)')
    b('                    let VWh = addm(scalem(VWh, momentum), scalem(gWh, step))', '                    let Wh = subm(Wh, VWh)')
    b('                end', '                let loss_sum = loss_sum + win_loss / nchunks', '                let accn = 0', '            end', '        end', '        let wi = wi + 1', '        let start = start + stride', '        let pwin = pwin + 1', '        if pwin >= 10', '            print "V3 progress epoch=", epoch, " win=", wi, "/", train_wins, " loss=", loss_sum / wi, " elapsed_s=", time() - t0', '            let pwin = 0', '        end', '    end', '')
    e(lines(
        "    let v_loss_sum = 0",
        "    let v_correct_sum = 0",
        "    let v_total_sum = 0",
        "    let vwi = 0",
        "    let vstart = train_wins * stride",
        "    tape_stop()",
        "    while vwi < val_wins",
        "        let chk = 0",
        "        while chk < nchunks",
        "            let cstart = vstart + chk * W",
        "            gc()",
        "            let X = zeros(W, V)",
        "            let Y = zeros(W, V)",
        "            let ti = 0",
        "            while ti < W",
        "                let vc = at(cmap, at(ids, cstart + ti, 0), 0)",
        "                let nc = at(cmap, at(ids, cstart + ti + 1, 0), 0)",
        "                let X = setat(X, ti, vc, 1)",
        "                let Y = setat(Y, ti, nc, 1)",
        "                let ti = ti + 1",
        "            end",
        "            let E = addm(lab_mm(X, We, lab_gpu), Pp)",
    ))
    for l in range(1, LAYERS + 1):
        e(lines(
            f"            let Q = lab_mm(E, Wq_{l}, lab_gpu)",
            f"            let K = lab_mm(E, Wk_{l}, lab_gpu)",
            f"            let Vv = lab_mm(E, Wv_{l}, lab_gpu)",
            "            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)",
            "            let A = softmax(addm(S, Cmask))",
            "            let C = lab_mm(A, Vv, lab_gpu)",
            f"            let H = addm(E, lab_mm(C, Wo_{l}, lab_gpu))",
            f"            let F = lab_mm(relu(lab_mm(H, Wf{l}a, lab_gpu)), Wf{l}b, lab_gpu)",
            "            let H = addm(H, F)",
        ))
    e(lines(
        "            let Z = lab_mm(H, Wh, lab_gpu)",
        "            let Pr = softmax(Z)",
        "            let vloss = crossentropy(Pr, Y)",
        "            let v_loss_sum = v_loss_sum + at(vloss, 0, 0)",
        "            let ti = 0",
        "            while ti < W",
        "                let pred = argmaxrow(Pr, ti)",
        "                let want = at(cmap, at(ids, cstart + ti + 1, 0), 0)",
        "                if pred == want", "                    let v_correct_sum = v_correct_sum + 1", "                end",
        "                let ti = ti + 1",
        "            end",
        "            let v_total_sum = v_total_sum + W",
        "            let chk = chk + 1",
        "        end",
        "        let vwi = vwi + 1",
        "        let vstart = vstart + stride",
        "    end",
        "    let epoch = epoch + 1",
        "    if train_wins > 0",
        "        let loss_v = loss_sum / train_wins",
        "        let acc = correct_sum / total_sum",
        "    else",
        "        let loss_v = 1000000000",
        "        let acc = 0",
        "    end",
        "    let val_chunks = val_wins * nchunks",
        "    if val_chunks > 0",
        "        let val_loss = v_loss_sum / val_chunks",
        "        let val_acc = v_correct_sum / v_total_sum",
        "    else",
        "        let val_loss = loss_v",
        "        let val_acc = acc",
        "    end",
        "    print \"V3 epoch=\", epoch, \" loss=\", loss_v, \" val_loss=\", val_loss, \" acc=\", acc, \" val_acc=\", val_acc, \" lr=\", lr_last",
        "    if val_loss < best_seen",
        "        let best_seen = val_loss",
        "        let best_epoch = epoch",
        "        let best_loss_v = loss_v",
        "        let best_acc = acc",
        "        let best_val_acc = val_acc",
    ))
    for w in WEIGHTS:
        e(f"        let b{w} = {w}")
    e(lines(
        "        let hline = \"epoch_run=\"",
        "        let hline = strcat(hline, itos(epoch))",
        "        let hline = strcat(hline, \" loss=\")",
        "        let hline = strcat(hline, tostr(loss_v))",
        "        let hline = strcat(hline, \" val_loss=\")",
        "        let hline = strcat(hline, tostr(val_loss))",
        "        let hline = strcat(hline, \" acc=\")",
        "        let hline = strcat(hline, tostr(acc))",
        "        let hline = strcat(hline, \" val_acc=\")",
        "        let hline = strcat(hline, tostr(val_acc))",
        "        let hline = strcat(hline, \" ppl=\")",
        "        let hline = strcat(hline, tostr(exp(val_loss)))",
        "        let hline = strcat(hline, \" V=\")",
        "        let hline = strcat(hline, itos(V))",
        "        let hline = strcat(hline, \" T=\")",
        "        let hline = strcat(hline, itos(T))",
        "        let hline = strcat(hline, \" W=\")",
        "        let hline = strcat(hline, itos(W))",
        "        let hline = strcat(hline, chr(10))",
        "        append_text(hpath, hline)",
        "        print \"V3 improved: epoch \", epoch, \" val_loss \", val_loss",
        "    end",
        "end",
    ))

    # --- final save ---
    e(lines(
        "",
        "let dt = time() - t0",
        "let ppl_best = exp(best_seen)",
        "print \"RESULT v3 loss=\", best_loss_v, \" val_loss=\", best_seen, \" ppl=\", ppl_best, \" acc=\", best_acc, \" val_acc=\", best_val_acc, \" epoch=\", best_epoch, \" time=\", dt, \" wins=\", train_wins, \" chunks=\", nchunks, \" lr=\", lr_last, \" layers=4\"",
        "if best_seen < prev",
        "    print \"V3: saving best\"",
        "    exec(strcat(\"mkdir -p \", bdir))",
    ))
    for w in WEIGHTS:
        e(f"    save(b{w}, strcat(bdir, \"/{w}.nrw.tmp\"))")
        e(f"    exec(strcat(\"mv \", strcat(strcat(bdir, \"/{w}.nrw.tmp \"), strcat(bdir, \"/{w}.nrw\"))))")
    for w in WEIGHTS:
        e(f"    save(V{w}, strcat(bdir, \"/V{w}.nrw.tmp\"))")
        e(f"    exec(strcat(\"mv \", strcat(strcat(bdir, \"/V{w}.nrw.tmp \"), strcat(bdir, \"/V{w}.nrw\"))))")
        e(f"    save(S{w}, strcat(bdir, \"/S{w}.nrw.tmp\"))")
        e(f"    exec(strcat(\"mv \", strcat(strcat(bdir, \"/S{w}.nrw.tmp \"), strcat(bdir, \"/S{w}.nrw\"))))")
    e(lines(
        "    let meta = \"name=neiromantik-v0.2-ru\\narch=4block-ffn-chunked\\ntok=bpe-ids\\n\"",
        "    let meta = strcat(meta, \"T=\")", "    let meta = strcat(meta, itos(T))",
        "    let meta = strcat(meta, \"\\nW=\")", "    let meta = strcat(meta, itos(W))",
        "    let meta = strcat(meta, \"\\nnchunks=\")", "    let meta = strcat(meta, itos(nchunks))",
        "    let meta = strcat(meta, \"\\nreceptive_field=\")", "    let meta = strcat(meta, itos(W))",
        "    let meta = strcat(meta, \"\\naccum_chunks=\")", "    let meta = strcat(meta, itos(accum))",
        "    let meta = strcat(meta, \"\\nD=\")", "    let meta = strcat(meta, itos(D))",
        "    let meta = strcat(meta, \"\\nDff=\")", "    let meta = strcat(meta, itos(Dff))",
        "    let meta = strcat(meta, \"\\nV=\")", "    let meta = strcat(meta, itos(V))",
        "    let meta = strcat(meta, \"\\nlayers=4\")",
        "    let meta = strcat(meta, \"\\nepoch_run=\")", "    let meta = strcat(meta, itos(epoch))",
        "    let meta = strcat(meta, \"\\nbest_epoch=\")", "    let meta = strcat(meta, itos(best_epoch))",
        "    let meta = strcat(meta, \"\\nval_loss=\")", "    let meta = strcat(meta, tostr(best_seen))",
        "    let meta = strcat(meta, \"\\nacc=\")", "    let meta = strcat(meta, tostr(best_acc))",
        "    let meta = strcat(meta, \"\\nval_acc=\")", "    let meta = strcat(meta, tostr(best_val_acc))",
        "    let meta = strcat(meta, \"\\nppl=\")", "    let meta = strcat(meta, tostr(ppl_best))",
        "    let meta = strcat(meta, \"\\nloss=\")", "    let meta = strcat(meta, tostr(best_loss_v))",
        "    let meta = strcat(meta, \"\\neta0=\")", "    let meta = strcat(meta, tostr(eta0))",
        "    let meta = strcat(meta, \"\\nopt_step=\")", "    let meta = strcat(meta, itos(opt_step))",
        "    let meta = strcat(meta, \"\\ntrain_windows=\")", "    let meta = strcat(meta, itos(train_wins))",
        "    let meta = strcat(meta, \"\\nval_windows=\")", "    let meta = strcat(meta, itos(val_wins))",
        "    let meta = strcat(meta, \"\\nids=\")", "    let meta = strcat(meta, ids_path)",
        "    let meta = strcat(meta, \"\\nseed=\")", "    let meta = strcat(meta, itos(lab_seed))",
        "    let meta = strcat(meta, \"\\nadamw=\")", "    let meta = strcat(meta, itos(lab_adamw))",
        "    let meta = strcat(meta, \"\\ncosine=\")", "    let meta = strcat(meta, itos(lab_cos))",
        "    let meta = strcat(meta, \"\\n\")",
        "    write_text(strcat(bdir, \"/vocab.txt.tmp\"), vocab)",
        "    exec(strcat(\"mv \", strcat(strcat(bdir, \"/vocab.txt.tmp \"), strcat(bdir, \"/vocab.txt\"))))",
        "    write_text(strcat(bdir, \"/meta.txt.tmp\"), meta)",
        "    exec(strcat(\"mv \", strcat(strcat(bdir, \"/meta.txt.tmp \"), strcat(bdir, \"/meta.txt\"))))",
        "    write_text(strcat(bdir, \"/metric.txt.tmp\"), tostr(best_seen))",
        "    exec(strcat(\"mv \", strcat(strcat(bdir, \"/metric.txt.tmp \"), strcat(bdir, \"/metric.txt\"))))",
        "    exec(strcat(\"cp -a \", strcat(strcat(bdir, \"/* \"), out_dir)))",
        "    print \"V3 saved -> \", bdir",
        "else",
        "    print \"V3: not improved, keeping previous best\"",
        "end",
    ))
    return "".join(o)


def sharded_text(text: str) -> str:
    """Превращает train_v3 в train_v3s: каждый процесс-шард считает только
    свои окна (`wi % nshards == shard_id`) на одном выделенном P-ядре.
    Валидация остаётся полной (дешевле, чем синхронизация метрик), поэтому
    best-выбор сопоставим между шардами. Веса шардов позже усредняются
    офлайн (tools/soup_weights.py --with-opt) — федеративное усреднение.
    """
    shard_env = '''let shard_id = 0
let nshards = 1
if slen(env("NEIROMANTIK_SHARD")) > 0
    let shard_id = tonum(env("NEIROMANTIK_SHARD"))
end
if slen(env("NEIROMANTIK_NSHARDS")) > 0
    let nshards = tonum(env("NEIROMANTIK_NSHARDS"))
end
if nshards < 1
    let nshards = 1
end
if shard_id < 0
    let shard_id = 0
end
if shard_id >= nshards
    let shard_id = nshards - 1
end
print "V3 SHARD id=", shard_id, " n=", nshards
'''
    marker = 'print "V3: accum_chunks=", accum, " steps_per_window=", floor((nchunks + accum - 1) / accum)\n'
    if marker not in text:
        raise SystemExit("sharded_text: не найден маркер accum_chunks")
    text = text.replace(marker, marker + "\n" + shard_env, 1)

    old_init = "    let pwin = 0\n    let loss_sum = 0"
    if old_init not in text:
        raise SystemExit("sharded_text: не найдена инициализация эпохи")
    text = text.replace(old_init,
                        "    let pwin = 0\n    let local_wins = 0\n    let loss_sum = 0", 1)

    old_head = "    while wi < train_wins\n        let chk = 0"
    if old_head not in text:
        raise SystemExit("sharded_text: не найдено начало цикла окон")
    new_head = (
        "    while wi < train_wins\n"
        "        let owned = wi - floor(wi / nshards) * nshards\n"
        "        if owned != shard_id\n"
        "            let wi = wi + 1\n"
        "            let start = start + stride\n"
        "        end\n"
        "        if owned == shard_id\n"
        "        let local_wins = local_wins + 1\n"
        "        let chk = 0"
    )
    text = text.replace(old_head, new_head, 1)

    old_tail = '''        let wi = wi + 1
        let start = start + stride
        let pwin = pwin + 1
        if pwin >= 10
            print "V3 progress epoch=", epoch, " win=", wi, "/", train_wins, " loss=", loss_sum / wi, " elapsed_s=", time() - t0
            let pwin = 0
        end
    end
'''
    if old_tail not in text:
        raise SystemExit("sharded_text: не найден конец цикла окон")
    new_tail = '''        let wi = wi + 1
        let start = start + stride
        let pwin = pwin + 1
        if pwin >= 10
            print "V3 progress epoch=", epoch, " win=", wi, "/", train_wins, " loss=", loss_sum / local_wins, " elapsed_s=", time() - t0
            let pwin = 0
        end
        end
    end
'''
    text = text.replace(old_tail, new_tail, 1)
    text = text.replace("loss_sum / train_wins", "loss_sum / local_wins", 1)
    text = text.replace('" wins=", train_wins', '" wins=", local_wins', 1)

    return text


def t245760_text(text: str) -> str:
    """Режим A из doc/t245760-design.md: T=245760, W=4096, 60 чанков.

    Это тот же block-local attention: рецептивное поле остаётся W=4096,
    меняется только окно данных/шаг оптимизатора. Полный контекст — режим B
    (sliding K/V + tiled backward), здесь НЕ реализован.
    """
    old_cfg = "let cfg_T = 61440"
    if old_cfg not in text:
        raise SystemExit("t245760_text: не найден cfg_T")
    text = text.replace(old_cfg, "let cfg_T = 245760", 1)
    text = text.replace(
        "# models/neiromantik/train_v3.nr — СГЕНЕРИРОВАНО tools/gen_arch_v3.py.",
        "# models/neiromantik/train_v3t.nr — СГЕНЕРИРОВАНО tools/gen_arch_v3.py.", 1)
    text = text.replace(
        "# T — окно данных и один optimizer-step; W — ширина attention-чанка.",
        "# T=245760 (×4), W=4096, nchunks=60 — окно данных; рецептивное поле = W.", 1)
    return text


def main() -> int:
    target = ROOT / "models/neiromantik/train_v3.nr"
    fixed_vocab = "--fixed-vocab" in sys.argv
    sharded = "--shard" in sys.argv
    t245760 = "--t245760" in sys.argv
    if "--out" in sys.argv:
        i = sys.argv.index("--out")
        if i + 1 >= len(sys.argv):
            raise SystemExit("gen_arch_v3: --out требует путь")
        target = ROOT / sys.argv[i + 1]
    text = train_script(fixed_vocab=fixed_vocab)
    if t245760:
        text = t245760_text(text)
    if sharded:
        text = sharded_text(text)
    if "--check" in sys.argv:
        if not target.exists() or target.read_text(encoding="utf-8") != text:
            print(f"ARCH V3 CHECK FAIL: {target.relative_to(ROOT)} устарел; "
                  f"запустите python3 tools/gen_arch_v3.py")
            return 1
        print(f"ARCH V3 CHECK OK ({len(WEIGHTS)} matrices)")
        return 0
    target.write_text(text, encoding="utf-8")
    print(f"generated {target.relative_to(ROOT)} ({len(WEIGHTS)} matrices)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
