# Первая программа на neiro — приветствие и мини-бенчмарк

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func assert_str(a, b, name)
    assert(streq(a, b), name)
end

func assert_near(a, b, eps, name)
    let d = a - b
    if d < 0
        let d = -d
    end
    assert(d <= eps, name)
end

print "Привет, neiro!"

let x = 6
let y = 7
print "x * y =", x * y

# скорость интерпретатора: сумма чисел 0..99999
let t0 = time()
let s = 0
let i = 0
while i < 100000
    let s = s + i
    let i = i + 1
end
print "сумма 0..99999 =", s
print "время цикла, сек:", time() - t0

assert(x * y == 42, "hello: x*y")
assert(s == 4999950000, "hello: sum 0..99999")
assert(time() >= t0, "hello: time monotonic")
