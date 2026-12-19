# v0.7 long-context: smoke-тест tiled attention и matcap().
# Сравнивает attn(q,k,v) с эталоном matmul+softmax на T=513 (переход тайла 512).
# Вывод: "ATTN OK" при успехе; при расхождении падает через at() вне границ.

func anear(a, b, eps, name)
    let d = abs(a - b)
    if d > eps
        print "ASSERT FAIL:", name, a, b
        let m = zeros(1, 1)
        print at(m, 1, 1)
    end
end

if matcap() != 4294967296
    print "ASSERT FAIL: matcap", matcap()
    let m = zeros(1, 1)
    print at(m, 1, 1)
end

let n = 513
let q = zeros(n, 2)
let k = zeros(n, 2)
let v = zeros(n, 3)
let i = 0
while i < n
    let q = setat(q, i, 0, 1)
    let q = setat(q, i, 1, i*0.001)
    let k = setat(k, i, 0, 1)
    let k = setat(k, i, 1, (n-i)*0.001)
    let v = setat(v, i, 0, 1)
    let v = setat(v, i, 1, i*0.002)
    let v = setat(v, i, 2, (n-i)*0.003)
    let i = i + 1
end

let s = scalem(matmul(q, transpose(k)), 1/sqrt(2))
let p = softmax(s)
let ref = matmul(p, v)
let got = attn(q, k, v)

anear(rows(got), n, 0, "rows")
anear(cols(got), 3, 0, "cols")

let i = 0
while i < n
    let j = 0
    while j < 3
        anear(at(got, i, j), at(ref, i, j), 0.0000001, "attn value")
        let j = j + 1
    end
    let i = i + 1
end

# v0.7.0.3: B (число ключей) может не совпадать с T (число запросов).
# Именно так работает KV-кэш генерации: один новый токен смотрит на B
# предыдущих. Раньше в attn() вместо rows(k) брали rows(q): при T=1
# использовалась только первая строка кэша и ошибка молча оставалась.
let q1 = mat(1, 2, 1, 1)
let k1 = mat(5, 2, 1, 1, 2, 2, 10, 10, 3, 3, 4, 4)
let v1 = mat(5, 2, 1, 1, 20, 20, 100, 100, 30, 30, 40, 40)
let ref1 = matmul(softmax(scalem(matmul(q1, transpose(k1)), 1/sqrt(2))), v1)
let got1 = attn(q1, k1, v1)
anear(rows(got1), 1, 0, "kv rows")
anear(cols(got1), 2, 0, "kv cols")
anear(at(got1, 0, 0), at(ref1, 0, 0), 0.0000001, "kv value T=1 B=5")

# И на B=513 (переход тайла 512) с одним запросом.
let q2 = ones(1, 2)
let k2 = zeros(513, 2)
let v2 = zeros(513, 2)
let i = 0
while i < 513
    let k2 = setat(k2, i, 0, (i+1)*0.001)
    let k2 = setat(k2, i, 1, (i+1)*0.002)
    let v2 = setat(v2, i, 0, (i+1)*0.01)
    let v2 = setat(v2, i, 1, (i+1)*0.02)
    let i = i + 1
end
let ref2 = matmul(softmax(scalem(matmul(q2, transpose(k2)), 1/sqrt(2))), v2)
let got2 = attn(q2, k2, v2)
anear(at(got2, 0, 0), at(ref2, 0, 0), 0.0000001, "kv value T=1 B=513")

# v0.7.0.4: 4-й аргумент сужает видимую часть ключей. KV-кэш выделяется
# на cap строк заранее, но внимание должно идти только по заполненному префиксу.
let k3 = mat(7, 2, 1,1, 2,2, 10,10, 3,3, 4,4, 100,100, 200,200)
let v3 = mat(7, 2, 1,1, 20,20, 100,100, 30,30, 40,40, 500,500, 600,600)
let ref3 = matmul(softmax(scalem(matmul(q1, transpose(k1)), 1/sqrt(2))), v1)
let got3 = attn(q1, k3, v3, 5)
anear(rows(got3), 1, 0, "kv limit rows")
anear(at(got3, 0, 0), at(ref3, 0, 0), 0.0000001, "kv limit n=5")

print "ATTN OK"
