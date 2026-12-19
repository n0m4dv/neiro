# neiro v0.2: пользовательские функции, рекурсия, break, строки, 1e-3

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

func square(x)
    return x * x
end

func fact(n)
    if n <= 1
        return 1
    end
    return n * fact(n - 1)
end

func makecol(n, v)
    let m = zeros(n, 1)
    let i = 0
    while i < n
        let m = setat(m, i, 0, v)
        let i = i + 1
    end
    return m
end

func dot(a, b)
    let s = 0
    let i = 0
    while i < rows(a)
        let s = s + at(a, i, 0) * at(b, i, 0)
        let i = i + 1
    end
    return s
end

let total = 0
let i = 0
while 1
    if i >= 5
        break
    end
    let total = total + square(i)
    let i = i + 1
end
print "сумма квадратов 0..4 =", total
print "fact(10) =", fact(10)
print "dot =", dot(makecol(3, 2), makecol(3, 5))
print "научная нотация: 1e-3 + 2.5e-3 =", 1e-3 + 2.5e-3

assert(total == 30, "functions: sum of squares 0..4")
assert(fact(10) == 3628800, "functions: fact(10)")
assert(dot(makecol(3, 2), makecol(3, 5)) == 30, "functions: dot")
assert_near(1e-3 + 2.5e-3, 0.0035, 1e-12, "functions: scientific notation")
assert_str(нейро("neiro"), "_NAZ1_ndn4n8nhne", "functions: naz in string arg")

# --- G1: UTF-8 строки: индексы — кодовые точки, не байты ---
let u = "привет"
assert(slen(u) == 6, "utf8: slen counts chars")
assert(slen("hello") == 5, "utf8: ascii slen")
assert(slen("Ёж") == 2, "utf8: yo/caps slen")
assert(slen("") == 0, "utf8: empty slen")
assert(schr("A", 0) == 65, "utf8: schr ascii")
assert(schr(u, 0) == 1087, "utf8: schr first RU")
assert(schr(u, 5) == 1090, "utf8: schr last RU")
assert(schr("ё", 0) == 1105, "utf8: schr yo")
assert(schr(u, 6) == 0, "utf8: schr out of range")
assert_str(substr(u, 1, 3), "рив", "utf8: substr by chars")
assert_str(substr(u, 0, 100), u, "utf8: substr clamps len")
assert_str(substr(u, -2, 3), "при", "utf8: substr clamps start")
assert_str(substr(u, 2, -1), "", "utf8: substr negative len")
assert_str(strcat("при", "вет"), u, "utf8: strcat")
assert(strfind(u, "вет") == 3, "utf8: strfind char index")
assert(strfind(u, "x") == -1, "utf8: strfind missing")
assert(strfind(u, "") == 0, "utf8: strfind empty")
assert(strcmp("а", "б") == -1, "utf8: strcmp order")
assert(streq(u, "привет") == 1, "utf8: streq")
assert(blen(u) == 12, "utf8: blen bytes")
assert(bchr(u, 0) == 208, "utf8: bchr first byte")
assert(bchr(u, 1) == 191, "utf8: bchr continuation")
assert_str(substr("Ёж, Я.", 0, 1), "Ё", "utf8: substr yo")
assert(slen(нейро("Привет")) == 20, "utf8: NAZ output is ascii")
