# neiro v0.2: сохранение и загрузка весов (T2/T4), внешние команды
# Формат файла весов NRW1: "NRW1" | rows | cols | doubles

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

let w = random(4, 3, 0.5)
let path = "kokan/demo_weights.nrw"

let saved = save(w, path)
print "сохраняю веса:", saved
let v = load(path)
print "загружено:", v
print "среднее до:", mean(w), " после:", mean(v)

# exec: выполнить внешнюю команду и получить код возврата
let rc = exec("mkdir -p kokan && echo weights-ok")
print "exec rc =", rc

assert(saved == 1, "weights: save returns 1")
assert(rows(v) == 4, "weights: loaded rows")
assert(cols(v) == 3, "weights: loaded cols")
assert_near(mean(v), mean(w), 0, "weights: loaded mean")
let i = 0
while i < 4
    let j = 0
    while j < 3
        assert_near(at(v, i, j), at(w, i, j), 0, "weights: loaded element")
        let j = j + 1
    end
    let i = i + 1
end
assert(rc == 0, "weights: exec rc")
