# gradcheck.nr — F2.4: численная проверка градиентов (конечные разности)
#
# Tiny-конфигурация forward'а neiromantik (2 блока, causal mask, softmax+CE),
# операции один-в-один как в train.nr. Без обучения, без файлов весов.
# Все 15 параметрных матриц упакованы в один вектор theta (183 элемента),
# градиенты собираются в gtheta (матрицы передаются по ссылке).
#
# Режимы (arg(0)):
#   relu (по умолчанию) — боевой forward с relu. С 0.6.7.2 relu пишется
#     в ленту autograd (op 12, backward dIn = dOut .* (in>0)), поэтому
#     проверяются все элементы всех параметров: допуск 1e-5, код 0.
#   tanh — тот же forward, но tanhm вместо relu (op 6). Строгая проверка
#     всех элементов всех параметров: допуск 1e-5; код 0 при успехе.
#
# Запуск (E-ядра, не мешать P-контуру обучения):
#   taskset -c 16-27 env NEIRO_NCPU=1 ./ni models/neiromantik/gradcheck.nr
#   taskset -c 16-27 env NEIRO_NCPU=1 ./ni models/neiromantik/gradcheck.nr tanh
#
# Метод: центральная разность (f(x+h)-f(x-h))/(2h), h=1e-5, по каждому
# элементу theta; контроль NaN/Inf loss и градиентов.
#
# Раскладка theta (T=5 V=4 D=3 Dff=6, всего 183):
#   We 0(12) Pp 12(15) Wq1 27(9) Wk1 36(9) Wv1 45(9) Wo1 54(9)
#   Wf1a 63(18) Wf1b 81(18) Wq2 99(9) Wk2 108(9) Wv2 117(9) Wo2 126(9)
#   Wf2a 135(18) Wf2b 153(18) Wh 171(12)

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        exit(1)
    end
end

func isfinite(x)
    return (x == x) * (abs(x) < 1e30)
end

func mcopy(m)
    let r = rows(m)
    let c = cols(m)
    let out = zeros(r, c)
    let i = 0
    while i < r
        let j = 0
        while j < c
            let out = setat(out, i, j, at(m, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    return out
end

# unpack(theta, off, r, c) -> матрица r×c из theta[off..off+r*c)
func unpack(theta, off, r, c)
    let out = zeros(r, c)
    let i = 0
    while i < r
        let j = 0
        while j < c
            let out = setat(out, i, j, at(theta, off + i * c + j, 0))
            let j = j + 1
        end
        let i = i + 1
    end
    return out
end

# pack(dst, off, m): дописать матрицу m в dst[off..] (dst по ссылке)
func pack(dst, off, m)
    let r = rows(m)
    let c = cols(m)
    let i = 0
    while i < r
        let j = 0
        while j < c
            let dst = setat(dst, off + i * c + j, 0, at(m, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    return dst
end

# forward один-в-один train.nr (2 блока); act: 0=relu, 1=tanhm.
# do_bwd=1: backward + сбор градиентов в gtheta (лента должна быть включена);
# do_bwd=0: только loss (лента выключена, численный проход).
# функции не видят глобальные переменные — всё аргументами (лимит 8).
func loss_of(theta, X, Y, Cmask, sc, act, gtheta, do_bwd)
    let We = unpack(theta, 0, 4, 3)
    let Pp = unpack(theta, 12, 5, 3)
    let Wq1 = unpack(theta, 27, 3, 3)
    let Wk1 = unpack(theta, 36, 3, 3)
    let Wv1 = unpack(theta, 45, 3, 3)
    let Wo1 = unpack(theta, 54, 3, 3)
    let Wf1a = unpack(theta, 63, 3, 6)
    let Wf1b = unpack(theta, 81, 6, 3)
    let Wq2 = unpack(theta, 99, 3, 3)
    let Wk2 = unpack(theta, 108, 3, 3)
    let Wv2 = unpack(theta, 117, 3, 3)
    let Wo2 = unpack(theta, 126, 3, 3)
    let Wf2a = unpack(theta, 135, 3, 6)
    let Wf2b = unpack(theta, 153, 6, 3)
    let Wh = unpack(theta, 171, 3, 4)

    let E = addm(matmul(X, We), Pp)

    let Q = matmul(E, Wq1)
    let K = matmul(E, Wk1)
    let Vv = matmul(E, Wv1)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(addm(S, Cmask))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo1))
    let Fa = matmul(H, Wf1a)
    if act == 1
        let Fa = tanhm(Fa)
    else
        let Fa = relu(Fa)
    end
    let F = matmul(Fa, Wf1b)
    let H = addm(H, F)

    let Q = matmul(H, Wq2)
    let K = matmul(H, Wk2)
    let Vv = matmul(H, Wv2)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(addm(S, Cmask))
    let C = matmul(A, Vv)
    let H = addm(H, matmul(C, Wo2))
    let Fa = matmul(H, Wf2a)
    if act == 1
        let Fa = tanhm(Fa)
    else
        let Fa = relu(Fa)
    end
    let F = matmul(Fa, Wf2b)
    let H = addm(H, F)

    let Z = matmul(H, Wh)
    let Pr = softmax(Z)
    let loss = crossentropy(Pr, Y)

    if do_bwd == 1
        backward(loss, ones(1, 1))
        let gtheta = pack(gtheta, 0, grad_of(We))
        let gtheta = pack(gtheta, 12, grad_of(Pp))
        let gtheta = pack(gtheta, 27, grad_of(Wq1))
        let gtheta = pack(gtheta, 36, grad_of(Wk1))
        let gtheta = pack(gtheta, 45, grad_of(Wv1))
        let gtheta = pack(gtheta, 54, grad_of(Wo1))
        let gtheta = pack(gtheta, 63, grad_of(Wf1a))
        let gtheta = pack(gtheta, 81, grad_of(Wf1b))
        let gtheta = pack(gtheta, 99, grad_of(Wq2))
        let gtheta = pack(gtheta, 108, grad_of(Wk2))
        let gtheta = pack(gtheta, 117, grad_of(Wv2))
        let gtheta = pack(gtheta, 126, grad_of(Wo2))
        let gtheta = pack(gtheta, 135, grad_of(Wf2a))
        let gtheta = pack(gtheta, 153, grad_of(Wf2b))
        let gtheta = pack(gtheta, 171, grad_of(Wh))
    end
    return loss
end

# --- tiny-конфигурация (должна совпадать с раскладкой loss_of) ---
let T = 5
let V = 4
let D = 3
let Dff = 6
let N = 183
let h = 0.00001
let eps = 0.00001

let mode = "relu"
if argc() >= 1
    let mode = arg(0)
end
let act = 0
if streq(mode, "tanh") == 1
    let act = 1
end

seed(1337)
let We = random(V, D, 0.2)
let Pp = random(T, D, 0.05)
let Wq1 = random(D, D, 0.2)
let Wk1 = random(D, D, 0.2)
let Wv1 = random(D, D, 0.2)
let Wo1 = random(D, D, 0.2)
let Wf1a = random(D, Dff, 0.2)
let Wf1b = random(Dff, D, 0.2)
let Wq2 = random(D, D, 0.2)
let Wk2 = random(D, D, 0.2)
let Wv2 = random(D, D, 0.2)
let Wo2 = random(D, D, 0.2)
let Wf2a = random(D, Dff, 0.2)
let Wf2b = random(Dff, D, 0.2)
let Wh = random(D, V, 0.2)

let theta = zeros(N, 1)
let theta = pack(theta, 0, We)
let theta = pack(theta, 12, Pp)
let theta = pack(theta, 27, Wq1)
let theta = pack(theta, 36, Wk1)
let theta = pack(theta, 45, Wv1)
let theta = pack(theta, 54, Wo1)
let theta = pack(theta, 63, Wf1a)
let theta = pack(theta, 81, Wf1b)
let theta = pack(theta, 99, Wq2)
let theta = pack(theta, 108, Wk2)
let theta = pack(theta, 117, Wv2)
let theta = pack(theta, 126, Wo2)
let theta = pack(theta, 135, Wf2a)
let theta = pack(theta, 153, Wf2b)
let theta = pack(theta, 171, Wh)
let gtheta = zeros(N, 1)

let sc = 1 / sqrt(D)
let Cmask = zeros(T, T)
let mi = 0
while mi < T
    let mj = mi + 1
    while mj < T
        let Cmask = setat(Cmask, mi, mj, -1000000000)
        let mj = mj + 1
    end
    let mi = mi + 1
end

# детерминированный «текст»: ids[i] = (7*i+3) % V
let X = zeros(T, V)
let Y = zeros(T, V)
let i = 0
while i < T
    let ci = (7 * i + 3) - V * floor((7 * i + 3) / V)
    let ni = (7 * (i + 1) + 3) - V * floor((7 * (i + 1) + 3) / V)
    let X = setat(X, i, ci, 1)
    let Y = setat(Y, i, ni, 1)
    let i = i + 1
end

print "gradcheck: mode=", mode, "T=", T, "V=", V, "D=", D, "Dff=", Dff, "N=", N, "h=", h

# --- аналитический проход: лента + backward ---
tape_start()
let loss = loss_of(theta, X, Y, Cmask, sc, act, gtheta, 1)
tape_stop()
assert(isfinite(at(loss, 0, 0)), "loss not finite")

# --- численный проход: центральные разности по всем элементам theta ---
# сегменты: имя, offset, длина (совпадают с раскладкой)
let total = 0
let bad = 0
let seg = 0
while seg < 15
    let sname = "We"
    let soff = 0
    let slen = 12
    if seg == 1
        let sname = "Pp"
        let soff = 12
        let slen = 15
    end
    if seg == 2
        let sname = "Wq1"
        let soff = 27
        let slen = 9
    end
    if seg == 3
        let sname = "Wk1"
        let soff = 36
        let slen = 9
    end
    if seg == 4
        let sname = "Wv1"
        let soff = 45
        let slen = 9
    end
    if seg == 5
        let sname = "Wo1"
        let soff = 54
        let slen = 9
    end
    if seg == 6
        let sname = "Wf1a"
        let soff = 63
        let slen = 18
    end
    if seg == 7
        let sname = "Wf1b"
        let soff = 81
        let slen = 18
    end
    if seg == 8
        let sname = "Wq2"
        let soff = 99
        let slen = 9
    end
    if seg == 9
        let sname = "Wk2"
        let soff = 108
        let slen = 9
    end
    if seg == 10
        let sname = "Wv2"
        let soff = 117
        let slen = 9
    end
    if seg == 11
        let sname = "Wo2"
        let soff = 126
        let slen = 9
    end
    if seg == 12
        let sname = "Wf2a"
        let soff = 135
        let slen = 18
    end
    if seg == 13
        let sname = "Wf2b"
        let soff = 153
        let slen = 18
    end
    if seg == 14
        let sname = "Wh"
        let soff = 171
        let slen = 12
    end
    let sbad = 0
    let smax = 0
    let k = soff
    while k < soff + slen
        let v0 = at(theta, k, 0)
        let tp = mcopy(theta)
        let tp = setat(tp, k, 0, v0 + h)
        let tm = mcopy(theta)
        let tm = setat(tm, k, 0, v0 - h)
        let lp = at(loss_of(tp, X, Y, Cmask, sc, act, gtheta, 0), 0, 0)
        let lm = at(loss_of(tm, X, Y, Cmask, sc, act, gtheta, 0), 0, 0)
        assert(isfinite(lp), "loss+ not finite")
        assert(isfinite(lm), "loss- not finite")
        let gn = (lp - lm) / (2 * h)
        let ga = at(gtheta, k, 0)
        assert(isfinite(ga), "analytic grad not finite")
        let d = abs(ga - gn)
        if d > smax
            let smax = d
        end
        let tol = eps * (1 + abs(ga) + abs(gn))
        if d > tol
            let sbad = sbad + 1
            if sbad == 1
                print "  first mismatch:", sname, "k=", k, "analytic=", ga, "numeric=", gn
            end
        end
        let total = total + 1
        let k = k + 1
        if k - floor(k / 32) * 32 == 0
            gc()
        end
    end
    print "  ", sname, ": elems=", slen, "mismatches=", sbad, "max_diff=", smax
    let bad = bad + sbad
    let seg = seg + 1
end

print "GRADCHECK mode=", mode, "loss=", at(loss, 0, 0), "elems=", total, "mismatches=", bad
if act == 1
    assert(bad == 0, "tanh mode: все градиенты должны совпасть")
    print "GRADCHECK OK: лента/backward корректны end-to-end (tanhm вместо relu)"
    exit(0)
end
if bad > 0
    print "GRADCHECK FAIL (relu): аналитические градиенты не совпали с численными"
    exit(1)
end
print "GRADCHECK OK (relu): расхождений нет"
exit(0)
