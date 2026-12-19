# neiro v0.4 G2: обучение сети 2-2-1 на функции XOR (reverse-mode autograd)
# X — входы (4 примера по 2 признака), Y — целевые выходы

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

let X = mat(4, 2,  0,0,  0,1,  1,0,  1,1)
let Y = mat(4, 1,  0, 1, 1, 0)
let s = seed(12345)   # детерминированный ГПСЧ для воспроизводимых тестов

# инициализация весов и смещений
let W1 = random(2, 2, 1.0)
let W2 = random(2, 1, 1.0)
let B1 = zeros(1, 2)
let B2 = zeros(1, 1)

let eta = 0.5      # скорость обучения
let n   = 4        # размер батча
let O   = zeros(4, 1)
let target = 1e-4  # заданный loss для замера «время до loss»
let max_epoch = 50000
let loss = 1
let epoch = 0
let t0 = time()

while epoch < max_epoch
    # прямой проход: лента записывает операции
    tape_start()
    let Z1 = addm(matmul(X, W1), matmul(ones(4, 1), B1))
    let H1 = tanhm(Z1)
    let Z2 = addm(matmul(H1, W2), matmul(ones(4, 1), B2))
    let O  = tanhm(Z2)

    # loss = (1/n) * sum((O-Y)^2); обратный проход по ленте
    let E = subm(O, Y)
    let L = scalem(mulm(E, E), 1 / n)
    let loss = mean(mulm(E, E))
    backward(L, ones(4, 1))

    # шаг градиента
    let W1 = subm(W1, scalem(grad_of(W1), eta))
    let W2 = subm(W2, scalem(grad_of(W2), eta))
    let B1 = subm(B1, scalem(grad_of(B1), eta))
    let B2 = subm(B2, scalem(grad_of(B2), eta))

    let epoch = epoch + 1
    if loss <= target
        break
    end
end
print "RESULT xor target=", target, " loss=", loss, " epoch=", epoch, " time=", time() - t0

print "Обучение завершено. Предсказания:"
let i = 0
while i < 4
    print at(X, i, 0), at(X, i, 1), "->", at(O, i, 0)
    assert_near(at(O, i, 0), at(Y, i, 0), 0.02, "xor: prediction")
    let i = i + 1
end
