# bpe_probe.nr — F5.2 (исследование): частоты байт-пар на выборке корпуса.
# Read-only: ничего не меняет, только считает. Основа для решения по BPE.
# Usage: ni models/neiromantik/bpe_probe.nr [corpus] [sample_chars]
#   corpus       : по умолчанию kokan/data.books.next.txt
#   sample_chars : по умолчанию 300000 (берётся половина из начала и
#                  половина из середины корпуса — покрытие ru+en)
# Печатает: BPE_PROBE sample_chars=... sample_bytes=... byte_vocab=...
#   byte_expansion=... top10_share=... и top-10 пар с долями.
# Байтовый уровень (как GPT-2 BPE): UTF-8 байты 0..255, пары — матрица 256×256.

let path = "kokan/data.books.next.txt"
if argc() >= 1
    let path = arg(0)
end
let sample_n = 300000
if argc() >= 2
    let sample_n = tonum(arg(1))
end

let text = read_text(path)
let total = slen(text)
let half = floor(sample_n / 2)
if half > total
    let half = total
end
let mid = floor(total / 2)
if mid + half > total
    let mid = total - half
end
let s = strcat(substr(text, 0, half), substr(text, mid, half))
let nb = blen(s)

let counts = zeros(256, 256)
let seen = zeros(256, 1)
let i = 0
while i < nb
    let a = bchr(s, i)
    let seen = setat(seen, a, 0, 1)
    if i < nb - 1
        let b = bchr(s, i + 1)
        let counts = setat(counts, a, b, at(counts, a, b) + 1)
    end
    let i = i + 1
end
let bv = 0
let v = 0
while v < 256
    let bv = bv + at(seen, v, 0)
    let v = v + 1
end

let total_pairs = nb - 1
let top_sum = 0
let t = 0
while t < 10
    let idx = argmax(counts)
    let a = floor(idx / 256)
    let b = idx - a * 256
    let c = at(counts, a, b)
    let top_sum = top_sum + c
    # представление пары: печатный ASCII, целая UTF-8 буква (2 байта), иначе коды
    let repr = "<bytes>"
    if a >= 32
        if a <= 126
            if b >= 32
                if b <= 126
                    let repr = strcat(chr(a), chr(b))
                end
            end
        end
    end
    if a >= 194
        if a <= 223
            if b >= 128
                if b <= 191
                    let repr = chr((a - 192) * 64 + (b - 128))
                end
            end
        end
    end
    print "pair", t + 1, "(", a, ",", b, ") '", repr, "' count=", c, "share=", c / total_pairs
    let counts = setat(counts, a, b, 0)
    let t = t + 1
end

print "BPE_PROBE file=", path, "corpus_chars=", total, "sample_chars=", slen(s), "sample_bytes=", nb, "byte_vocab=", bv, "byte_expansion=", nb / slen(s), "top10_share=", top_sum / total_pairs
