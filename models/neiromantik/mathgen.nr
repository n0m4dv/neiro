# neiromantik v0.002.0002: генератор математического корпуса (neiro-native, детерминированный).
# Учит nano «простой, высшей и всей доступной» математике по указанию promt.txt 2026-11-17.
# Новые тексты создаются намеренно (в отличие от прошлого выбора «только код»):
# теперь это прямое требование пользователя. Выход — отдельный файл, data.txt не трогается.
#
# Usage: ni models/neiromantik/mathgen.nr [out.txt] [count] [seed] [mode]
#   out.txt : куда писать (по умолчанию kokan/math_corpus.txt)
#   count   : число задач (по умолчанию 400; детерминированное распределение по разделам)
#   seed    : сид LCG (по умолчанию 20261117; новый сид = независимый held-out набор)
#   mode    : qa (по умолчанию) | plain ("выражение=ответ", без few-shot)
# Формат строки: "Q: <вопрос> A: <ответ>" — компактные целые/дроби, один few-shot пример.
#
# Разделы (sec = i % 15):
#   0 сложение/вычитание  1 умножение/деление  2 степени/корни
#   3 производные         4 интегралы          5 логарифмы/тригонометрия
#   6 линейные уравнения  7 проценты           8 дроби
#   9 пределы            10 детерминант 2x2   11 среднее арифметическое
#   12 приоритеты (a+b*c, a*b-c)  13 скобки ((a+b)*c, a*(b-c))
#   14 унарный минус/цепочки (-a+b, a-b-c)
# Ответы разделов 12–14 вычисляются напрямую в коде генератора (не парсером
# generate.nr) — эталон независим от проверяемого решателя.

let out_path = "kokan/math_corpus.txt"
if argc() >= 1
    let out_path = arg(0)
end
let count = 400
if argc() >= 2
    let count = tonum(arg(1))
    if count < 1
        let count = 1
    end
end
let seed = 20261117
if argc() >= 3
    let seed = tonum(arg(2))
    if seed < 0
        let seed = 20261117
    end
end
let mode = "qa"
if argc() >= 4
    let mode = arg(3)
    if streq(mode, "plain") == 0
        let mode = "qa"
    end
end

# простой LCG: детерминированный PRNG без обращения к random() (та даёт матрицу).
# Функции в .nr не видят глобалы, поэтому генератор — инлайн в цикле (st обновляется
# на каждой задаче).
let st = seed

# форматирование числа без хвостовых нулей (tosstr даёт 6 знаков)
func num(x)
    # pow() считается как exp(b*ln(a)) — возможна погрешность ~1e-6;
    # округляем до 4 знаков, затем снимаем хвостовые нули.
    let x = round(x * 10000) / 10000
    let s = tostr(x)
    while slen(s) > 0
        let last = substr(s, slen(s) - 1, 1)
        if streq(last, "0") == 0
            break
        end
        let s = substr(s, 0, slen(s) - 1)
    end
    if slen(s) > 0
        let c = substr(s, slen(s) - 1, 1)
        if streq(c, ".") == 1
            let s = substr(s, 0, slen(s) - 1)
        end
    end
    if slen(s) == 0
        let s = "0"
    end
    return s
end

# plain-режим: убрать "?" из "31+90=?" и оставить "31+90=" + ответ.
func plain_q(q)
    # few-shot префикс отделён "; " (детерминант использует ";" без пробела)
    let p = strfind(q, "; ")
    while p >= 0
        let q = substr(q, p + 2, slen(q) - p - 2)
        let p = strfind(q, "; ")
    end
    let n = slen(q)
    if n > 0
        if streq(substr(q, n - 1, 1), "?") == 1
            let q = substr(q, 0, n - 1)
        end
    end
    # привести "d/dx x^4 = " к "d/dx x^4=" (как в прежнем plain-корпусе)
    let p = strfind(q, " = ")
    while p >= 0
        let q = strcat(substr(q, 0, p), strcat("=", substr(q, p + 3, slen(q) - p - 3)))
        let p = strfind(q, " = ")
    end
    let p = strfind(q, "= ")
    while p >= 0
        let q = strcat(substr(q, 0, p + 1), substr(q, p + 2, slen(q) - p - 2))
        let p = strfind(q, "= ")
    end
    let p = strfind(q, " =")
    while p >= 0
        let q = strcat(substr(q, 0, p), substr(q, p + 2, slen(q) - p - 2))
        let p = strfind(q, " =")
    end
    return q
end

let out = ""
let i = 0
while i < count
    let sec = i % 15
    # переключатель подветви внутри секции: не зависит от чётности i (иначе
    # sec=1 всегда даёт деление, sec=2 — только степень, sec=5 — только trig)
    let alt = floor(i / 15) % 2
    # три инлайн-CDR из LCG: r1,r2,r3 в [0,1)
    let st = (st * 1103515245 + 12345) % 2147483648
    let r1 = st / 2147483648
    let st = (st * 1103515245 + 12345) % 2147483648
    let r2 = st / 2147483648
    let st = (st * 1103515245 + 12345) % 2147483648
    let r3 = st / 2147483648
    let a = 2 + floor(r1 * 11)
    let b = 2 + floor(r2 * 11)
    if a > 12
        let a = 12
    end
    if b > 12
        let b = 12
    end
    let q = ""
    let ans = ""

    # 0: сложение/вычитание
    if sec == 0
        let x = 1 + floor(r1 * 99)
        let y = 1 + floor(r2 * 99)
        if x > 99
            let x = 99
        end
        if y > 99
            let y = 99
        end
        if alt == 0
            let q = strcat("2+2=4; ", strcat(itos(x), strcat("+", strcat(itos(y), "=?"))))
            let ans = itos(x + y)
        else
            let q = strcat("10-3=7; ", strcat(itos(x + y), strcat("-", strcat(itos(y), "=?"))))
            let ans = itos(x)
        end
    end

    # 1: умножение/деление (точные)
    if sec == 1
        let q = strcat("3*4=12; ", strcat(itos(a), strcat("*", strcat(itos(b), "=?"))))
        let ans = itos(a * b)
        if alt == 1
            let q = strcat("12/4=3; ", strcat(itos(a * b), strcat("/", strcat(itos(a), "=?"))))
            let ans = itos(b)
        end
    end

    # 2: степени/корни
    if sec == 2
        let n = 2 + floor(r3 * 4)
        if n > 5
            let n = 5
        end
        if alt == 0
            let q = strcat("2^3=8; ", strcat(itos(a), strcat("^", strcat(itos(n), "=?"))))
            let pwv = pow(a, n)
            let ans = num(pwv)
        else
            let sq = a * a
            let qhead = strcat("sqrt(", itos(sq))
            let q = strcat("sqrt(9)=3; ", strcat(qhead, ")=?"))
            let ans = itos(a)
        end
    end

    # 3: производная степени d/dx x^n = n*x^(n-1)
    if sec == 3
        let n = 2 + floor(r3 * 5)
        if n > 6
            let n = 6
        end
        let q = strcat("d/dx x^3 = 3x^2; d/dx x^", strcat(itos(n), " = ?"))
        let m = n - 1
        let ans = strcat(itos(n), strcat("x^", itos(m)))
    end

    # 4: интеграл степени int x^n dx = x^(n+1)/(n+1)
    if sec == 4
        let n = 1 + floor(r3 * 5)
        if n > 5
            let n = 5
        end
        let q = strcat("int x^2 dx = x^3/3; int x^", strcat(itos(n), " dx = ?"))
        let m = n + 1
        let ans = strcat("x^", strcat(itos(m), strcat("/", itos(m))))
    end

    # 5: логарифмы/тригонометрия (табличные значения)
    if sec == 5
        let q = "log(1)=0; log(10)=1; log(1000)=?"
        let ans = "3"
        if alt == 1
            let q = "sin(0)=0; cos(0)=1; sin(90)=1; cos(90)=?"
            let ans = "0"
        end
    end

    # 6: линейное уравнение k*x = v -> x = v/k (k делит v)
    if sec == 6
        let k = 2 + floor(r1 * 8)
        if k > 9
            let k = 9
        end
        let root = 2 + floor(r2 * 8)
        if root > 9
            let root = 9
        end
        let v = k * root
        let qhead = strcat(itos(k), "x=")
        let qtail = strcat(qhead, itos(v))
        let q = strcat("2x=10 x=5; ", strcat(qtail, " x=?"))
        let ans = itos(root)
    end

    # 7: проценты (круглые значения)
    if sec == 7
        let base = 20 + floor(r1 * 8) * 20
        let p = 25 + floor(r2 * 3) * 25
        if p > 75
            let p = 75
        end
        let res = (base * p) / 100
        let q = strcat("50% of 20=10; ", strcat(itos(p), strcat("% of ", strcat(itos(base), "=?"))))
        let ans = num(res)
    end

    # 8: сложение дробей с одинаковым знаменателем
    if sec == 8
        let den = 3 + floor(r1 * 5)
        if den > 7
            let den = 7
        end
        let p1 = 1 + floor(r2 * (den - 1))
        if p1 >= den
            let p1 = den - 1
        end
        let p2 = 1 + floor(r3 * (den - 1))
        if p2 >= den
            let p2 = den - 1
        end
        let q = strcat("1/4+1/4=1/2; ", strcat(itos(p1), strcat("/", strcat(itos(den), strcat("+", strcat(itos(p2), strcat("/", strcat(itos(den), "=?"))))))))
        # сокращение дроби через встроенный gcd() ядра neiro
        let nu = p1 + p2
        let de = den
        let g = gcd(nu, de)
        if g > 1
            let nu = nu / g
            let de = de / g
        end
        let ans = strcat(itos(nu), strcat("/", itos(de)))
    end

    # 9: предел линейной функции lim(x->c) k*x = k*c
    if sec == 9
        let k = 2 + floor(r1 * 6)
        if k > 7
            let k = 7
        end
        let c = 2 + floor(r2 * 8)
        if c > 9
            let c = 9
        end
        let q = strcat("lim(x->1)2x=2; lim(x->", strcat(itos(c), strcat(")", strcat(itos(k), "x=?"))))
        let ans = itos(k * c)
    end

    # 10: детерминант диагональной матрицы 2x2
    if sec == 10
        let x = 2 + floor(r1 * 8)
        let y = 2 + floor(r2 * 8)
        if x > 9
            let x = 9
        end
        if y > 9
            let y = 9
        end
        let q = strcat("|1 0;0 2|=2; |", strcat(itos(x), strcat(" 0;0 ", strcat(itos(y), "|=?"))))
        let ans = itos(x * y)
    end

    # 11: среднее арифметическое трёх чисел
    if sec == 11
        let x = 1 + floor(r1 * 9)
        let y = 1 + floor(r2 * 9)
        let z = x + y + floor(r3 * 3)
        let q = strcat("avg(2,4)=3; avg(", strcat(itos(x), strcat(",", strcat(itos(y), strcat(",", strcat(itos(z), ")=?"))))))
        let ans = num((x + y + z) / 3)
    end

    # 12: приоритеты операций (ответ считается напрямую, не парсером)
    if sec == 12
        let c = 2 + floor(r3 * 11)
        if c > 12
            let c = 12
        end
        if alt == 0
            let q = strcat("2+3*4=14; ", strcat(itos(a), strcat("+", strcat(itos(b), strcat("*", strcat(itos(c), "=?"))))))
            let ans = itos(a + b * c)
        else
            let q = strcat("2*3-4=2; ", strcat(itos(a), strcat("*", strcat(itos(b), strcat("-", strcat(itos(c), "=?"))))))
            let ans = itos(a * b - c)
        end
    end

    # 13: скобки
    if sec == 13
        let c = 2 + floor(r3 * 11)
        if c > 12
            let c = 12
        end
        if alt == 0
            let q = strcat("(2+3)*4=20; ", strcat("(", strcat(itos(a), strcat("+", strcat(itos(b), strcat(")*", strcat(itos(c), "=?")))))))
            let ans = itos((a + b) * c)
        else
            let q = strcat("2*(5-3)=4; ", strcat(itos(a), strcat("*(", strcat(itos(b), strcat("-", strcat(itos(c), ")=?"))))))
            let ans = itos(a * (b - c))
        end
    end

    # 14: унарный минус и левоассоциативные цепочки
    if sec == 14
        let c = 2 + floor(r3 * 11)
        if c > 12
            let c = 12
        end
        if alt == 0
            let q = strcat("-2+5=3; ", strcat("-", strcat(itos(a), strcat("+", strcat(itos(b), "=?")))))
            let ans = itos(b - a)
        else
            let q = strcat("10-2-3=5; ", strcat(itos(a), strcat("-", strcat(itos(b), strcat("-", strcat(itos(c), "=?"))))))
            let ans = itos(a - b - c)
        end
    end

    if streq(mode, "plain") == 1
        let out = strcat(out, strcat(plain_q(q), strcat(ans, chr(10))))
    else
        let out = strcat(out, strcat("Q: ", strcat(q, strcat(" A: ", strcat(ans, chr(10))))))
    end
    let i = i + 1
end

write_text(out_path, out)
print "mathgen: out=", out_path, " tasks=", count, " chars=", slen(out)
