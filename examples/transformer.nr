# neiro v0.4 G4: простой char-level трансформер (1 блок, 1 голова внимания)
# Предсказывает следующий символ циклической последовательности "abcd".
# Используется reverse-mode autograd, поэтому ручного backprop нет.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func argmax4(a, b, c, d)
    let k = 0
    let best = a
    if b > best
        let k = 1
        let best = b
    end
    if c > best
        let k = 2
        let best = c
    end
    if d > best
        let k = 3
    end
    return k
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

let T = 8              # длина последовательности
let V = 4              # размер словаря: a,b,c,d
let D = 8              # размерность эмбеддинга

# данные: X[i] — one-hot текущего символа, Y[i] — one-hot следующего
let X = zeros(T, V)
let Y = zeros(T, V)
let i = 0
while i < T
    let c = schr("abcd", i % V) - 97
    let X = setat(X, i, c, 1)
    let Y = setat(Y, i, (c + 1) % V, 1)
    let i = i + 1
end

seed(777)
let We = random(V, D, 0.4)    # эмбеддинг
let P  = random(T, D, 0.1)    # позиционное кодирование (обучаемое)
let Wq = random(D, D, 0.4)
let Wk = random(D, D, 0.4)
let Wv = random(D, D, 0.4)
let Wo = random(D, D, 0.4)
let Wh = random(D, V, 0.4)
let eta = 0.2
let sc = 0.3535533905932738   # 1/sqrt(D)
let target = 0.05
let max_epoch = 20000

let loss = 1
let epoch = 0
let t0 = time()
while epoch < max_epoch
    tape_start()
    let E  = addm(matmul(X, We), P)
    let Q  = matmul(E, Wq)
    let K  = matmul(E, Wk)
    let Vv = matmul(E, Wv)
    let S  = scalem(matmul(Q, transpose(K)), sc)
    let A  = softmax(causal_mask(S, T))
    let C  = matmul(A, Vv)
    let H  = tanhm(addm(matmul(C, Wo), E))
    let Z  = matmul(H, Wh)
    let Pr = softmax(Z)
    let loss = crossentropy(Pr, Y)
    backward(loss, ones(1, 1))

    let We = subm(We, scalem(grad_of(We), eta))
    let P  = subm(P,  scalem(grad_of(P),  eta))
    let Wq = subm(Wq, scalem(grad_of(Wq), eta))
    let Wk = subm(Wk, scalem(grad_of(Wk), eta))
    let Wv = subm(Wv, scalem(grad_of(Wv), eta))
    let Wo = subm(Wo, scalem(grad_of(Wo), eta))
    let Wh = subm(Wh, scalem(grad_of(Wh), eta))

    let epoch = epoch + 1
    if at(loss, 0, 0) <= target
        break
    end
end
let dt = time() - t0
print "RESULT transformer target=", target, " loss=", at(loss, 0, 0), " epoch=", epoch, " time=", dt

let E1  = addm(matmul(X, We), P)
let Q1  = matmul(E1, Wq)
let K1  = matmul(E1, Wk)
let Vv1 = matmul(E1, Wv)
let S1  = scalem(matmul(Q1, transpose(K1)), sc)
let A1  = softmax(causal_mask(S1, T))
let C1  = matmul(A1, Vv1)
let H1  = tanhm(addm(matmul(C1, Wo), E1))
let Z1  = matmul(H1, Wh)

let X2 = zeros(T, V)
let i = 0
while i < T
    let c = argmax4(at(X, i, 0), at(X, i, 1), at(X, i, 2), at(X, i, 3))
    if i == T - 1
        let c = (c + 1) % V
    end
    let X2 = setat(X2, i, c, 1)
    let i = i + 1
end
let E2  = addm(matmul(X2, We), P)
let Q2  = matmul(E2, Wq)
let K2  = matmul(E2, Wk)
let Vv2 = matmul(E2, Wv)
let S2  = scalem(matmul(Q2, transpose(K2)), sc)
let A2  = softmax(causal_mask(S2, T))
let C2  = matmul(A2, Vv2)
let H2  = tanhm(addm(matmul(C2, Wo), E2))
let Z2  = matmul(H2, Wh)

let diff = 0
let i = 0
while i < T - 1
    let j = 0
    while j < V
        let d = abs(at(Z2, i, j) - at(Z1, i, j))
        if d > diff
            let diff = d
        end
        let j = j + 1
    end
    let i = i + 1
end
assert(diff < 0.000000001, "transformer: causal mask blocks future")

let correct = 0
let i = 0
while i < T
    let pred = argmax4(at(Pr, i, 0), at(Pr, i, 1), at(Pr, i, 2), at(Pr, i, 3))
    let want = argmax4(at(Y, i, 0), at(Y, i, 1), at(Y, i, 2), at(Y, i, 3))
    if pred == want
        let correct = correct + 1
    end
    let i = i + 1
end
assert(correct == T, "transformer: all next chars predicted")
assert(at(loss, 0, 0) <= target, "transformer: target loss reached")
print "transformer: ok, accuracy =", correct / T
