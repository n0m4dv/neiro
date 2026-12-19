# attn_tiled_test.nr — smoke-тест attn_tiled(q,k,v,mask,sc) (tape op=16)
# под neiro 0.7.0.7.
#
# Конфигурация 1 (режим B): W=3, R=2, B=(R+1)·W=9, T=W=3, D=4, Dv=4,
# sc=0.5. mask: первые R·W=6 колонок — 0 (свободная история кольца),
# последние W — каузальные (запрос i видит ключ j <= R·W+i), иначе -1e9.
# Конфигурация 2 (граница R=0): B=W=3, маска полностью каузальная.
#
# Эталон: плотная цепочка matmul+scalem+addm+softmax на tape.
# Сравниваются forward C и градиенты dQ/dK/dV (backward) — допуск 1e-9.
# Вывод: "ATTN_TILED OK" при успехе; иначе FAIL + exit(1).
#
# Запуск (SMT/E-ядро, не мешать P-контуру):
#   taskset -c 1 env NEIRO_NCPU=1 ./ni tools/attn_tiled_test.nr

let NEG = 0.0 - 1000000000.0

# ================= конфигурация 1: режим B (R=2) =================
let W = 3
let R = 2
let RW = R * W
let B = RW + W
let T = W
let D = 4
let Dv = 4
let sc = 0.5

let q = zeros(T, D)
let k = zeros(B, D)
let v = zeros(B, Dv)
let mask = zeros(T, B)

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

let i = 0
while i < T
    let j = 0
    while j < B
        let mv = 0.0
        if j >= RW
            if j > RW + i
                let mv = NEG
            end
        end
        let mask = setat(mask, i, j, mv)
        let j = j + 1
    end
    let i = i + 1
end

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

# --- путь B: attn_tiled (tape op=16) ---
tape_start()
let C_n = attn_tiled(q, k, v, mask, sc)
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
            print "ATTN_TILED FAIL: C conf1 [", i, ",", j, "] diff=", d, " node=", at(C_n, i, j), " ref=", at(C_ref, i, j)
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
            print "ATTN_TILED FAIL: dQ conf1 [", i, ",", j, "] diff=", d1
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
            print "ATTN_TILED FAIL: dK conf1 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j +  1
    end
    let i = i + 1
end

let i = 0
while i < B
    let j = 0
    while j < Dv
        let d1 = abs(at(gv_n, i, j) - at(gv_ref, i, j))
        if d1 > eps
            print "ATTN_TILED FAIL: dV conf1 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

print "conf1 (R=2, B=9): OK"

# ================= конфигурация 2: граница R=0 =================
let W2 = 3
let B2 = W2
let T2 = W2
let D2 = 4
let Dv2 = 4
let sc2 = 0.5

let q2 = zeros(T2, D2)
let k2 = zeros(B2, D2)
let v2 = zeros(B2, Dv2)
let mask2 = zeros(T2, B2)

let i = 0
while i < T2
    let j = 0
    while j < D2
        let val = (i * 17 + j * 31) * 0.05 - 1.0
        let q2 = setat(q2, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B2
    let j = 0
    while j < D2
        let val = (i * 29 + j * 13) * 0.05 - 1.0
        let k2 = setat(k2, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

let i = 0
while i < B2
    let j = 0
    while j < Dv2
        let val = (i * 23 + j * 7) * 0.05 - 1.0
        let v2 = setat(v2, i, j, val)
        let j = j + 1
    end
    let i = i + 1
end

# маска полностью каузальная (R=0: свободной истории нет)
let i = 0
while i < T2
    let j = 0
    while j < B2
        let mv = 0.0
        if j > i
            let mv = NEG
        end
        let mask2 = setat(mask2, i, j, mv)
        let j = j + 1
    end
    let i = i + 1
end

tape_start()
let S2 = scalem(matmul(q2, transpose(k2)), sc2)
let Sm2 = addm(S2, mask2)
let A2 = softmax(Sm2)
let C2_ref = matmul(A2, v2)
let ones_v2 = ones(Dv2, 1)
let ones_t2 = ones(1, T2)
let L3 = matmul(ones_t2, matmul(C2_ref, ones_v2))
backward(L3, ones(1, 1))
let gq2_ref = grad_of(q2)
let gk2_ref = grad_of(k2)
let gv2_ref = grad_of(v2)

tape_start()
let C2_n = attn_tiled(q2, k2, v2, mask2, sc2)
let L4 = matmul(ones_t2, matmul(C2_n, ones_v2))
backward(L4, ones(1, 1))
let gq2_n = grad_of(q2)
let gk2_n = grad_of(k2)
let gv2_n = grad_of(v2)

let i = 0
while i < T2
    let j = 0
    while j < Dv2
        let d = abs(at(C2_n, i, j) - at(C2_ref, i, j))
        if d > eps
            print "ATTN_TILED FAIL: C conf2 [", i, ",", j, "] diff=", d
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
            print "ATTN_TILED FAIL: dQ conf2 [", i, ",", j, "] diff=", d1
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
            print "ATTN_TILED FAIL: dK conf2 [", i, ",", j, "] diff=", d1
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
            print "ATTN_TILED FAIL: dV conf2 [", i, ",", j, "] diff=", d1
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end

print "conf2 (R=0, B=3): OK"
print "ATTN_TILED OK"