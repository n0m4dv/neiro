# grow.nr — рост ширины скрытого слоя (3c)
# MLP D-H0-K (tanh + softmax + crossentropy, autograd SGD).
# Обучение до плато, рост ширины на k с сохранением функции в момент роста:
#   W1 (D,H)->(D,H+k): копия + малый random для новых входящих;
#   B1 (1,H)->(1,H+k): копия + 0;
#   W2 (H,K)->(H+k,K): копия + строго 0 для исходящих новых нейронов.
# Затем дообучение. Сравнение с сетью сразу ширины Hmax (те же seed/данные).
# Расширение матриц — циклами zeros/setat/at (без builtin-reshape/concat).
#
# Запуск (лёгкий демо): ni examples/grow.nr
# Для честного сравнения увеличьте max_epoch/seeds/target в параметрах ниже.

func g_assert(ok, msg)
    if ok == 0
        print "ASSERT FAIL:", msg
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func g_abs(x)
    if x < 0
        return -x
    end
    return x
end

# копия матрицы r x c
func mat_copy(m)
    let r = rows(m)
    let c = cols(m)
    let o = zeros(r, c)
    let i = 0
    while i < r
        let j = 0
        while j < c
            let o = setat(o, i, j, at(m, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    return o
end

# синтетические данные: K классов, D признаков, n примеров
func make_data(n, D, K, base_seed)
    seed(base_seed)
    let proto = random(K, D, 0.6)
    let X = zeros(n, D)
    let Y = zeros(n, K)
    let i = 0
    while i < n
        let c = i % K
        let Y = setat(Y, i, c, 1)
        let j = 0
        while j < D
            let X = setat(X, i, j, at(proto, c, j) + rand(0.8) - 0.4)
            let j = j + 1
        end
        let i = i + 1
    end
    return X
end

func make_labels(n, D, K, base_seed)
    seed(base_seed)
    let proto = random(K, D, 0.6)
    let Y = zeros(n, K)
    let i = 0
    while i < n
        let c = i % K
        let Y = setat(Y, i, c, 1)
        let i = i + 1
    end
    return Y
end

# инициализация сети D-H-K
func init_w1(D, H, wseed)
    seed(wseed)
    return random(D, H, 0.4)
end
func init_b1(H)
    return zeros(1, H)
end
func init_w2(H, K, wseed)
    seed(wseed + 1)
    return random(H, K, 0.4)
end
func init_b2(K)
    return zeros(1, K)
end

# рост скрытого слоя: H -> H + k, функция в момент роста не меняется
func grow_w1(W1, k, wseed)
    let D = rows(W1)
    let H = cols(W1)
    let Hn = H + k
    let N = zeros(D, Hn)
    let i = 0
    while i < D
        let j = 0
        while j < H
            let N = setat(N, i, j, at(W1, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    seed(wseed)
    let i = 0
    while i < D
        let j = H
        while j < Hn
            let N = setat(N, i, j, (rand() - 0.5) * 0.02)
            let j = j + 1
        end
        let i = i + 1
    end
    return N
end

func grow_b1(B1, k)
    let H = cols(B1)
    let Hn = H + k
    let N = zeros(1, Hn)
    let j = 0
    while j < H
        let N = setat(N, 0, j, at(B1, 0, j))
        let j = j + 1
    end
    # новые смещения = 0
    return N
end

func grow_w2(W2, k)
    let H = rows(W2)
    let K = cols(W2)
    let Hn = H + k
    let N = zeros(Hn, K)
    let i = 0
    while i < H
        let j = 0
        while j < K
            let N = setat(N, i, j, at(W2, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    # исходящие веса новых нейронов строго 0 -> вклад 0
    return N
end

# медиана из значений, записанных в вектор-столбец m (n x 1)
func median_col(m)
    let n = rows(m)
    # простая сортировка выбором копии
    let a = zeros(n, 1)
    let i = 0
    while i < n
        let a = setat(a, i, 0, at(m, i, 0))
        let i = i + 1
    end
    let i = 0
    while i < n
        let j = i + 1
        while j < n
            if at(a, j, 0) < at(a, i, 0)
                let tmp = at(a, i, 0)
                let a = setat(a, i, 0, at(a, j, 0))
                let a = setat(a, j, 0, tmp)
            end
            let j = j + 1
        end
        let i = i + 1
    end
    let mid = n / 2
    if n % 2 == 1
        return at(a, mid, 0)
    end
    return (at(a, mid - 1, 0) + at(a, mid, 0)) / 2
end


# --- сценарий сравнения ---
# Параметры (лёгкие по умолчанию; для честных замеров увеличить)
let K = 6
let D = 24
let n = 60
let H0 = 8
let grow_k = 8
let eta = 0.5
let target = 0.05
let max_epoch = 4000
let plateau_patience = 400
let plateau_eps = 0.0005
let nseeds = 1

# env-переопределения (для честных прогонов без правки файла)
if slen(env("NEIRO_GROW_KCLS")) > 0
    let K = tonum(env("NEIRO_GROW_KCLS"))
end
if slen(env("NEIRO_GROW_D")) > 0
    let D = tonum(env("NEIRO_GROW_D"))
end
if slen(env("NEIRO_GROW_N")) > 0
    let n = tonum(env("NEIRO_GROW_N"))
end
if slen(env("NEIRO_GROW_H0")) > 0
    let H0 = tonum(env("NEIRO_GROW_H0"))
end
if slen(env("NEIRO_GROW_K")) > 0
    let grow_k = tonum(env("NEIRO_GROW_K"))
end
if slen(env("NEIRO_GROW_TARGET")) > 0
    let target = tonum(env("NEIRO_GROW_TARGET"))
end
if slen(env("NEIRO_GROW_MAX")) > 0
    let max_epoch = tonum(env("NEIRO_GROW_MAX"))
end
if slen(env("NEIRO_GROW_PATIENCE")) > 0
    let plateau_patience = tonum(env("NEIRO_GROW_PATIENCE"))
end
if slen(env("NEIRO_GROW_EPS")) > 0
    let plateau_eps = tonum(env("NEIRO_GROW_EPS"))
end
if slen(env("NEIRO_GROW_SEEDS")) > 0
    let nseeds = tonum(env("NEIRO_GROW_SEEDS"))
end

# аргументы: [nseeds] [max_epoch] [target] [H0] [grow_k] [plateau_patience]
if argc() >= 1
    let nseeds = tonum(arg(0))
end
if argc() >= 2
    let max_epoch = tonum(arg(1))
end
if argc() >= 3
    let target = tonum(arg(2))
end
if argc() >= 4
    let H0 = tonum(arg(3))
end
if argc() >= 5
    let grow_k = tonum(arg(4))
end
if argc() >= 6
    let plateau_patience = tonum(arg(5))
end

if nseeds < 1
    let nseeds = 1
end
if H0 < 2
    let H0 = 2
end
if grow_k < 1
    let grow_k = 1
end
let Hmax = H0 + grow_k

print "grow: D=", D, "H0=", H0, "grow_k=", grow_k, "Hmax=", Hmax, "K=", K, "n=", n
print "grow: target=", target, "max_epoch=", max_epoch, "patience=", plateau_patience, "seeds=", nseeds


let g_epochs = zeros(nseeds, 1)
let g_time = zeros(nseeds, 1)
let g_loss = zeros(nseeds, 1)
let d_epochs = zeros(nseeds, 1)
let d_time = zeros(nseeds, 1)
let d_loss = zeros(nseeds, 1)

let s = 0
while s < nseeds
    let dseed = 20240 + s
    let wseed = 90240 + s
    let X = make_data(n, D, K, dseed)
    let Y = make_labels(n, D, K, dseed)

    # (A) рост: H0 до плато -> grow -> до target
    seed(wseed)
    let W1 = random(D, H0, 0.4)
    let B1 = zeros(1, H0)
    seed(wseed + 1)
    let W2 = random(H0, K, 0.4)
    let B2 = zeros(1, K)
    let tA = time()
    let epochA = 0
    let lossA = 10
    let bestA = 1000000
    let badA = 0
    while epochA < max_epoch
        tape_start()
        let Z1 = addm(matmul(X, W1), B1)
        let A1 = tanhm(Z1)
        let Z2 = addm(matmul(A1, W2), B2)
        let P = softmax(Z2)
        let lossA = crossentropy(P, Y)
        backward(lossA, ones(1, 1))
        let W1 = subm(W1, scalem(grad_of(W1), eta))
        let B1 = subm(B1, scalem(grad_of(B1), eta))
        let W2 = subm(W2, scalem(grad_of(W2), eta))
        let B2 = subm(B2, scalem(grad_of(B2), eta))
        let lv = at(lossA, 0, 0)
        if bestA - lv > plateau_eps
            let bestA = lv
            let badA = 0
        else
            let badA = badA + 1
        end
        let epochA = epochA + 1
        if epochA % 50 == 0
            gc()
        end
        if badA >= plateau_patience
            break
        end
        if lv <= target
            break
        end
    end
    let pre_loss = at(lossA, 0, 0)
    let pre_ep = epochA
    print "seed", s, "pre-grow: loss=", pre_loss, "epoch=", pre_ep, "H=", H0

    # рост (функция сохраняется: новые исходящие = 0)
    let W1 = grow_w1(W1, grow_k, wseed + 100)
    let B1 = grow_b1(B1, grow_k)
    let W2 = grow_w2(W2, grow_k)

    # проверка инварианта: выход сразу после роста близок к до-ростовому
    let Z1c = addm(matmul(X, W1), B1)
    let Ac = tanhm(Z1c)
    let Z2c = addm(matmul(Ac, W2), B2)
    let Pc = softmax(Z2c)
    let lossC = crossentropy(Pc, Y)
    print "seed", s, "post-grow(check): loss=", at(lossC, 0, 0)

    while epochA < max_epoch
        tape_start()
        let Z1 = addm(matmul(X, W1), B1)
        let A1 = tanhm(Z1)
        let Z2 = addm(matmul(A1, W2), B2)
        let P = softmax(Z2)
        let lossA = crossentropy(P, Y)
        backward(lossA, ones(1, 1))
        let W1 = subm(W1, scalem(grad_of(W1), eta))
        let B1 = subm(B1, scalem(grad_of(B1), eta))
        let W2 = subm(W2, scalem(grad_of(W2), eta))
        let B2 = subm(B2, scalem(grad_of(B2), eta))
        let epochA = epochA + 1
        if epochA % 50 == 0
            gc()
        end
        if at(lossA, 0, 0) <= target
            break
        end
    end
    let dtA = time() - tA
    let g_epochs = setat(g_epochs, s, 0, epochA)
    let g_time = setat(g_time, s, 0, dtA)
    let g_loss = setat(g_loss, s, 0, at(lossA, 0, 0))
    let pA = rows(W1) * cols(W1) + cols(B1) + rows(W2) * cols(W2) + cols(B2)
    print "seed", s, "grow:   loss=", at(lossA, 0, 0), "epoch=", epochA, "time=", dtA, "params=", pA

    # (B) сразу большая сеть Hmax
    seed(wseed)
    let W1b = random(D, Hmax, 0.4)
    let B1b = zeros(1, Hmax)
    seed(wseed + 1)
    let W2b = random(Hmax, K, 0.4)
    let B2b = zeros(1, K)
    let tB = time()
    let epochB = 0
    let lossB = 10
    while epochB < max_epoch
        tape_start()
        let Z1 = addm(matmul(X, W1b), B1b)
        let A1 = tanhm(Z1)
        let Z2 = addm(matmul(A1, W2b), B2b)
        let P = softmax(Z2)
        let lossB = crossentropy(P, Y)
        backward(lossB, ones(1, 1))
        let W1b = subm(W1b, scalem(grad_of(W1b), eta))
        let B1b = subm(B1b, scalem(grad_of(B1b), eta))
        let W2b = subm(W2b, scalem(grad_of(W2b), eta))
        let B2b = subm(B2b, scalem(grad_of(B2b), eta))
        let epochB = epochB + 1
        if epochB % 50 == 0
            gc()
        end
        if at(lossB, 0, 0) <= target
            break
        end
    end
    let dtB = time() - tB
    let d_epochs = setat(d_epochs, s, 0, epochB)
    let d_time = setat(d_time, s, 0, dtB)
    let d_loss = setat(d_loss, s, 0, at(lossB, 0, 0))
    let pB = rows(W1b) * cols(W1b) + cols(B1b) + rows(W2b) * cols(W2b) + cols(B2b)
    print "seed", s, "direct: loss=", at(lossB, 0, 0), "epoch=", epochB, "time=", dtB, "params=", pB

    let s = s + 1
end

print "--- summary (median over seeds) ---"
print "grow   median_epoch=", median_col(g_epochs), "median_time=", median_col(g_time), "median_loss=", median_col(g_loss)
print "direct median_epoch=", median_col(d_epochs), "median_time=", median_col(d_time), "median_loss=", median_col(d_loss)
print "note: при отсутствии выигрыша фиксировать честно на большем числе seed/задач; демо-параметры малы."
print "grow: ok (script complete)"
