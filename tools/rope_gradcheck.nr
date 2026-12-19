# rope_gradcheck.nr — численная верификация backward-пути RoPE (механизм-гейт).
# Контракт: grad_of(Wq) (аналитика через tape) == gradm(f, Wq) (центральная
# разность 1e-5) для loss = sum(Q_rot), Q_rot = mulm(Q,Cos)+mulm(Q@Perm,Sin).
# D=8 ( smoke-константы tools/rope_prep 64×8/8×8), E фиксирован (seed 42).
# VERDICT: max|diff| / max|g| < 1e-5 => PASS.

let rope = "/tmp/opencode/rope_smoke"
let T = 16
let D = 8

# --- E фиксированная (одинакова в main и в f: seed(42) до генерации) ---
func build_E()
    seed(42)
    let T2 = 16
    let D2 = 8
    let E = zeros(T2, D2)
    let i = 0
    while i < T2 * D2
        let E = setat(E, floor(i / D2), i % D2, rand())
        let i = i + 1
    end
    return E
end

# f(m) для gradm: только builtin'ы + локальные (изолированная область)
func f(m)
    let E = build_E()
    let Cos = load("/tmp/opencode/rope_smoke/rope_cos.nrw")
    let Sin = load("/tmp/opencode/rope_smoke/rope_sin.nrw")
    let Perm = load("/tmp/opencode/rope_smoke/rope_perm.nrw")
    let Q = matmul(E, m)
    let CosT = rowslice(Cos, 0, 16)
    let SinT = rowslice(Sin, 0, 16)
    let Qr = addm(mulm(Q, CosT), mulm(matmul(Q, Perm), SinT))
    return mean(Qr)
end

let E = build_E()
seed(7)
let Wq = zeros(D, D)
let i = 0
while i < D * D
    let Wq = setat(Wq, floor(i / D), i % D, rand() - 0.5)
    let i = i + 1
end

# --- аналитика ---
tape_start()
let Cos = load(strcat(rope, "/rope_cos.nrw"))
let Sin = load(strcat(rope, "/rope_sin.nrw"))
let Perm = load(strcat(rope, "/rope_perm.nrw"))
let Q = matmul(E, Wq)
let CosT = rowslice(Cos, 0, T)
let SinT = rowslice(Sin, 0, T)
let Qr = addm(mulm(Q, CosT), mulm(matmul(Q, Perm), SinT))
let total = colsum(rowsum(Qr))
let loss = scalem(total, 1.0 / (T * D))
backward(loss, ones(1, 1))
let gA = grad_of(Wq)
tape_stop()

# --- численная ---
let gN = gradm("f", Wq)

# --- сравнение ---
let maxabs = 0.0
let maxg = 0.0
let i2 = 0
while i2 < D * D
    let r = floor(i2 / D)
    let c = i2 % D
    let d = abs(at(gA, r, c) - at(gN, r, c))
    let ga = abs(at(gA, r, c))
    if d > maxabs
        let maxabs = d
    end
    if ga > maxg
        let maxg = ga
    end
    let i2 = i2 + 1
end
let rel = maxabs / maxg
print "ROPE_GRADCHECK: max|gA-gN|=", maxabs, " max|gA|=", maxg, " rel=", rel
if rel < 0.00001
    print "ROPE_GRADCHECK VERDICT: PASS"
else
    print "ROPE_GRADCHECK VERDICT: FAIL"
    exit(1)
end

# Восстановление smoke-констант (если /tmp/opencode/rope_smoke пуст):
#   mkdir -p /tmp/opencode/rope_smoke
#   ./ni tools/rope_prep.nr /tmp/opencode/rope_smoke 64 8 10000
