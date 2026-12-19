# neiro v0.4 G4: MNIST-подобная классификация на синтетике
# 10 классов, вход 64 «пикселя» (8x8), 100 примеров: прототип класса + шум.
# Сеть 64-32-10, tanh + softmax, crossentropy, reverse-mode autograd.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func assert_near(a, b, eps, name)
    let d = a - b
    if d < 0
        let d = -d
    end
    assert(d <= eps, name)
end

let K = 10             # классов
let D = 64             # признаков (8x8)
let H = 32             # скрытый слой
let n = 100            # примеров
seed(2024)
let proto = random(K, D, 0.6)
let X = zeros(n, D)
let Y = zeros(n, K)
let labels = zeros(n, 1)
let i = 0
while i < n
    let c = i % K
    let Y = setat(Y, i, c, 1)
    let labels = setat(labels, i, 0, c)
    let j = 0
    while j < D
        let X = setat(X, i, j, at(proto, c, j) + rand(0.8) - 0.4)
        let j = j + 1
    end
    let i = i + 1
end

let W1 = random(D, H, 0.4)
let B1 = zeros(1, H)
let W2 = random(H, K, 0.4)
let B2 = zeros(1, K)
let eta = 0.5
let target = 1e-3
let max_epoch = 20000
let loss = 10
let epoch = 0
let P = zeros(n, K)
let t0 = time()

while epoch < max_epoch
    tape_start()
    let Z1 = addm(matmul(X, W1), B1)
    let A = tanhm(Z1)
    let Z2 = addm(matmul(A, W2), B2)
    let P = softmax(Z2)
    let loss = crossentropy(P, Y)
    backward(loss, ones(1, 1))

    let W1 = subm(W1, scalem(grad_of(W1), eta))
    let B1 = subm(B1, scalem(grad_of(B1), eta))
    let W2 = subm(W2, scalem(grad_of(W2), eta))
    let B2 = subm(B2, scalem(grad_of(B2), eta))

    let epoch = epoch + 1
    if epoch % 50 == 0
        gc()
    end
    if at(loss, 0, 0) <= target
        break
    end
end
print "RESULT classify target=", target, " loss=", at(loss, 0, 0), " epoch=", epoch, " time=", time() - t0

let S = sum(P, 1)
let correct = 0
let i = 0
while i < n
    assert_near(at(S, i, 0), 1, 1e-9, "classify: softmax row sum")
    let best = at(P, i, 0)
    let k = 0
    let j = 1
    while j < K
        if at(P, i, j) > best
            let best = at(P, i, j)
            let k = j
        end
        let j = j + 1
    end
    if k == at(labels, i, 0)
        let correct = correct + 1
    end
    let i = i + 1
end

let acc = correct / n
print "loss =", at(loss, 0, 0), " accuracy =", acc
assert(at(loss, 0, 0) <= target, "classify: target loss reached")
assert(acc >= 0.95, "classify: accuracy >= 0.95")
print "classify: ok"
