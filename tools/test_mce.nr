# tools/test_mce.nr — проверка v0.8 masked_crossentropy и её autograd.
# Маска (1,0): первая строка обучается, вторая (паддинг) не даёт градиента.
# Градиент сверяется со встроенным численным gradm (шаг 1e-5).

func f_mce(m)
    let yy = mat(2, 3, 1, 0, 0, 0, 1, 0)
    let kp = mat(2, 1, 1, 0)
    return masked_crossentropy(softmax(m), yy, kp)
end

# gradm ожидает скаляр на выходе функции
func s_mce(m)
    let l = f_mce(m)
    return at(l, 0, 0)
end

func assert_near(a, b, eps, name)
    let d = a - b
    if d < 0
        let d = -d
    end
    if d > eps
        print "MCE TEST FAIL:", name, "diff=", d
        exit(1)
    end
end

let m = mat(2, 3, 0.1, -0.2, 0.3, 0.4, 0.2, -0.1)
tape_start()
let loss = f_mce(m)
backward(loss, ones(1, 1))
let g = grad_of(m)
let ng = gradm("s_mce", m)

let i = 0
while i < rows(g)
    let j = 0
    while j < cols(g)
        assert_near(at(g, i, j), at(ng, i, j), 1e-6, "grad vs gradm")
        let j = j + 1
    end
    let i = i + 1
end

# Вторая строка полностью замаскирована: градиент обязан быть нулевым.
assert_near(at(g, 1, 0), 0, 1e-12, "masked row grad 0")
assert_near(at(g, 1, 1), 0, 1e-12, "masked row grad 1")
assert_near(at(g, 1, 2), 0, 1e-12, "masked row grad 2")
# loss = -ln(softmax(m)[0,0]) при маске (1,0)
if at(loss, 0, 0) <= 0
    print "MCE TEST FAIL: неположительный loss"
    exit(1)
end
print "MCE TEST OK loss=", at(loss, 0, 0)
