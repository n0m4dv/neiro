# p4_gradcheck.nr — P4-гейт (t245760-design §7): корректность tiled backward
# attn_tiled (tape op=16, neiro 0.7.0.7) против плотного reference.
#
# Конфигурация: T=8192, W=512 (nchunks=16), L=1, D=Dv=16, R=0/2/4 (режим B).
# Mode B: чанк c — запросы [cW, cW+W), кольцо ключей [max(0,cW-RW), cW+W),
# RW=R·W; маска: ранние чанки (cW<RW) полностью каузальны (хвост кольца
# обрезан), поздние — первые RW колонок свободны, последние W каузальны
# (j <= RW+i). Плотный reference считает ТУ ЖЕ функцию (те же кольца/маски),
# но стандартными tape-опы (matmul/transpose/addm/softmax/matmul).
#
# гейты: max относительная ошибка по dQ/dK/dV и весам <= 1e-5;
#        tape_len < 65536 (обе_paths); loss tiled-vs-ref <= 1e-4 rel (санити).
# Запуск (SMT/E-ядро, не мешать P-контуру):
#   taskset -c 1 env NEIRO_NCPU=1 ./ni tools/p4_gradcheck.nr

let T = 8192
let W = 512
let nchunks = 16
let D = 16
let Dv = 16
let NEG = -1000000000.0

# --- входы: детерминированные, вне ленты ---
let x = zeros(T, D)
let i = 0
while i < T
    let j = 0
    while j < D
        let x = setat(x, i, j, (i % 97) * 0.02 - 0.96 + (j % 31) * 0.03 - 0.45)
        let j = j + 1
    end
    let i = i + 1
end

let Wq = zeros(D, D)
let Wk = zeros(D, D)
let Wv = zeros(D, Dv)
let i = 0
while i < D
    let j = 0
    while j < D
        let Wq = setat(Wq, i, j, (i * 7 + j * 11) % 23 * 0.05 - 0.5)
        let Wk = setat(Wk, i, j, (i * 13 + j * 5) % 29 * 0.04 - 0.55)
        let Wv = setat(Wv, i, j, (i * 3 + j * 17) % 19 * 0.06 - 0.5)
        let j = j + 1
    end
    let i = i + 1
end

let ones_w = ones(1, W)
let ones_dv = ones(Dv, 1)

# --- макс. относительная ошибка между двумя матрицами ---
func maxrelmat(a, b)
    let r = rows(a)
    let c = cols(a)
    let mx = 0.0
    let i = 0
    while i < r
        let j = 0
        while j < c
            let av = at(a, i, j)
            let bv = at(b, i, j)
            let den = abs(av)
            if abs(bv) > den
                let den = abs(bv)
            end
            if den < 1e-9
                let den = 1e-9
            end
            let rel = abs(av - bv) / den
            if rel > mx
                let mx = rel
            end
            let j = j + 1
        end
        let i = i + 1
    end
    return mx
end

let idx = 0
while idx <= 2
    let R = idx + idx
    let RW = R * W
    let B = (R + 1) * W
    let sc = 1 / sqrt(D)

    # маска поздних чанков (общая): W×B, первые RW колонок свободны
    let mask_std = zeros(W, B)
    let i = 0
    while i < W
        let j = 0
        while j < B
            let mv = 0.0
            if j >= RW
                if j > RW + i
                    let mv = NEG
                end
            end
            let mask_std = setat(mask_std, i, j, mv)
            let j = j + 1
        end
        let i = i + 1
    end

    # ================= путь A: tiled (attn_tiled, op=16) =================
    tape_start()
    let q = matmul(x, Wq)
    let k = matmul(x, Wk)
    let v = matmul(x, Wv)
    let L = zeros(1, 1)
    let c = 0
    while c < nchunks
        let cw = c * W
        let rs = cw - RW
        if rs < 0
            let rs = 0
        end
        let rlen = cw + W - rs
        let qc = rowslice(q, cw, W)
        let kc = rowslice(k, rs, rlen)
        let vc = rowslice(v, rs, rlen)
        let mask = mask_std
        if cw < RW
            # ранний чанк: кольцо обрезано слева — маска полностью каузальна
            let mask = zeros(W, cw + W)
            let i = 0
            while i < W
                let j = 0
                while j < cw + W
                    let mv = 0.0
                    if j > cw + i
                        let mv = NEG
                    end
                    let mask = setat(mask, i, j, mv)
                    let j = j + 1
                end
                let i = i + 1
            end
        end
        let oc = attn_tiled(qc, kc, vc, mask, sc)
        let lc = matmul(ones_w, matmul(oc, ones_dv))
        let L = addm(L, lc)
        let c = c + 1
    end
    backward(L, ones(1, 1))
    let gq_t = grad_of(q)
    let gk_t = grad_of(k)
    let gv_t = grad_of(v)
    let gwq_t = grad_of(Wq)
    let gwk_t = grad_of(Wk)
    let gwv_t = grad_of(Wv)
    let loss_t = at(L, 0, 0)
    let tl_t = tape_len()

    # ================= путь B: плотный reference =================
    tape_start()
    let q = matmul(x, Wq)
    let k = matmul(x, Wk)
    let v = matmul(x, Wv)
    let L = zeros(1, 1)
    let c = 0
    while c < nchunks
        let cw = c * W
        let rs = cw - RW
        if rs < 0
            let rs = 0
        end
        let rlen = cw + W - rs
        let qc = rowslice(q, cw, W)
        let kc = rowslice(k, rs, rlen)
        let vc = rowslice(v, rs, rlen)
        let mask = mask_std
        if cw < RW
            let mask = zeros(W, cw + W)
            let i = 0
            while i < W
                let j = 0
                while j < cw + W
                    let mv = 0.0
                    if j > cw + i
                        let mv = NEG
                    end
                    let mask = setat(mask, i, j, mv)
                    let j = j + 1
                end
                let i = i + 1
            end
        end
        let S = scalem(matmul(qc, transpose(kc)), sc)
        let Sm = addm(S, mask)
        let A = softmax(Sm)
        let oc = matmul(A, vc)
        let lc = matmul(ones_w, matmul(oc, ones_dv))
        let L = addm(L, lc)
        let c = c + 1
    end
    backward(L, ones(1, 1))
    let gq_r = grad_of(q)
    let gk_r = grad_of(k)
    let gv_r = grad_of(v)
    let gwq_r = grad_of(Wq)
    let gwk_r = grad_of(Wk)
    let gwv_r = grad_of(Wv)
    let loss_r = at(L, 0, 0)
    let tl_r = tape_len()

    # ================= сравнение =================
    let eq = maxrelmat(gq_t, gq_r)
    let ek = maxrelmat(gk_t, gk_r)
    let ev = maxrelmat(gv_t, gv_r)
    let ewq = maxrelmat(gwq_t, gwq_r)
    let ewk = maxrelmat(gwk_t, gwk_r)
    let ewv = maxrelmat(gwv_t, gwv_r)
    let eps = 1e-5

    print "P4 R=", R, "loss_tiled=", loss_t, "loss_ref=", loss_r
    print "P4 R=", R, "tape_len tiled=", tl_t, "dense=", tl_r
    print "P4 R=", R, "maxrel gq=", eq, "gk=", ek, "gv=", ev, "gWq=", ewq, "gWk=", ewk, "gWv=", ewv

    if eq > eps
        print "P4 FAIL: gq R=", R, "rel=", eq
        exit(1)
    end
    if ek > eps
        print "P4 FAIL: gk R=", R, "rel=", ek
        exit(1)
    end
    if ev > eps
        print "P4 FAIL: gv R=", R, "rel=", ev
        exit(1)
    end
    if ewq > eps
        print "P4 FAIL: gWq R=", R, "rel=", ewq
        exit(1)
    end
    if ewk > eps
        print "P4 FAIL: gWk R=", R, "rel=", ewk
        exit(1)
    end
    if ewv > eps
        print "P4 FAIL: gWv R=", R, "rel=", ewv
        exit(1)
    end
    if tl_t >= 65536
        print "P4 FAIL: tape_len tiled R=", R, "=", tl_t
        exit(1)
    end
    if tl_r >= 65536
        print "P4 FAIL: tape_len dense R=", R, "=", tl_r
        exit(1)
    end
    let dl = abs(loss_t - loss_r) / (abs(loss_r) + 1e-9)
    if dl > 1e-4
        print "P4 FAIL: loss R=", R, "rel=", dl
        exit(1)
    end
    print "P4 R=", R, ": OK"
    let idx = idx + 1
end

print "P4 GRADCHECK OK (R=0,2,4)"