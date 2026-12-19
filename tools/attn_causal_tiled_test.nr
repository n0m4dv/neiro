# attn_causal_tiled_test.nr — smoke-тест attn_causal_tiled(q,k,v,sc)
# (tape op=17, v0.7.0.8): causal-native tiled attention, маска НЕ
# материализуется в op'е — каузальность j<=i имплицитна.
#
# Эталон: плотная цепочка matmul+scalem+addm(плотная causal-маска)+softmax
# +matmul на tape. Сравниваются forward C и градиенты dQ/dK/dV (backward) —
# допуск 1e-9 (fp-дрейф порядка суммирования по тайлам ~1e-16).
#
# Конфигурации:
#   conf1: T=B=300  (неполный тайл, tr<ATTN_TILE=512), D=16, Dv=8, sc=0.25
#   conf2: T=B=1024 (два полных тайла),                        D=8,  Dv=4, sc=0.5
#   conf3: T=B=513  (граница тайлов: 512+1),                   D=4,  Dv=4, sc=0.5
#
# Вывод: "ATTN_CAUSAL_TILED OK" при успехе; иначе FAIL + exit(1).
#
# Запуск (SMT/E-ядро, не мешать P-контуру):
#   taskset -c 1 env NEIRO_NCPU=1 ./ni tools/attn_causal_tiled_test.nr

let NEG = 0.0 - 1000000000.0

func causal_mask(TT, BB)
    let M = zeros(TT, BB)
    let i = 0
    while i < TT
        let j = i + 1
        while j < BB
            let M = setat(M, i, j, 0.0 - 1000000000.0)
            let j = j + 1
        end
        let i = i + 1
    end
    return M
end

# ================= конфигурация 1: T=B=300 (неполный тайл) =================
let T = 300
let B = 300
let D = 16
let Dv = 8
let sc = 0.25

let q = zeros(T, D)
let k = zeros(B, D)
let v = zeros(B, Dv)

let i = 0
while i < T
    let j = 0
    while j < D
        let val = (i * 31 + j * 17) * 0.05 - 1.0
        let q = setat(q, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B
    let j = 0
    while j < D
        let val = (i * 13 + j * 29) * 0.05 - 1.0
        let k = setat(k, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B
    let j = 0
    while j < Dv
        let val = (i * 7 + j * 23) * 0.05 - 1.0
        let v = setat(v, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let mask = causal_mask(T, B)

# --- путь A: плотный эталон на tape ---
tape_start()
let S = scalem(matmul(q, transpose(k)), sc)
let Sm = addm(S, mask)
let A = softmax(Sm)
let C_ref = matmul(A, v)
let ones_v = ones(Dv, 1)
let ones_t = ones(1, T)
let L1 = matmul(ones_t, matmul(C_ref, ones_v))
backward(L1, ones(1, 1))
let gq_ref = grad_of(q)
let gk_ref = grad_of(k)
let gv_ref = grad_of(v)

# --- путь B: attn_causal_tiled (tape op=17) ---
tape_start()
let C_n = attn_causal_tiled(q, k, v, sc)
let L2 = matmul(ones_t, matmul(C_n, ones_v))
backward(L2, ones(1, 1))
let gq_n = grad_of(q)
let gk_n = grad_of(k)
let gv_n = grad_of(v)

# --- сравнение forward ---
let eps = 0.000000001
let i = 0
while i < T
    let j = 0
    while j < Dv
        let d = abs(at(C_n, i, j) - at(C_ref, i, j))
        if d > eps
            print "ATTN_CAUSAL_TILED FAIL: C conf1 [", i, ",", j, "] diff=", d
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

# --- сравнение градиентов ---
let i = 0
while i < T
    let j = 0
    while j < D
        let d1 = abs(at(gq_n, i, j) - at(gq_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dQ conf1 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B
    let j = 0
    while j < D
        let d1 = abs(at(gk_n, i, j) - at(gk_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dK conf1 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B
    let j = 0
    while j < Dv
        let d1 = abs(at(gv_n, i, j) - at(gv_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dV conf1 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

print "conf1 (T=B=300, неполный тайл): OK"

# ================= конфигурация 2: T=B=1024 (два тайла) =================
let T2 = 1024
let B2 = 1024
let D2 = 8
let Dv2 = 4
let sc2 = 0.5

let q2 = zeros(T2, D2)
let k2 = zeros(B2, D2)
let v2 = zeros(B2, Dv2)

let i = 0
while i < T2
    let j = 0
    while j < D2
        let val = (i * 37 + j * 11) * 0.03 - 0.8
        let q2 = setat(q2, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B2
    let j = 0
    while j < D2
        let val = (i * 19 + j * 41) * 0.03 - 0.8
        let k2 = setat(k2, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B2
    let j = 0
    while j < Dv2
        let val = (i * 23 + j * 31) * 0.03 - 0.8
        let v2 = setat(v2, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let mask2 = causal_mask(T2, B2)

tape_start()
let Sg = scalem(matmul(q2, transpose(k2)), sc2)
let Smg = addm(Sg, mask2)
let Ag = softmax(Smg)
let Cg_ref = matmul(Ag, v2)
let ones_v2 = ones(Dv2, 1)
let ones_t2 = ones(1, T2)
let Lg1 = matmul(ones_t2, matmul(Cg_ref, ones_v2))
backward(Lg1, ones(1, 1))
let gq2_ref = grad_of(q2)
let gk2_ref = grad_of(k2)
let gv2_ref = grad_of(v2)

tape_start()
let Cg_n = attn_causal_tiled(q2, k2, v2, sc2)
let Lg2 = matmul(ones_t2, matmul(Cg_n, ones_v2))
backward(Lg2, ones(1, 1))
let gq2_n = grad_of(q2)
let gk2_n = grad_of(k2)
let gv2_n = grad_of(v2)

let i = 0
while i < T2
    let j = 0
    while j < Dv2
        let d = abs(at(Cg_n, i, j) - at(Cg_ref, i, j))
        if d > eps
            print "ATTN_CAUSAL_TILED FAIL: C conf2 [", i, ",", j, "] diff=", d
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < T2
    let j = 0
    while j < D2
        let d1 = abs(at(gq2_n, i, j) - at(gq2_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dQ conf2 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B2
    let j = 0
    while j < D2
        let d1 = abs(at(gk2_n, i, j) - at(gk2_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dK conf2 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B2
    let j = 0
    while j < Dv2
        let d1 = abs(at(gv2_n, i, j) - at(gv2_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dV conf2 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

print "conf2 (T=B=1024, два тайла): OK"

# ================= конфигурация 3: T=B=513 (граница тайлов 512+1) =================
let T3 = 513
let B3 = 513
let D3 = 4
let Dv3 = 4
let sc3 = 0.5

let q3 = zeros(T3, D3)
let k3 = zeros(B3, D3)
let v3 = zeros(B3, Dv3)

let i = 0
while i < T3
    let j = 0
    while j < D3
        let val = (i * 43 + j * 7) * 0.07 - 1.2
        let q3 = setat(q3, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B3
    let j = 0
    while j < D3
        let val = (i * 53 + j * 13) * 0.07 - 1.2
        let k3 = setat(k3, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B3
    let j = 0
    while j < Dv3
        let val = (i * 59 + j * 17) * 0.07 - 1.2
        let v3 = setat(v3, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let mask3 = causal_mask(T3, B3)

tape_start()
let Sh = scalem(matmul(q3, transpose(k3)), sc3)
let Smh = addm(Sh, mask3)
let Ah = softmax(Smh)
let Ch_ref = matmul(Ah, v3)
let ones_v3 = ones(Dv3, 1)
let ones_t3 = ones(1, T3)
let Lh1 = matmul(ones_t3, matmul(Ch_ref, ones_v3))
backward(Lh1, ones(1, 1))
let gq3_ref = grad_of(q3)
let gk3_ref = grad_of(k3)
let gv3_ref = grad_of(v3)

tape_start()
let Ch_n = attn_causal_tiled(q3, k3, v3, sc3)
let Lh2 = matmul(ones_t3, matmul(Ch_n, ones_v3))
backward(Lh2, ones(1, 1))
let gq3_n = grad_of(q3)
let gk3_n = grad_of(k3)
let gv3_n = grad_of(v3)

let i = 0
while i < T3
    let j = 0
    while j < Dv3
        let d = abs(at(Ch_n, i, j) - at(Ch_ref, i, j))
        if d > eps
            print "ATTN_CAUSAL_TILED FAIL: C conf3 [", i, ",", j, "] diff=", d
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < T3
    let j = 0
    while j < D3
        let d1 = abs(at(gq3_n, i, j) - at(gq3_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dQ conf3 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B3
    let j = 0
    while j < D3
        let d1 = abs(at(gk3_n, i, j) - at(gk3_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dK conf3 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B3
    let j = 0
    while j < Dv3
        let d1 = abs(at(gv3_n, i, j) - at(gv3_ref, i, j))
        if d1 > eps
            print "ATTN_CAUSAL_TILED FAIL: dV conf3 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

print "conf3 (T=B=513, граница тайлов): OK"

print "ATTN_CAUSAL_TILED OK"