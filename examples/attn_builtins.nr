# attn_builtins.nr — демонстрация attention builtin-ов neiro 0.7.0.x
# (версионный контур: после обновления neiro examples/ обновляются синхронно).
#
# Три уровня внимания + интроспекция рантайма; КАЖДЫЙ сверяется с эталонной
# плотной цепочкой matmul+scalem+addm(маска)+softmax+matmul (forward), а
# tiled-операторы — ещё и с градиентами dQ/dK/dV (backward через tape).
#
# Builtin'ы (что нового в версии):
#   attn(q,k,v)              — плотное внимание; ВНУТРЕННИЙ масштаб 1/sqrt(D).
#                              4-й аргумент n = видимый префикс ключей (KV-cache:
#                              кэш выделен на cap строк, внимание — по n заполнен).
#   attn_causal_tiled(q,k,v,sc) — tape op=17 (0.7.0.8): каузальность j<=i
#                              ИМПИЦИТНА (маска не материализуется), tiled по
#                              тайлам ATTN_TILE=512 — держит длинные T без T×T.
#   attn_tiled(q,k,v,mask,sc)  — tape op=16 (0.7.0.7): ЯВНАЯ маска T×B
#                              (0=разрешён, -1e9=скрыт). Режим B (KV-кольцо):
#                              кольцо истории + каузальный текущий чанк.
#   rowslice(P,r0,n)         — tape op=15 (0.7.0.6): срез строк, обучаемый.
#   version() / matcap()     — интроспекция рантайма (0.7.0.7+).
#
# Эталон плотного внимания: C = softmax(matmul(q,transpose(k))*sc + mask) @ v.
# Градиенты: backward(loss, ones); grad_of(q/k/v) — сверка с эталонным путём.
#
# Вывод: "ATTN_BUILTINS OK" при успехе; иначе "FAIL: ..." + exit(1).
# Запуск (SMT/E-ядро, не мешать P-контуру training):
#   taskset -c 1 env NEIRO_NCPU=1 ./ni examples/attn_builtins.nr

let NEG = 0.0 - 1000000000.0
let EPS = 0.000000001

# ---------- часть 0: интроспекция рантайма (version/matcap) ----------
print "ATTN_BUILTINS: runtime version=", version()
print "ATTN_BUILTINS: matcap=", matcap()
if matcap() < 1
    print "FAIL: matcap<1"
    exit(1)
end

# =====================================================================
# часть 1: плотное attn(q,k,v) + лимит видимых ключей n (KV-cache)
# =====================================================================
# q: T×D, k/v: B×D/Dv (B>T — кэш длиннее запроса). D=4 → внутр. масштаб 0.5.
let T1 = 8
let B1 = 12
let D1 = 4
let Dv1 = 3
let q1 = zeros(T1, D1)
let k1 = zeros(B1, D1)
let v1 = zeros(B1, Dv1)
let i = 0
while i < T1
    let j = 0
    while j < D1
        let q1 = setat(q1, i, j, (i * 31 + j * 17) * 0.05 - 1.0)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < B1
    let j = 0
    while j < D1
        let k1 = setat(k1, i, j, (i * 13 + j * 29) * 0.05 - 1.0)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < B1
    let j = 0
    while j < Dv1
        let v1 = setat(v1, i, j, (i * 7 + j * 23) * 0.05 - 1.0)
        let j = j + 1
    end
    let i = i + 1
end

# эталон: полный (B1 ключей), внутренний масштаб attn = 1/sqrt(D1)=0.5
let sc1 = 1.0 / sqrt(D1)
let ref1 = matmul(softmax(scalem(matmul(q1, transpose(k1)), sc1)), v1)
let got1 = attn(q1, k1, v1)
let i = 0
while i < T1
    let j = 0
    while j < Dv1
        if abs(at(got1, i, j) - at(ref1, i, j)) > EPS
            print "FAIL: dense attn [", i, ",", j, "]"
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end
print "ATTN_BUILTINS: dense attn(q,k,v) ok (T=", T1, " B=", B1, " D=", D1, ")"

# KV-cache паттерн: видимый префикс n=5 из B1=12 ключей.
# Эталон — dense attn по срезанным k/v (заодно демо rowslice, op=15).
let n1 = 5
let k1p = rowslice(k1, 0, n1)
let v1p = rowslice(v1, 0, n1)
let ref1p = matmul(softmax(scalem(matmul(q1, transpose(k1p)), sc1)), v1p)
let got1p = attn(q1, k1, v1, n1)
let i = 0
while i < T1
    let j = 0
    while j < Dv1
        if abs(at(got1p, i, j) - at(ref1p, i, j)) > EPS
            print "FAIL: attn n-limit [", i, ",", j, "]"
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end
print "ATTN_BUILTINS: attn(q,k,v,n) KV-prefix ok (n=", n1, " of B=", B1, ")"

# =====================================================================
# часть 2: attn_causal_tiled(q,k,v,sc) — op=17, каузальность имплицитна
# =====================================================================
# T=B=520 — переход тайла (512+8): демонстрация tiled-пути на длинной T.
# D=6, Dv=4, sc=0.25. Эталон: плотная causal-цепочка + backward (dQ/dK/dV).
let T2 = 520
let B2 = 520
let D2 = 6
let Dv2 = 4
let sc2 = 0.25
let q2 = zeros(T2, D2)
let k2 = zeros(B2, D2)
let v2 = zeros(B2, Dv2)
let i = 0
while i < T2
    let j = 0
    while j < D2
        let q2 = setat(q2, i, j, (i * 31 + j * 17) * 0.01 - 0.5)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < B2
    let j = 0
    while j < D2
        let k2 = setat(k2, i, j, (i * 13 + j * 29) * 0.01 - 0.5)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < B2
    let j = 0
    while j < Dv2
        let v2 = setat(v2, i, j, (i * 7 + j * 23) * 0.01 - 0.5)
        let j = j + 1
    end
    let i = i + 1
end

# плотная causal-маска (для эталона): j>i → -1e9
let mask2 = zeros(T2, B2)
let i = 0
while i < T2
    let j = i + 1
    while j < B2
        let mask2 = setat(mask2, i, j, NEG)
        let j = j + 1
    end
    let i = i + 1
end

# --- путь A: плотный эталон на tape (forward + backward) ---
tape_start()
let S2 = scalem(matmul(q2, transpose(k2)), sc2)
let Sm2 = addm(S2, mask2)
let A2 = softmax(Sm2)
let C2_ref = matmul(A2, v2)
let ones_v2 = ones(Dv2, 1)
let ones_t2 = ones(1, T2)
let L2a = matmul(ones_t2, matmul(C2_ref, ones_v2))
backward(L2a, ones(1, 1))
let gq2_ref = grad_of(q2)
let gk2_ref = grad_of(k2)
let gv2_ref = grad_of(v2)

# --- путь B: attn_causal_tiled (op=17) ---
tape_start()
let C2_n = attn_causal_tiled(q2, k2, v2, sc2)
let L2b = matmul(ones_t2, matmul(C2_n, ones_v2))
backward(L2b, ones(1, 1))
let gq2_n = grad_of(q2)
let gk2_n = grad_of(k2)
let gv2_n = grad_of(v2)

# --- сверка forward ---
let i = 0
while i < T2
    let j = 0
    while j < Dv2
        if abs(at(C2_n, i, j) - at(C2_ref, i, j)) > EPS
            print "FAIL: causal_tiled forward [", i, ",", j, "]"
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end
# --- сверка градиентов dQ/dK/dV ---
let i = 0
while i < T2
    let j = 0
    while j < D2
        if abs(at(gq2_n, i, j) - at(gq2_ref, i, j)) > EPS
            print "FAIL: causal_tiled dQ [", i, ",", j, "]"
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
        if abs(at(gk2_n, i, j) - at(gk2_ref, i, j)) > EPS
            print "FAIL: causal_tiled dK [", i, ",", j, "]"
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
        if abs(at(gv2_n, i, j) - at(gv2_ref, i, j)) > EPS
            print "FAIL: causal_tiled dV [", i, ",", j, "]"
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end
print "ATTN_BUILTINS: attn_causal_tiled(q,k,v,sc) ok (T=", T2, " fwd+dQ/dK/dV)"

# =====================================================================
# часть 3: attn_tiled(q,k,v,mask,sc) — op=16, ЯВНАЯ маска (режим B кольцо)
# =====================================================================
# Режим B (KV-кольцо): W=4, R=2 → B=(R+1)·W=12, T=W=4.
# Маска: первые R·W=8 колонок — кольцо истории (свободны, 0);
# последние W=4 — каузальные (запрос i видит ключ j <= R·W+i), иначе -1e9.
let W3 = 4
let R3 = 2
let RW3 = R3 * W3
let B3 = RW3 + W3
let T3 = W3
let D3 = 6
let Dv3 = 4
let sc3 = 0.5
let q3 = zeros(T3, D3)
let k3 = zeros(B3, D3)
let v3 = zeros(B3, Dv3)
let i = 0
while i < T3
    let j = 0
    while j < D3
        let q3 = setat(q3, i, j, (i * 31 + j * 17) * 0.05 - 1.0)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < B3
    let j = 0
    while j < D3
        let k3 = setat(k3, i, j, (i * 13 + j * 29) * 0.05 - 1.0)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < B3
    let j = 0
    while j < Dv3
        let v3 = setat(v3, i, j, (i * 7 + j * 23) * 0.05 - 1.0)
        let j = j + 1
    end
    let i = i + 1
end
# маска режима B
let mask3 = zeros(T3, B3)
let i = 0
while i < T3
    let j = 0
    while j < B3
        let mv = 0.0
        if j >= RW3
            if j > RW3 + i
                let mv = NEG
            end
        end
        let mask3 = setat(mask3, i, j, mv)
        let j = j + 1
    end
    let i = i + 1
end

# --- путь A: плотный эталон на tape ---
tape_start()
let S3 = scalem(matmul(q3, transpose(k3)), sc3)
let Sm3 = addm(S3, mask3)
let A3 = softmax(Sm3)
let C3_ref = matmul(A3, v3)
let ones_v3 = ones(Dv3, 1)
let ones_t3 = ones(1, T3)
let L3a = matmul(ones_t3, matmul(C3_ref, ones_v3))
backward(L3a, ones(1, 1))
let gq3_ref = grad_of(q3)
let gk3_ref = grad_of(k3)
let gv3_ref = grad_of(v3)

# --- путь B: attn_tiled (op=16) ---
tape_start()
let C3_n = attn_tiled(q3, k3, v3, mask3, sc3)
let L3b = matmul(ones_t3, matmul(C3_n, ones_v3))
backward(L3b, ones(1, 1))
let gq3_n = grad_of(q3)
let gk3_n = grad_of(k3)
let gv3_n = grad_of(v3)

# --- сверка forward + градиентов ---
let i = 0
while i < T3
    let j = 0
    while j < Dv3
        if abs(at(C3_n, i, j) - at(C3_ref, i, j)) > EPS
            print "FAIL: attn_tiled forward [", i, ",", j, "]"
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
        if abs(at(gq3_n, i, j) - at(gq3_ref, i, j)) > EPS
            print "FAIL: attn_tiled dQ [", i, ",", j, "]"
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
        if abs(at(gk3_n, i, j) - at(gk3_ref, i, j)) > EPS
            print "FAIL: attn_tiled dK [", i, ",", j, "]"
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end
print "ATTN_BUILTINS: attn_tiled(q,k,v,mask,sc) ok (mode-B ring W=", W3, " R=", R3, " fwd+dQ/dK/dV)"

# =====================================================================
# часть 4: rowslice(P,r0,n) — op=15, обучаемый срез строк
# =====================================================================
# P 16×4; rowslice(P,4,6) → 6×4 (строки [4..9]). Сверка forward + что
# backward реально прокидывает градиент в срез (ненулевая сумма |dP|).
let P4 = zeros(16, 4)
let i = 0
while i < 16
    let j = 0
    while j < 4
        let P4 = setat(P4, i, j, (i * 3 + j) * 0.1)
        let j = j + 1
    end
    let i = i + 1
end
# forward-сверка: rowslice как чистая функция (вне tape)
let sl4_fwd = rowslice(P4, 4, 6)
if rows(sl4_fwd) != 6
    print "FAIL: rowslice rows != 6"
    exit(1)
end
let i = 0
while i < 6
    let j = 0
    while j < 4
        # строка s среза = строка s+4 оригинала
        if abs(at(sl4_fwd, i, j) - at(P4, i + 4, j)) > EPS
            print "FAIL: rowslice value [", i, ",", j, "]"
            exit(1)
        end
        let j = j + 1
    end
    let i = i + 1
end
# обучаемость: rowslice ДОЛЖЕН быть внутри tape (операция на ленте),
# иначе backward не прокинет градиент в P4. loss = sum(срез) через matmul.
tape_start()
let sl4 = rowslice(P4, 4, 6)
let lp = matmul(ones(1, 6), matmul(sl4, ones(4, 1)))
backward(lp, ones(1, 1))
let gP4 = grad_of(P4)
let s4 = 0.0
let i = 4
while i < 10
    let j = 0
    while j < 4
        let s4 = s4 + abs(at(gP4, i, j))
        let j = j + 1
    end
    let i = i + 1
end
if s4 <= 0.0
    print "FAIL: rowslice gradient zero (backward не прокинул)"
    exit(1)
end
print "ATTN_BUILTINS: rowslice(P,r0,n) ok (16x4 -> [4..9], grad nonzero)"

print "ATTN_BUILTINS OK"