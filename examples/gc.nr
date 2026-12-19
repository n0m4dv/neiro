# neiro v0.3: арена переиспользования матриц (freem / освободить)

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

let a = zeros(2, 3)
let b = ones(2, 3)
print "a =", a
print "b =", b
let fa = freem(a)
let fb = освободить(b)
print "freem(a) =", fa
print "freem(b) =", fb

let c = zeros(2, 3)
let d = ones(2, 3)
print "c =", c
print "d =", d

assert(fa == 1, "gc: freem(a)")
assert(fb == 1, "gc: freem(b)")
let i = 0
while i < 2
    let j = 0
    while j < 3
        assert(at(c, i, j) == 0, "gc: reused block zeroed")
        assert(at(d, i, j) == 1, "gc: reused block initialized")
        let j = j + 1
    end
    let i = i + 1
end

# stress: mlive должен компактироваться после gc, иначе новые матрицы
# перестают регистрироваться (утечка после MLIVE_MAX=8192 аллокаций)
let n = 0
let lastf = 0
while n < 8300
    let sa = zeros(2, 2)
    let sb = zeros(2, 2)
    let lastf = gc()
    let n = n + 1
end
assert(lastf > 0, "gc: mlive compaction keeps tracking")
print "gc stress: last freed =", lastf
