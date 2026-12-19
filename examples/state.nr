# neiro v0.3: снимок состояния (NRS1): переменные, матрицы, строки, ГПСЧ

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

let a = 42
let s = "состояние"
let m = random(2, 3, 1.0)
seed(12345)
let r = random(4, 1, 1.0)
let m0 = mean(m)
let r0 = mean(r)

print "a =", a
print "s =", s
print "m =", m
print "r =", r
assert(dump("kokan/state.nrs") == 1, "state: dump returns 1")

let a = 0
let s = ""
let m = zeros(1, 1)
let r = zeros(1, 1)
let restored = restore("kokan/state.nrs")
print "restore:", restored
print "a =", a
print "s =", s
print "m =", m
print "r =", r
print "после restore random =", random(1, 1, 1.0)

assert(restored == 1, "state: restore returns 1")
assert(a == 42, "state: number restored")
assert_str(s, "состояние", "state: string restored")
assert(rows(m) == 2, "state: matrix rows restored")
assert(cols(m) == 3, "state: matrix cols restored")
assert_near(mean(m), m0, 0, "state: matrix data restored")
assert(rows(r) == 4, "state: second matrix rows restored")
assert_near(mean(r), r0, 0, "state: second matrix data restored")
