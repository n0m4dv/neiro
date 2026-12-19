# pi_probe.nr — PI×8-зонд (plan/02 §2.3): per-token LM-loss по АБСОЛЮТНОЙ
# позиции на длинной последовательности с полным causal-вниманием +
# PI-ресемпленными позициями. Цель: детекнуть, ломает ли PI-ресемпл
# (Pp 4096→32768) внимание в ресемпленной области (позиции > 4096, которые
# модель при обучении ep87 никогда не видела).
#
# Механика: causal-внимание ⇒ предсказание токена t зависит только от токенов
# < t, поэтому «loss по длине контекста» конфаундирован. Чистый сигнал —
# per-token loss как функция абсолютной позиции p. Бьём позиции на бины
# (BIN токенов), считаем mean-loss и число underflow (p < 1e-20) на бин.
# Spike (loss резко выше соседних бинов) в области > 4096 ⇒ ресемпл ломает
# позицию ⇒ fallback (YaRN/NTK). Плоский профиль ⇒ ресемпл пригоден.
#
# Forward-only (без backward/оптимизатора). dense-путь ≡ attn_tiled (P4
# maxrel=0); при L≤(R+1)·W кольцо=causal, поэтому обычный causal-маск точен.
#
# Usage: taskset -c 1 env NEIRO_NCPU=1 ./ni tools/pi_probe.nr [L] [ids_path] [load_dir]
#   L default 8192 (dense forward O(L^2): 8192 ~1-2 ГБ, 16384 ~4-6 ГБ, 32768 OOM)

let L = 8192
let ids_path = "kokan/book_stream_babata_w24k/val_ids.nrw"
let load_dir = "kokan/runs/babata_w32768_v1/adapt/best"
if argc() >= 1
    let L = tonum(arg(0))
end
if argc() >= 2
    let ids_path = arg(1)
end
if argc() >= 3
    let load_dir = arg(2)
end

let bpe_offset = 4096
let BIN = 512
let UNDER = 1e-20
let CAP = 30.0

# --- веса адаптированной модели (adapt/best) + её же Pp (ресемпл, обучен) ---
let We = load(strcat(load_dir, "/We.nrw"))
let Pp = load(strcat(load_dir, "/Pp.nrw"))
let Wq_1 = load(strcat(load_dir, "/Wq_1.nrw"))
let Wq_2 = load(strcat(load_dir, "/Wq_2.nrw"))
let Wq_3 = load(strcat(load_dir, "/Wq_3.nrw"))
let Wq_4 = load(strcat(load_dir, "/Wq_4.nrw"))
let Wk_1 = load(strcat(load_dir, "/Wk_1.nrw"))
let Wk_2 = load(strcat(load_dir, "/Wk_2.nrw"))
let Wk_3 = load(strcat(load_dir, "/Wk_3.nrw"))
let Wk_4 = load(strcat(load_dir, "/Wk_4.nrw"))
let Wv_1 = load(strcat(load_dir, "/Wv_1.nrw"))
let Wv_2 = load(strcat(load_dir, "/Wv_2.nrw"))
let Wv_3 = load(strcat(load_dir, "/Wv_3.nrw"))
let Wv_4 = load(strcat(load_dir, "/Wv_4.nrw"))
let Wo_1 = load(strcat(load_dir, "/Wo_1.nrw"))
let Wo_2 = load(strcat(load_dir, "/Wo_2.nrw"))
let Wo_3 = load(strcat(load_dir, "/Wo_3.nrw"))
let Wo_4 = load(strcat(load_dir, "/Wo_4.nrw"))
let Wf1a = load(strcat(load_dir, "/Wf1a.nrw"))
let Wf2a = load(strcat(load_dir, "/Wf2a.nrw"))
let Wf3a = load(strcat(load_dir, "/Wf3a.nrw"))
let Wf4a = load(strcat(load_dir, "/Wf4a.nrw"))
let Wf1b = load(strcat(load_dir, "/Wf1b.nrw"))
let Wf2b = load(strcat(load_dir, "/Wf2b.nrw"))
let Wf3b = load(strcat(load_dir, "/Wf3b.nrw"))
let Wf4b = load(strcat(load_dir, "/Wf4b.nrw"))
let Wh = load(strcat(load_dir, "/Wh.nrw"))
let D = cols(We)
let V = rows(We)
let sc = 1 / sqrt(D)

print "PI_PROBE: L=", L, " D=", D, " V=", V, " Pp_rows=", rows(Pp), " model=", load_dir
if rows(Pp) < L
    print "PI_PROBE FATAL: Pp rows < L"
    exit(1)
end

# --- vocab + cmap (codepoint -> vocab idx), как в трейнере ---
let vocab = ""
let vi = 0
while vi < V
    let vocab = strcat(vocab, chr(bpe_offset + vi))
    let vi = vi + 1
end
let cps = codepoints(vocab)
let cmap = zeros(1114112, 1)
let ci = 0
while ci < rows(cps)
    let cmap = setat(cmap, at(cps, ci, 0), 0, ci)
    let ci = ci + 1
end

# --- ids ---
let ids = load(ids_path)
let ntext = rows(ids)
if ntext < L + 1
    print "PI_PROBE FATAL: ids shorter than L+1 (ntext=", ntext, ")"
    exit(1)
end

# --- X (one-hot вход), Y (one-hot цель: следующий токен) ---
let X = zeros(L, V)
let Y = zeros(L, V)
let ti = 0
while ti < L
    let vc = at(cmap, at(ids, ti, 0), 0)
    let X = setat(X, ti, vc, 1)
    let nc = at(cmap, at(ids, ti + 1, 0), 0)
    let Y = setat(Y, ti, nc, 1)
    let ti = ti + 1
end

# --- полный causal-маск L×L ---
let Cmask = zeros(L, L)
let i = 0
while i < L
    let j = i + 1
    while j < L
        let Cmask = setat(Cmask, i, j, -1000000000)
        let j = j + 1
    end
    let i = i + 1
end

# --- forward (абсолютные позиции rowslice(Pp, 0, L)) ---
tape_start()
let Pc = rowslice(Pp, 0, L)
let E = addm(matmul(X, We), Pc)
let Q = matmul(E, Wq_1)
let K = matmul(E, Wk_1)
let Vv = matmul(E, Wv_1)
let S = scalem(matmul(Q, transpose(K)), sc)
let A = softmax(addm(S, Cmask))
let C = matmul(A, Vv)
let H = addm(E, matmul(C, Wo_1))
let F = matmul(relu(matmul(H, Wf1a)), Wf1b)
let H = addm(H, F)
let Q = matmul(H, Wq_2)
let K = matmul(H, Wk_2)
let Vv = matmul(H, Wv_2)
let S = scalem(matmul(Q, transpose(K)), sc)
let A = softmax(addm(S, Cmask))
let C = matmul(A, Vv)
let H = addm(H, matmul(C, Wo_2))
let F = matmul(relu(matmul(H, Wf2a)), Wf2b)
let H = addm(H, F)
let Q = matmul(H, Wq_3)
let K = matmul(H, Wk_3)
let Vv = matmul(H, Wv_3)
let S = scalem(matmul(Q, transpose(K)), sc)
let A = softmax(addm(S, Cmask))
let C = matmul(A, Vv)
let H = addm(H, matmul(C, Wo_3))
let F = matmul(relu(matmul(H, Wf3a)), Wf3b)
let H = addm(H, F)
let Q = matmul(H, Wq_4)
let K = matmul(H, Wk_4)
let Vv = matmul(H, Wv_4)
let S = scalem(matmul(Q, transpose(K)), sc)
let A = softmax(addm(S, Cmask))
let C = matmul(A, Vv)
let H = addm(H, matmul(C, Wo_4))
let F = matmul(relu(matmul(H, Wf4a)), Wf4b)
let H = addm(H, F)
let Z = matmul(H, Wh)
let Pr = softmax(Z)
tape_stop()

# --- per-token loss по бинам позиции ---
let nbins = ceil(L / BIN)
let bi = 0
let total_under = 0
print "PI_PROBE: bin  pos_range        mean_loss  underflow  n"
while bi < nbins
    let bstart = bi * BIN
    let bend = bstart + BIN
    if bend > L
        let bend = L
    end
    let loss_sum = 0
    let under = 0
    let t = bstart
    while t < bend
        let target = at(cmap, at(ids, t + 1, 0), 0)
        let p = at(Pr, t, target)
        if p < UNDER
            let under = under + 1
            let lt = CAP
        else
            let lt = log(p)
            if lt < -CAP
                let lt = -CAP
            end
            let lt = -lt
        end
        let loss_sum = loss_sum + lt
        let t = t + 1
    end
    let n = bend - bstart
    let total_under = total_under + under
    let mark = ""
    if bstart >= 4096
        let mark = " <-- resampled region"
    end
    print "PI_PROBE: [", bstart, ",", bend, ")  loss=", loss_sum / n, "  under=", under, "  n=", n, mark
    let bi = bi + 1
end
print "PI_PROBE: total_underflow=", total_under, " / ", L
print "PI_PROBE OK (profile printed; inspect resampled-region bins for spikes)"