# CHAIN-FIX (2026-12-10): рантайм для весов tools/train_v4_chainfix.nr.
# База: generate_kv.nr (v0.7.0.5) — баг F1: все блоки читали E, выходы блоков 1-3
# выбрасывались (см. doc/f1_dead_blocks_resolution_20261210.md). Здесь:
#   prefill  — single-batch полная H-цепь (K_i/Q_i/V_i от H_{i-1}), каузальная
#              маска -1e9 как causal_mask() трейнера, sc=1/sqrt(D);
#   pass-2/decode — Q_i от H_{i-1}, H_i = H_{i-1} + C_i·Wo_i + FFN_i.
# На zero-init базе (Wo_1..3/Wf1b..3b = 0) функция совпадает с generate_kv.nr
# побитово (проверено 2026-12-10). ВНИМАНИЕ: чанкинг 512 в prefill убран —
# cross-batch внимание требует всех токенов в одной матрице (гейты n0 ≤ 2048).
# models/neiromantik/generate_v2.nr — СГЕНЕРИРОВАНО tools/gen_arch_v2.py.
# Генерация из 4-блочной BPE-модели, обученной train_v2.nr.
# Usage: ni models/neiromantik/generate_v2.nr [out_dir] [prompt] [steps]
#        [temp] [top_k] [top_p] [seed] [rep] [rep_window] [stop_nl]
# Env: NEIROMANTIK_BPE_MERGES (по умолчанию kokan/bpe.merges.v2)
func bpe_read_pairs(path)
    let raw = read_text(path)
    let nraw = blen(raw)
    let tmp = zeros(4096, 2)
    let K = 0
    let i = 0
    while i < nraw
        let ch = bchr(raw, i)
        if (ch >= 48) + (ch <= 57) == 2
            let a = 0
            while i < nraw
                let ch = bchr(raw, i)
                if (ch >= 48) + (ch <= 57) == 1
                    break
                end
                let a = a * 10 + ch - 48
                let i = i + 1
            end
            while i < nraw
                let ch = bchr(raw, i)
                if ch == 32
                    let i = i + 1
                    break
                end
                if ch == 10
                    break
                end
                let i = i + 1
            end
            let b = 0
            while i < nraw
                let ch = bchr(raw, i)
                if (ch >= 48) + (ch <= 57) == 2
                    let b = b * 10 + ch - 48
                end
                if ch == 10
                    break
                end
                let i = i + 1
            end
            if K < 4096
                let tmp = setat(tmp, K, 0, a)
                let tmp = setat(tmp, K, 1, b)
                let K = K + 1
            end
            while i < nraw
                let ch = bchr(raw, i)
                if ch == 10
                    let i = i + 1
                    break
                end
                let i = i + 1
            end
        else
            let i = i + 1
        end
    end
    let out = zeros(K, 2)
    let j = 0
    while j < K
        let out = setat(out, j, 0, at(tmp, j, 0))
        let out = setat(out, j, 1, at(tmp, j, 1))
        let j = j + 1
    end
    return out
end

func bpe_encode_bytes(seq, pairs)
    let len = rows(seq)
    let cur = zeros(len, 1)
    let i = 0
    while i < len
        let cur = setat(cur, i, 0, at(seq, i, 0))
        let i = i + 1
    end
    let k = 0
    let K = rows(pairs)
    while k < K
        let a = at(pairs, k, 0)
        let b = at(pairs, k, 1)
        let newid = 256 + k
        let w = 0
        let r = 0
        while r < len
            let take = 1
            if r < len - 1
                if at(cur, r, 0) == a
                    if at(cur, r + 1, 0) == b
                        let cur = setat(cur, w, 0, newid)
                        let w = w + 1
                        let r = r + 2
                        let take = 0
                    end
                end
            end
            if take == 1
                let cur = setat(cur, w, 0, at(cur, r, 0))
                let w = w + 1
                let r = r + 1
            end
        end
        let len = w
        let k = k + 1
    end
    let out = zeros(len, 1)
    let i = 0
    while i < len
        let out = setat(out, i, 0, at(cur, i, 0))
        let i = i + 1
    end
    return out
end

# decode: составной ID -> байты (рекурсивно, через отдельный буфер)
func bpe_decode_ids(ids, pairs)
    let K = rows(pairs)
    let len = rows(ids)
    let cur = zeros(len, 1)
    let i = 0
    while i < len
        let cur = setat(cur, i, 0, at(ids, i, 0))
        let i = i + 1
    end
    let rounds = 0
    while 1
        let big = 0
        let i = 0
        while i < len
            if at(cur, i, 0) >= 256
                let big = 1
            end
            let i = i + 1
        end
        if big == 0
            break
        end
        let dec = zeros(len * 2048, 1)
        let w = 0
        let r = 0
        while r < len
            let id = at(cur, r, 0)
            if id >= 256
                let mk = id - 256
                if mk >= K
                    print "V2 GEN: bad merge id ", mk
                    let dec = setat(dec, w, 0, 63)
                    let w = w + 1
                else
                    let dec = setat(dec, w, 0, at(pairs, mk, 0))
                    let w = w + 1
                    let dec = setat(dec, w, 0, at(pairs, mk, 1))
                    let w = w + 1
                end
            else
                let dec = setat(dec, w, 0, id)
                let w = w + 1
            end
            let r = r + 1
        end
        let len = w
        let cur = dec
        let rounds = rounds + 1
        if rounds > 64
            break
        end
    end
    let out = zeros(len, 1)
    let i = 0
    while i < len
        let out = setat(out, i, 0, at(cur, i, 0))
        let i = i + 1
    end
    return out
end

# neiro-строки — UTF-8: из байтов собираем файл и читаем его как текст.
func bytes_to_text(seq, path)
    let fd = fopen(path)
    let i = 0
    while i < rows(seq)
        let r = fputc(fd, at(seq, i, 0))
        let i = i + 1
    end
    let r = fclose(fd)
    return read_text(path)
end

func causal_mask(S, T)
    let i = 0
    while i < T
        let j = i + 1
        while j < T
            let S = setat(S, i, j, -1000000000)
            let j = j + 1
        end
        let i = i + 1
    end
    return S
end

func fill_row_scaled_pow(P, r, V, invt)
    let W = zeros(1, V)
    let j = 0
    while j < V
        let p = at(P, r, j)
        if p < 0.000000000001
            let p = 0.000000000001
        end
        let W = setat(W, 0, j, pow(p, invt))
        let j = j + 1
    end
    return W
end

func kth_largest(W, V, k)
    let m = 1
    let val = at(W, 0, 0)
    while m <= k
        let best = 0
        let bestv = at(W, 0, 0)
        let j = 1
        while j < V
            let v = at(W, 0, j)
            if v > bestv
                let bestv = v
                let best = j
            end
            let j = j + 1
        end
        let val = bestv
        let W = setat(W, 0, best, -1)
        let m = m + 1
    end
    return val
end

func sample_from_probs(Pr, r, V, temp, topk, topp)
    if temp <= 0
        return argmaxrow(Pr, r)
    end
    let invt = 1 / temp
    let W = fill_row_scaled_pow(Pr, r, V, invt)
    if topk > 0
        if topk < V
            let Wc = zeros(1, V)
            let j = 0
            while j < V
                let Wc = setat(Wc, 0, j, at(W, 0, j))
                let j = j + 1
            end
            let thr = kth_largest(Wc, V, topk)
            let j = 0
            while j < V
                if at(W, 0, j) < thr
                    let W = setat(W, 0, j, 0)
                end
                let j = j + 1
            end
        end
    end
    let sum = 0
    let j = 0
    while j < V
        let sum = sum + at(W, 0, j)
        let j = j + 1
    end
    if sum <= 0
        return argmaxrow(Pr, r)
    end
    let u = rand() * sum
    let acc = 0
    let j = 0
    while j < V - 1
        let acc = acc + at(W, 0, j)
        if acc >= u
            return j
        end
        let j = j + 1
    end
    return V - 1
end

let out_dir = "kokan/weights/neiro-v2-bpe-d256x4/best"
let prompt = "neiro"
let steps = 40
let temp = 0
let topk = 0
let topp = 0
let sseed = -1
let rep = 0
let rep_window = 8
let stop_nl = 0
if argc() >= 1
    let out_dir = arg(0)
end
if argc() >= 2
    let prompt = arg(1)
end
if argc() >= 3
    let steps = tonum(arg(2))
end
if argc() >= 4
    let temp = tonum(arg(3))
end
if argc() >= 5
    let topk = tonum(arg(4))
end
if argc() >= 6
    let topp = tonum(arg(5))
end
if argc() >= 7
    let sseed = tonum(arg(6))
    if sseed >= 0
        seed(sseed)
    end
end
if argc() >= 8
    let rep = tonum(arg(7))
end
if argc() >= 9
    let rep_window = tonum(arg(8))
    if rep_window < 1
        let rep_window = 1
    end
end
if argc() >= 10
    if tonum(arg(9)) == 1
        let stop_nl = 1
    end
end
let merges_path = "kokan/bpe.merges.v2"
if slen(env("NEIROMANTIK_BPE_MERGES")) > 0
    let merges_path = env("NEIROMANTIK_BPE_MERGES")
end
let pairs = bpe_read_pairs(merges_path)
let vocab = read_text(strcat(out_dir, "/vocab.txt"))
let V = slen(vocab)
let We = load(strcat(out_dir, "/We.nrw"))
let Pp = load(strcat(out_dir, "/Pp.nrw"))
let Wq_1 = load(strcat(out_dir, "/Wq_1.nrw"))
let Wq_2 = load(strcat(out_dir, "/Wq_2.nrw"))
let Wq_3 = load(strcat(out_dir, "/Wq_3.nrw"))
let Wq_4 = load(strcat(out_dir, "/Wq_4.nrw"))
let Wk_1 = load(strcat(out_dir, "/Wk_1.nrw"))
let Wk_2 = load(strcat(out_dir, "/Wk_2.nrw"))
let Wk_3 = load(strcat(out_dir, "/Wk_3.nrw"))
let Wk_4 = load(strcat(out_dir, "/Wk_4.nrw"))
let Wv_1 = load(strcat(out_dir, "/Wv_1.nrw"))
let Wv_2 = load(strcat(out_dir, "/Wv_2.nrw"))
let Wv_3 = load(strcat(out_dir, "/Wv_3.nrw"))
let Wv_4 = load(strcat(out_dir, "/Wv_4.nrw"))
let Wo_1 = load(strcat(out_dir, "/Wo_1.nrw"))
let Wo_2 = load(strcat(out_dir, "/Wo_2.nrw"))
let Wo_3 = load(strcat(out_dir, "/Wo_3.nrw"))
let Wo_4 = load(strcat(out_dir, "/Wo_4.nrw"))
let Wf1a = load(strcat(out_dir, "/Wf1a.nrw"))
let Wf2a = load(strcat(out_dir, "/Wf2a.nrw"))
let Wf3a = load(strcat(out_dir, "/Wf3a.nrw"))
let Wf4a = load(strcat(out_dir, "/Wf4a.nrw"))
let Wf1b = load(strcat(out_dir, "/Wf1b.nrw"))
let Wf2b = load(strcat(out_dir, "/Wf2b.nrw"))
let Wf3b = load(strcat(out_dir, "/Wf3b.nrw"))
let Wf4b = load(strcat(out_dir, "/Wf4b.nrw"))
let Wh = load(strcat(out_dir, "/Wh.nrw"))
let T = rows(Pp)
let D = cols(Pp)
let sc = 1 / sqrt(D)
# ID в gen уже 0-based (0..V-1): BPE_OFFSET нужен только при записи
# ID в NRW1 для обучения; здесь смещение НЕ нужно.
# Кодируем промпт вместе с разделителем: в обучающем корпусе пара
# имеет вид «реплика\nответ\n», и BPE может склеить '\n' с
# предыдущим байтом. Добавлять сырой токен 10 после кодирования —
# не то же самое, поэтому newline входит именно в pbytes.
let pin = prompt
if stop_nl == 1
    if slen(prompt) > 0
        if schr(prompt, slen(prompt) - 1) != 10
            let pin = strcat(prompt, chr(10))
        end
    else
        let pin = chr(10)
    end
end
let pbytes = zeros(blen(pin), 1)
let pi = 0
while pi < rows(pbytes)
    let pbytes = setat(pbytes, pi, 0, bchr(pin, pi))
    let pi = pi + 1
end
let pids = bpe_encode_bytes(pbytes, pairs)
# Training corpus appends raw NL id 10 when BPE merged the final newline
# into the previous token. Repeat that here so inference context matches
# training exactly. Canonical generate_v2.nr is not modified.
if rows(pids) > 0
    if at(pids, rows(pids) - 1, 0) != 10
        let pids2 = zeros(rows(pids) + 1, 1)
        let kk = 0
        while kk < rows(pids)
            let pids2 = setat(pids2, kk, 0, at(pids, kk, 0))
            let kk = kk + 1
        end
        let pids2 = setat(pids2, rows(pids), 0, 10)
        let pids = pids2
    end
end
let n0 = rows(pids)
let gen = zeros(n0, 1)
let k = 0
while k < n0
    let gen = setat(gen, k, 0, at(pids, k, 0))
    let k = k + 1
end
let outtext = prompt
if stop_nl == 1
    let nl = chr(10)
    if slen(prompt) == 0
        let outtext = nl
    else
        if schr(prompt, slen(prompt) - 1) != 10
            let outtext = strcat(outtext, nl)
        end
    end
end

# ---- v0.7.0.5: KV-cache + batched fill + tiled attn (СГЕНЕРИРОВАНО gen_arch_kv.py) ----
# ВАЖНО: режим не меняет веса и не обучает; inference-only.
let Tpos = rows(Pp)
if Tpos < 1
    let Tpos = 1
end
let cap = n0 + steps
if cap < 1
    let cap = 1
end
let Kc1 = zeros(cap, D)
let Vc1 = zeros(cap, D)
let Kc2 = zeros(cap, D)
let Vc2 = zeros(cap, D)
let Kc3 = zeros(cap, D)
let Vc3 = zeros(cap, D)
let Kc4 = zeros(cap, D)
let Vc4 = zeros(cap, D)
let outgen = zeros(cap, 1)
let ip = 0
while ip < n0
    let outgen = setat(outgen, ip, 0, at(gen, ip, 0))
    let ip = ip + 1
end
# Проход 1: K/V для всех токенов промпта (in-place, без копирования).
let FILL_BATCH = 512
let s = 0
while s < n0
    # CHAIN-FIX: single-batch (см. шапку файла).
    let bs = n0
    let X = zeros(bs, V)
    let Pc = zeros(bs, D)
    let ii = 0
    while ii < bs
        let tok = at(outgen, s + ii, 0)
        if tok < V
            let X = setat(X, ii, tok, 1)
        end
        let pidx = (s + ii) % Tpos
        let jj = 0
        while jj < D
            let Pc = setat(Pc, ii, jj, at(Pp, pidx, jj))
            let jj = jj + 1
        end
        let ii = ii + 1
    end
    let E = addm(matmul(X, We), Pc)
    # CHAIN-FIX: каузальная маска — та же математика, что causal_mask() трейнера.
    let Cmask = zeros(bs, bs)
    let mi = 0
    while mi < bs
        let mj = mi + 1
        while mj < bs
            let Cmask = setat(Cmask, mi, mj, -1000000000)
            let mj = mj + 1
        end
        let mi = mi + 1
    end
    # CHAIN-FIX: полная H-цепь по блокам (K_i/V_i от H_{i-1}, а не от E).
    let H = E
    let Q1 = matmul(H, Wq_1)
    let K1 = matmul(H, Wk_1)
    let V1 = matmul(H, Wv_1)
    let ii = 0
    while ii < bs
        let jj = 0
        while jj < D
            let Kc1 = setat(Kc1, s + ii, jj, at(K1, ii, jj))
            let Vc1 = setat(Vc1, s + ii, jj, at(V1, ii, jj))
            let jj = jj + 1
        end
        let ii = ii + 1
    end
    let A = softmax(addm(scalem(matmul(Q1, transpose(K1)), sc), Cmask))
    let H = addm(H, matmul(matmul(A, V1), Wo_1))
    let F = matmul(relu(matmul(H, Wf1a)), Wf1b)
    let H = addm(H, F)
    let Q2 = matmul(H, Wq_2)
    let K2 = matmul(H, Wk_2)
    let V2 = matmul(H, Wv_2)
    let ii = 0
    while ii < bs
        let jj = 0
        while jj < D
            let Kc2 = setat(Kc2, s + ii, jj, at(K2, ii, jj))
            let Vc2 = setat(Vc2, s + ii, jj, at(V2, ii, jj))
            let jj = jj + 1
        end
        let ii = ii + 1
    end
    let A = softmax(addm(scalem(matmul(Q2, transpose(K2)), sc), Cmask))
    let H = addm(H, matmul(matmul(A, V2), Wo_2))
    let F = matmul(relu(matmul(H, Wf2a)), Wf2b)
    let H = addm(H, F)
    let Q3 = matmul(H, Wq_3)
    let K3 = matmul(H, Wk_3)
    let V3 = matmul(H, Wv_3)
    let ii = 0
    while ii < bs
        let jj = 0
        while jj < D
            let Kc3 = setat(Kc3, s + ii, jj, at(K3, ii, jj))
            let Vc3 = setat(Vc3, s + ii, jj, at(V3, ii, jj))
            let jj = jj + 1
        end
        let ii = ii + 1
    end
    let A = softmax(addm(scalem(matmul(Q3, transpose(K3)), sc), Cmask))
    let H = addm(H, matmul(matmul(A, V3), Wo_3))
    let F = matmul(relu(matmul(H, Wf3a)), Wf3b)
    let H = addm(H, F)
    let Q4 = matmul(H, Wq_4)
    let K4 = matmul(H, Wk_4)
    let V4 = matmul(H, Wv_4)
    let ii = 0
    while ii < bs
        let jj = 0
        while jj < D
            let Kc4 = setat(Kc4, s + ii, jj, at(K4, ii, jj))
            let Vc4 = setat(Vc4, s + ii, jj, at(V4, ii, jj))
            let jj = jj + 1
        end
        let ii = ii + 1
    end
    let A = softmax(addm(scalem(matmul(Q4, transpose(K4)), sc), Cmask))
    let H = addm(H, matmul(matmul(A, V4), Wo_4))
    let F = matmul(relu(matmul(H, Wf4a)), Wf4b)
    let H = addm(H, F)
    let s = s + bs
end
# Проход 2: внимание только к последнему токену промпта.
# K/V последнего токена уже в кэше; пересчитываем только его Q.
let s = n0 - 1
if s < 0
    let s = 0
end
let tok = at(outgen, s, 0)
let X = zeros(1, V)
if tok < V
    let X = setat(X, 0, tok, 1)
end
let pidx = s % Tpos
let Pc = zeros(1, D)
let jj = 0
while jj < D
    let Pc = setat(Pc, 0, jj, at(Pp, pidx, jj))
    let jj = jj + 1
end
let E = addm(matmul(X, We), Pc)
# CHAIN-FIX: Q_i от H_{i-1}; H_i = H_{i-1} + C_i·Wo_i + FFN_i.
let Q1 = matmul(E, Wq_1)
let C = attn(Q1, Kc1, Vc1, n0)
let H1 = addm(E, matmul(C, Wo_1))
let F = matmul(relu(matmul(H1, Wf1a)), Wf1b)
let H1 = addm(H1, F)
let Q2 = matmul(H1, Wq_2)
let C = attn(Q2, Kc2, Vc2, n0)
let H2 = addm(H1, matmul(C, Wo_2))
let F = matmul(relu(matmul(H2, Wf2a)), Wf2b)
let H2 = addm(H2, F)
let Q3 = matmul(H2, Wq_3)
let C = attn(Q3, Kc3, Vc3, n0)
let H3 = addm(H2, matmul(C, Wo_3))
let F = matmul(relu(matmul(H3, Wf3a)), Wf3b)
let H3 = addm(H3, F)
let Q4 = matmul(H3, Wq_4)
let C = attn(Q4, Kc4, Vc4, n0)
let H4 = addm(H3, matmul(C, Wo_4))
let F = matmul(relu(matmul(H4, Wf4a)), Wf4b)
let H4 = addm(H4, F)
let Z = matmul(H4, Wh)
let gcount = n0
while gcount < cap
    if rep > 0
        let rs = gcount - rep_window
        if rs < 0
            let rs = 0
        end
        let ri = rs
        while ri < gcount
            let ci = at(outgen, ri, 0)
            if ci < V
                let Z = setat(Z, 0, ci, at(Z, 0, ci) - rep)
            end
            let ri = ri + 1
        end
    end
    let Pr = softmax(Z)
    let pred_id = sample_from_probs(Pr, 0, V, temp, topk, topp)
    let outgen = setat(outgen, gcount, 0, pred_id)
    let gcount = gcount + 1
    if stop_nl == 1
        let one = bpe_decode_ids(mat(1, 1, pred_id), pairs)
        let br = 0
        let bi = 0
        while bi < rows(one)
            if at(one, bi, 0) == 10
                let br = 1
            end
            let bi = bi + 1
        end
        if br == 1
            break
        end
    end
    if gcount < cap
        let s = gcount - 1
        let tok = at(outgen, s, 0)
        let X = zeros(1, V)
        if tok < V
            let X = setat(X, 0, tok, 1)
        end
        let pidx = s % Tpos
        let Pc = zeros(1, D)
        let jj = 0
        while jj < D
            let Pc = setat(Pc, 0, jj, at(Pp, pidx, jj))
            let jj = jj + 1
        end
        let E = addm(matmul(X, We), Pc)
        # CHAIN-FIX: Q/K/V_i от H_{i-1}; H_i = H_{i-1} + C_i·Wo_i + FFN_i.
        let Q1 = matmul(E, Wq_1)
        let K1 = matmul(E, Wk_1)
        let V1 = matmul(E, Wv_1)
        let jj = 0
        while jj < D
            let Kc1 = setat(Kc1, s, jj, at(K1, 0, jj))
            let Vc1 = setat(Vc1, s, jj, at(V1, 0, jj))
            let jj = jj + 1
        end
        let C = attn(Q1, Kc1, Vc1, gcount)
        let H1 = addm(E, matmul(C, Wo_1))
        let F = matmul(relu(matmul(H1, Wf1a)), Wf1b)
        let H1 = addm(H1, F)
        let Q2 = matmul(H1, Wq_2)
        let K2 = matmul(H1, Wk_2)
        let V2 = matmul(H1, Wv_2)
        let jj = 0
        while jj < D
            let Kc2 = setat(Kc2, s, jj, at(K2, 0, jj))
            let Vc2 = setat(Vc2, s, jj, at(V2, 0, jj))
            let jj = jj + 1
        end
        let C = attn(Q2, Kc2, Vc2, gcount)
        let H2 = addm(H1, matmul(C, Wo_2))
        let F = matmul(relu(matmul(H2, Wf2a)), Wf2b)
        let H2 = addm(H2, F)
        let Q3 = matmul(H2, Wq_3)
        let K3 = matmul(H2, Wk_3)
        let V3 = matmul(H2, Wv_3)
        let jj = 0
        while jj < D
            let Kc3 = setat(Kc3, s, jj, at(K3, 0, jj))
            let Vc3 = setat(Vc3, s, jj, at(V3, 0, jj))
            let jj = jj + 1
        end
        let C = attn(Q3, Kc3, Vc3, gcount)
        let H3 = addm(H2, matmul(C, Wo_3))
        let F = matmul(relu(matmul(H3, Wf3a)), Wf3b)
        let H3 = addm(H3, F)
        let Q4 = matmul(H3, Wq_4)
        let K4 = matmul(H3, Wk_4)
        let V4 = matmul(H3, Wv_4)
        let jj = 0
        while jj < D
            let Kc4 = setat(Kc4, s, jj, at(K4, 0, jj))
            let Vc4 = setat(Vc4, s, jj, at(V4, 0, jj))
            let jj = jj + 1
        end
        let C = attn(Q4, Kc4, Vc4, gcount)
        let H4 = addm(H3, matmul(C, Wo_4))
        let F = matmul(relu(matmul(H4, Wf4a)), Wf4b)
        let H4 = addm(H4, F)
        let Z = matmul(H4, Wh)
    end
end
# Декодируем только новые токены — как и в generate_v2.nr
let tail = zeros(gcount - n0, 1)
let ti = 0
while ti < gcount - n0
    let tail = setat(tail, ti, 0, at(outgen, n0 + ti, 0))
    let ti = ti + 1
end
let all_bytes = bpe_decode_ids(tail, pairs)
if stop_nl == 1
    let cut = rows(all_bytes)
    let bi = 0
    while bi < rows(all_bytes)
        if at(all_bytes, bi, 0) == 10
            let cut = bi
            break
        end
        let bi = bi + 1
    end
    let trimmed = zeros(cut, 1)
    let bi = 0
    while bi < cut
        let trimmed = setat(trimmed, bi, 0, at(all_bytes, bi, 0))
        let bi = bi + 1
    end
    let all_bytes = trimmed
end
let decoded = bytes_to_text(all_bytes, "/tmp/opencode/neiro_kv_gen.bin")
print strcat(outtext, decoded)
