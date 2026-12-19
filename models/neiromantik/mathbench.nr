# neiromantik v0.002.0002: фиксированный held-out бенчмарк по математике.
# Проверяет не обученную char-модель напрямую, а весь inference-путь с
# нативным математическим инструментом (generate.nr, 10-й аргумент = 1).
# Корпус создаётся тем же neiro-native mathgen.nr с другим сидом и точным
# форматом "выражение=ответ" (без few-shot), поэтому все числа новые.
#
# Usage: ni models/neiromantik/mathbench.nr [model] [count] [seed] [strict]
#   model  : путь к чекпоинту (в tool-режиме веса не читаются; можно "-")
#   count  : число задач (по умолчанию 1500, 100 на раздел, 15 разделов)
#   seed   : сид генератора (по умолчанию 777013)
#   strict : 1 (по умолчанию) — выход 1, если точность < 100%

func mb_trim(s)
    let n = slen(s)
    while n > 0
        if schr(s, 0) != 32
            break
        end
        let s = substr(s, 1, slen(s) - 1)
        let n = slen(s)
    end
    while n > 0
        if schr(s, n - 1) != 32
            break
        end
        let s = substr(s, 0, n - 1)
        let n = slen(s)
    end
    return s
end

# последний '=': в строках вида "7x=21 x=3" разделитель ответа — второй.
func mb_last_eq(s)
    let p = -1
    let i = 0
    while i < slen(s)
        if schr(s, i) == 61
            let p = i
        end
        let i = i + 1
    end
    return p
end

func mb_first_line(s)
    let p = strfind(s, chr(10))
    if p < 0
        return mb_trim(s)
    end
    return mb_trim(substr(s, 0, p))
end

# id раздела mathgen.nr, чтобы печатать честную разбивку.
func mb_sec(e)
    if strfind(e, "d/dx") >= 0
        return 3
    end
    if strfind(e, "int ") == 0
        return 4
    end
    if strfind(e, "log(") == 0
        return 5
    end
    if strfind(e, "sqrt(") == 0
        return 2
    end
    if strfind(e, "sin(") >= 0
        return 5
    end
    if strfind(e, "cos(") >= 0
        return 5
    end
    if strfind(e, "lim(x->") == 0
        return 9
    end
    if slen(e) > 0
        if schr(e, 0) == 124
            return 10
        end
    end
    if strfind(e, "avg(") == 0
        return 11
    end
    if strfind(e, "(") >= 0
        return 13
    end
    if strfind(e, "% of ") >= 0
        return 7
    end
    if strfind(e, " x") >= 0
        return 6
    end
    if strfind(e, "+") >= 0
        if strfind(e, "/") >= 0
            return 8
        end
    end
    # 12: приоритеты — есть * или / вместе с + или - (без скобок)
    let hasmd = 0
    if strfind(e, "*") >= 0
        let hasmd = 1
    end
    if strfind(e, "/") >= 0
        let hasmd = 1
    end
    let haspm = 0
    if strfind(e, "+") >= 0
        let haspm = 1
    end
    if strfind(e, "-") >= 0
        let haspm = 1
    end
    if hasmd == 1
        if haspm == 1
            return 12
        end
    end
    # 14: унарный минус в начале или цепочка из двух вычитаний
    if slen(e) > 0
        if schr(e, 0) == 45
            return 14
        end
    end
    let m1 = strfind(e, "-")
    if m1 >= 0
        if strfind(substr(e, m1 + 1, slen(e) - m1 - 1), "-") >= 0
            return 14
        end
    end
    if strfind(e, "^") >= 0
        return 2
    end
    if strfind(e, "*") >= 0
        return 1
    end
    if strfind(e, "/") >= 0
        return 1
    end
    if strfind(e, "-") >= 0
        return 0
    end
    return 0
end

let model = "-"
let count = 1500
let seed = 777013
let strict = 1
if argc() >= 1
    let model = arg(0)
end
if argc() >= 2
    let count = tonum(arg(1))
    if count < 15
        let count = 15
    end
end
if argc() >= 3
    let seed = tonum(arg(2))
    if seed < 0
        let seed = 777013
    end
end
if argc() >= 4
    let strict = tonum(arg(3))
    if strict != 0
        let strict = 1
    end
end

let gen_path = "/tmp/neiromantik_mathbench_gen.txt"
let out_path = "/tmp/neiromantik_mathbench_out.txt"
let gencmd = strcat("./ni models/neiromantik/mathgen.nr ", gen_path)
let gencmd = strcat(gencmd, strcat(" ", itos(count)))
let gencmd = strcat(gencmd, strcat(" ", itos(seed)))
let gencmd = strcat(gencmd, " plain")
if exec(gencmd) != 0
    print "MATHBENCH FAIL: mathgen", gencmd
    exit(2)
end
let text = read_text(gen_path)

let c0 = 0
let c1 = 0
let c2 = 0
let c3 = 0
let c4 = 0
let c5 = 0
let c6 = 0
let c7 = 0
let c8 = 0
let c9 = 0
let c10 = 0
let c11 = 0
let c12 = 0
let c13 = 0
let c14 = 0
let n0 = 0
let n1 = 0
let n2 = 0
let n3 = 0
let n4 = 0
let n5 = 0
let n6 = 0
let n7 = 0
let n8 = 0
let n9 = 0
let n10 = 0
let n11 = 0
let n12 = 0
let n13 = 0
let n14 = 0
let right = 0
let total = 0
let pos = 0

while pos < slen(text)
    let rest = substr(text, pos, slen(text) - pos)
    let nl = strfind(rest, chr(10))
    let line = ""
    if nl < 0
        let line = mb_trim(rest)
        let pos = slen(text)
    else
        let line = mb_trim(substr(rest, 0, nl))
        let pos = pos + nl + 1
    end
    if slen(line) > 0
        let eq = mb_last_eq(line)
        if eq >= 0
            let expr = substr(line, 0, eq)
            let expected = mb_trim(substr(line, eq + 1, slen(line) - eq - 1))
            let prompt = strcat(expr, "=")
            exec(strcat("rm -f ", out_path))
            let cmd = strcat("./ni models/neiromantik/generate.nr ", model)
            let cmd = strcat(cmd, " '")
            let cmd = strcat(cmd, prompt)
            let cmd = strcat(cmd, "' 0 0 0 0 -1 0 8 1 > ")
            let cmd = strcat(cmd, out_path)
            let cmd = strcat(cmd, " 2>/dev/null")
            if exec(cmd) == 0
                let got = mb_first_line(read_text(out_path))
                let want = strcat(prompt, expected)
                let ok = 0
                if streq(got, want) == 1
                    let ok = 1
                    let right = right + 1
                end
                let total = total + 1
                let sec = mb_sec(expr)
                if sec == 0
                    let c0 = c0 + ok
                    let n0 = n0 + 1
                end
                if sec == 1
                    let c1 = c1 + ok
                    let n1 = n1 + 1
                end
                if sec == 2
                    let c2 = c2 + ok
                    let n2 = n2 + 1
                end
                if sec == 3
                    let c3 = c3 + ok
                    let n3 = n3 + 1
                end
                if sec == 4
                    let c4 = c4 + ok
                    let n4 = n4 + 1
                end
                if sec == 5
                    let c5 = c5 + ok
                    let n5 = n5 + 1
                end
                if sec == 6
                    let c6 = c6 + ok
                    let n6 = n6 + 1
                end
                if sec == 7
                    let c7 = c7 + ok
                    let n7 = n7 + 1
                end
                if sec == 8
                    let c8 = c8 + ok
                    let n8 = n8 + 1
                end
                if sec == 9
                    let c9 = c9 + ok
                    let n9 = n9 + 1
                end
                if sec == 10
                    let c10 = c10 + ok
                    let n10 = n10 + 1
                end
                if sec == 11
                    let c11 = c11 + ok
                    let n11 = n11 + 1
                end
                if sec == 12
                    let c12 = c12 + ok
                    let n12 = n12 + 1
                end
                if sec == 13
                    let c13 = c13 + ok
                    let n13 = n13 + 1
                end
                if sec == 14
                    let c14 = c14 + ok
                    let n14 = n14 + 1
                end
                if ok == 0
                    print "MATHBENCH WRONG want=", want, " got=", got
                end
            else
                print "MATHBENCH FAIL: generate", cmd
                exit(3)
            end
        end
    end
end

if total < 1
    print "MATHBENCH FAIL: no tasks"
    exit(4)
end
let acc = right / total
print "MATHBENCH section=0 add/sub right=", c0, "/", n0
print "MATHBENCH section=1 mul/div right=", c1, "/", n1
print "MATHBENCH section=2 powers/sqrt right=", c2, "/", n2
print "MATHBENCH section=3 derivative right=", c3, "/", n3
print "MATHBENCH section=4 integral right=", c4, "/", n4
print "MATHBENCH section=5 log/trig right=", c5, "/", n5
print "MATHBENCH section=6 linear right=", c6, "/", n6
print "MATHBENCH section=7 percent right=", c7, "/", n7
print "MATHBENCH section=8 fractions right=", c8, "/", n8
print "MATHBENCH section=9 limit right=", c9, "/", n9
print "MATHBENCH section=10 determinant right=", c10, "/", n10
print "MATHBENCH section=11 average right=", c11, "/", n11
print "MATHBENCH section=12 precedence right=", c12, "/", n12
print "MATHBENCH section=13 brackets right=", c13, "/", n13
print "MATHBENCH section=14 unary/chains right=", c14, "/", n14
print "MATHBENCH accuracy=", acc, " right=", right, " total=", total, " seed=", seed, " count=", count
if strict == 1
    if acc < 1
        exit(1)
    end
end
exit(0)
