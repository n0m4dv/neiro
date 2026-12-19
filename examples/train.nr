# neiro v0.3: обучение линейной регрессии y = 2x + 1 (T2)
# Метрика METRIC= — средняя квадратичная ошибка; меньше — лучше.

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

let n = 20
let x = zeros(n, 2)
let y = zeros(n, 1)
seed(99)
let noise = random(n, 1, 0.2)
let i = 0
while i < n
    let x = setat(x, i, 0, 1)
    let x = setat(x, i, 1, i / 10.0)
    let y = setat(y, i, 0, 2 * (i / 10.0) + 1 + at(noise, i, 0))
    let i = i + 1
end

seed(7)
let w = random(2, 1, 0.5)
let lr = 0.05
let loss = 0
let e = 0
while e < 800
    let p = matmul(x, w)
    let err = subm(p, y)
    let loss = mean(mulm(err, err))
    let grad = scalem(matmul(transpose(x), err), 2.0 / n)
    let w = subm(w, scalem(grad, lr))
    let e = e + 1
    if e % 100 == 0
        print "эпоха", e, "loss", loss
    end
end

print "веса:", w
print "ожидалось: 1 2"

assert(loss < 0.05, "train: final loss < 0.05")
assert_near(at(w, 0, 0), 1, 0.2, "train: weight 0 near 1")
assert_near(at(w, 1, 0), 2, 0.2, "train: weight 1 near 2")
print "METRIC=", loss
