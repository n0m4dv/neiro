# examples/rope.nr — RoPE-демо: относительные позиции by construction (B14)
# Usage: ./ni examples/rope.nr
#
# RoPE (Rotary Position Embedding): скалярное произведение после поворота
# зависит только от РАЗНОСТИ позиций: <RoPE(q,m), RoPE(k,n)> = f(q,k,m-n).
# Это причина выбора операции Фазы 0 Babata для W=32768 (doc/rope_phase0.md):
# абсолютные позиции наследованы от W=2176 и ломаются сразу за ним (D11),
# относительные — by construction, экстраполяция без обучения позиций.
#
# Математика — как в tools/rope_prep.nr (D=256, base=10000 в проде):
#   theta(t,i) = t * base^(-2i/D)
#   Q_rot = mulm(Q, CosM) + mulm(matmul(Q, Perm), SinM)
# Здесь toy-размеры D=8, W=16. В языке нет sin/cos builtin'ов — ряд Тейлора
# с редукцией аргумента в [-pi, pi] (15 членов, сходимость ~1e-16).
# Грабли: функции не видят глобальные let — всё top-level (как rope_prep.nr).

let D = 8
let W = 16
let base = 10000.0
let PI = 3.141592653589793
let TWO_PI = 6.283185307179586
let log_base = log(base)

# --- Perm: знаковая перестановка пар (D×D) ---
let Perm = zeros(D, D)
let i = 0
while i < D / 2
    let Perm = setat(Perm, 2 * i + 1, 2 * i, -1.0)
    let Perm = setat(Perm, 2 * i, 2 * i + 1, 1.0)
    let i = i + 1
end

# --- CosM / SinM (W×D), Тейлор ---
let CosM = zeros(W, D)
let SinM = zeros(W, D)
let t = 0
while t < W
    let j = 0
    while j < D / 2
        let x = t * exp(-log_base * (2.0 * j) / D)
        let x = x - TWO_PI * floor(x / TWO_PI + 0.5)
        let c = 1.0
        let term = 1.0
        let k = 1
        let x2 = x * x
        while k <= 15
            let term = term * (-x2) / ((2 * k) * (2 * k - 1))
            let c = c + term
            let k = k + 1
        end
        let s = x
        let term2 = x
        let k2 = 1
        while k2 <= 15
            let term2 = term2 * (-x2) / ((2 * k2 + 1) * (2 * k2))
            let s = s + term2
            let k2 = k2 + 1
        end
        let CosM = setat(CosM, t, 2 * j, c)
        let CosM = setat(CosM, t, 2 * j + 1, c)
        let SinM = setat(SinM, t, 2 * j, s)
        let SinM = setat(SinM, t, 2 * j + 1, s)
        let j = j + 1
    end
    let t = t + 1
end

# --- toy q, k (детерминированные, 1×D) ---
let q = zeros(1, D)
let kk = zeros(1, D)
let d = 0
while d < D
    let q = setat(q, 0, d, 0.1 * (d - D / 2))
    let kk = setat(kk, 0, d, 0.05 * (D / 2 - d) + 0.02)
    let d = d + 1
end

# --- поворот позиции t: q_rot = q*cos(t) + (q@Perm)*sin(t) ---
# (inplace-приём без функций: считаем для нужных t в цикле ниже)

# --- проверка 1: инвариантность нормы (поворот ортогонален) ---
# <rope(q,7), rope(q,7)> == <q,q>
let cos7 = rowslice(CosM, 7, 1)
let sin7 = rowslice(SinM, 7, 1)
let q7 = addm(mulm(q, cos7), mulm(matmul(q, Perm), sin7))
let n_plain = mean(matmul(q, transpose(q)))
let n_rot = mean(matmul(q7, transpose(q7)))
let dn = n_rot - n_plain
if dn < 0
    let dn = -dn
end
print "norm: plain=", round(n_plain * 1000000) / 1000000, " rot=", round(n_rot * 1000000) / 1000000, " |diff|=", dn
if dn > 0.000000001
    print "ROPE DEMO FAIL: норма не сохранена"
    exit(1)
end

# --- проверка 2: относительная инвариантность ---
# S1 = <rope(q,0), rope(k,3)> и S2 = <rope(q,5), rope(k,8)>: разность m-n = -3
# в обоих случаях => S1 == S2 (это и есть свойство RoPE)
let cos0 = rowslice(CosM, 0, 1)
let sin0 = rowslice(SinM, 0, 1)
let q0 = addm(mulm(q, cos0), mulm(matmul(q, Perm), sin0))
let cos3 = rowslice(CosM, 3, 1)
let sin3 = rowslice(SinM, 3, 1)
let k3 = addm(mulm(kk, cos3), mulm(matmul(kk, Perm), sin3))
let cos5 = rowslice(CosM, 5, 1)
let sin5 = rowslice(SinM, 5, 1)
let q5 = addm(mulm(q, cos5), mulm(matmul(q, Perm), sin5))
let cos8 = rowslice(CosM, 8, 1)
let sin8 = rowslice(SinM, 8, 1)
let k8 = addm(mulm(kk, cos8), mulm(matmul(kk, Perm), sin8))
let S1 = mean(matmul(q0, transpose(k3)))
let S2 = mean(matmul(q5, transpose(k8)))
let ds = S2 - S1
if ds < 0
    let ds = -ds
end
print "relative: S1(m=0,n=3)=", S1, " S2(m=5,n=8)=", S2, " |diff|=", ds
if ds > 0.000000001
    print "ROPE DEMO FAIL: относительная инвариантность не выполнена"
    exit(1)
end

# --- проверка 3: зависимость от РАЗНОСТИ (не от абсолюта) ---
# S3 = <rope(q,0), rope(k,0)>: m-n = 0 => S3 != S1 (поворот меняет score)
let S3 = mean(matmul(q0, transpose(kk)))
let d3 = S3 - S1
if d3 < 0
    let d3 = -d3
end
print "diff-dep: S3(m=0,n=0)=", S3, " |S3-S1|=", d3
if d3 < 0.000001
    print "ROPE DEMO FAIL: score не зависит от разницы позиций"
    exit(1)
end

print "ROPE DEMO OK: норма сохранена, <RoPE(q,m),RoPE(k,n)>=f(m-n), зависимость от разницы есть"