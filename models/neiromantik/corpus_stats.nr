# neiromantik v0.002.0002: измеримые показатели «насыщенности» корпуса (read-only).
# Ничего не меняет и не добавляет данных — только считает по уже существующему
# корпусу, чтобы рекомендации по расширению были с числами/знаменателем.
# Usage: ni models/neiromantik/corpus_stats.nr [data.txt]
#   data : по умолчанию models/neiromantik/data.txt
# Печатает: CORPUS_STATS chars=... lines=... nonblank=... blanks=... uniq_lines=...
#   dup_lines=... dup_ratio=... avg_line=... vocab=... type_token_ratio=...
#
# dup_ratio = dup_lines / nonblank (доля точных повторов строк)
# type_token_ratio = vocab / chars (разнообразие символов на символ) — чем ниже,
#   тем больше повторяемость; для char-LM это грубый, но честный индикатор.
#
# v0.6.6: весь проход по тексту идёт через нативный `codepoints(s)` (один проход
# по байтам -> матрица n×1) и `at(cps,i,0)` (O(1)). Раньше каждый `schr(s,i)`
# заново сканировал строку с начала (utf8_len + utf8_char_off), из-за чего
# цикл по символам был O(n^2): 278k символов -> 449 с, 2.31M -> ~8.5 ч.
# vocab считается битовой картой по коду символа (0..0x10FFFF), uniq_lines —
# двумя независимыми хеш-битовыми множествами (2^22 корзин каждое).
# Формат вывода и семантика счётчиков не изменились.

let in_path = "models/neiromantik/data.txt"
if argc() >= 1
    let in_path = arg(0)
end
let text = read_text(in_path)
let cps = codepoints(text)          # O(n), одна аллокация n×1
let n = rows(cps)

# уникальные символы (vocab) — тот же словарь, что строит train.nr
let VMAP = 1114112                 # Unicode: 0..0x10FFFF
let vseen = zeros(VMAP, 1)
let vocab = 0
let i = 0
while i < n
    let cp = at(cps, i, 0)
    if at(vseen, cp, 0) == 0
        let vseen = setat(vseen, cp, 0, 1)
        let vocab = vocab + 1
    end
    let i = i + 1
end

# два независимых битовых множества хешей строк (2^22 = 4 194 304 корзины)
let HMASK = 4194304
let seen1 = zeros(4194304, 1)
let seen2 = zeros(4194304, 1)

let lines = 0
let nonblank = 0
let blanks = 0
let uniq_lines = 0
let dups = 0
let ls = 0
let i = 0
while i <= n
    let is_break = 0
    if i >= n
        let is_break = 1
    else
        if at(cps, i, 0) == 10
            let is_break = 1
        end
    end
    if is_break == 1
        let le = i                  # конец строки в cps (исключительно)
        if (i < n) + (le > ls) > 0
            let lines = lines + 1
            # обрезка ведущих/ведомых пробелов, табуляций и CR (как раньше)
            let ts = ls
            while ts < le
                let c = at(cps, ts, 0)
                if (c == 32) + (c == 9) + (c == 13) > 0
                    let ts = ts + 1
                else
                    break
                end
            end
            let te = le
            while te > ts
                let c = at(cps, te - 1, 0)
                if (c == 32) + (c == 9) + (c == 13) > 0
                    let te = te - 1
                else
                    break
                end
            end
            if te == ts
                let blanks = blanks + 1
            else
                let nonblank = nonblank + 1
                # FNV-подобные хеши по кодовым точкам; произведение остаётся
                # < 2^40, точность float64 более чем достаточна
                let h1 = 0
                let h2 = 1
                let k = ts
                while k < te
                    let cp = at(cps, k, 0)
                    let h1 = (h1 * 16777619 + cp + 1) % HMASK
                    let h2 = (h2 * 1000003 + cp * 31 + 17) % HMASK
                    let k = k + 1
                end
                let b1 = at(seen1, h1, 0)
                let b2 = at(seen2, h2, 0)
                if (b1 == 1) + (b2 == 1) == 2
                    let dups = dups + 1
                else
                    let uniq_lines = uniq_lines + 1
                    let seen1 = setat(seen1, h1, 0, 1)
                    let seen2 = setat(seen2, h2, 0, 1)
                end
            end
        end
        let ls = i + 1
    end
    let i = i + 1
end

let avg_line = 0
if nonblank > 0
    let avg_line = floor(n / nonblank)
end
let dup_ratio = 0
if nonblank > 0
    let dup_ratio = dups / nonblank
end
let ttr = 0
if n > 0
    let ttr = vocab / n
end
print "CORPUS_STATS file=", in_path, " chars=", n, " lines=", lines, " nonblank=", nonblank, " blanks=", blanks, " uniq_lines=", uniq_lines, " dup_lines=", dups, " dup_ratio=", dup_ratio, " avg_line=", avg_line, " vocab=", vocab, " type_token_ratio=", ttr
