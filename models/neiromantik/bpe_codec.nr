# bpe_codec.nr — F5.2, этап 2: encode/decode для byte-level BPE из bpe_train.nr.
#
# Usage: ni models/neiromantik/bpe_codec.nr [merges] [corpus] [sample_chars] [out_ids]
#   merges       — файл K строк "a b" (по умолчанию kokan/bpe.mergs)
#   corpus       — исходный текст (по умолчанию kokan/data.books.next.txt)
#   sample_chars — срез в символах (по умолчанию 2000; 0 = весь файл)
#   out_ids      — куда записать ID через пробел (по умолчанию kokan/bpe.ids)
#
# encode: стартовые ID = байты 0..255; merge k (строка k файла) склеивает
#         пару (a,b) в ID 256+k; проходы идут в порядке k, внутри прохода —
#         слева направо, несмежными вхождениями (как в GPT-2).
# decode: ID >= 256 рекурсивно разворачивается в пару; проверка — побайтовое
#         равенство с исходным срезом (roundtrip). Никаких builtin-ов нет.

func die(msg)
    print "BPE_CODEC FAIL: ", msg
    exit(1)
end

let mf = "kokan/bpe.mergs"
if argc() >= 1
    let mf = arg(0)
end
let corpus = "kokan/data.books.next.txt"
if argc() >= 2
    let corpus = arg(1)
end
let sample_n = 2000
if argc() >= 3
    let sample_n = tonum(arg(2))
end
let out_ids = "kokan/bpe.ids"
if argc() >= 4
    let out_ids = arg(3)
end

# --- разбор merges: K строк вида "a b" +
let raw = read_text(mf)
let nraw = blen(raw)
let pairs = zeros(1024, 2)
let K = 0
let i = 0
while i < nraw
    let ch = bchr(raw, i)
    if (ch < 48) + (ch > 57) > 0
        let i = i + 1
    end
    if (ch >= 48) + (ch <= 57) > 0
        let a = 0
        while i < nraw
            let ch = bchr(raw, i)
            if (ch < 48) + (ch > 57) > 0
                break
            end
            let a = a * 10 + ch - 48
            let i = i + 1
        end
        while i < nraw
            let ch = bchr(raw, i)
            if ch == 32
                let i = i + 1
                break
            end
            if ch == 10
                break
            end
            let i = i + 1
        end
        let b = 0
        while i < nraw
            let ch = bchr(raw, i)
            if (ch >= 48) + (ch <= 57) == 2
                let b = b * 10 + ch - 48
            end
            if ch == 10
                break
            end
            let i = i + 1
        end
        if K < 1024
            let pairs = setat(pairs, K, 0, a)
            let pairs = setat(pairs, K, 1, b)
            let K = K + 1
        end
        while i < nraw
            let ch = bchr(raw, i)
            if ch == 10
                let i = i + 1
                break
            end
            let i = i + 1
        end
    end
end
if K < 1
    die("merges file empty")
end
print "BPE_CODEC parsed K=", K, " p0=", at(pairs, 0, 0), ",", at(pairs, 0, 1), " pK=", at(pairs, K - 1, 0), ",", at(pairs, K - 1, 1)

let text = read_text(corpus)
if sample_n <= 0
    let sample_n = slen(text)
end
if sample_n > slen(text)
    let sample_n = slen(text)
end
let s = substr(text, 0, sample_n)
let nb = blen(s)
let V = 256 + K
let cur = zeros(nb, 1)
let i = 0
while i < nb
    let cur = setat(cur, i, 0, bchr(s, i))
    let i = i + 1
end
let len = nb

# --- encode: K проходов в порядке merge ---
let k = 0
while k < K
    let a = at(pairs, k, 0)
    let b = at(pairs, k, 1)
    let newid = 256 + k
    let w = 0
    let r = 0
    while r < len
        let take = 1
        if r < len - 1
            if at(cur, r, 0) == a
                if at(cur, r + 1, 0) == b
                    let cur = setat(cur, w, 0, newid)
                    let w = w + 1
                    let r = r + 2
                    let take = 0
                end
            end
        end
        if take == 1
            let cur = setat(cur, w, 0, at(cur, r, 0))
            let w = w + 1
            let r = r + 1
        end
    end
    let len = w
    let k = k + 1
end
let tokens = len
let ratio = nb / tokens
let nbig = 0
let dbgi = 0
while dbgi < tokens
    if at(cur, dbgi, 0) >= 256
        let nbig = nbig + 1
    end
    let dbgi = dbgi + 1
end
print "BPE_CODEC encode nb=", nb, " tokens=", tokens, " composite=", nbig
# копия закодированных ID до in-place декодирования
let enc = zeros(tokens, 1)
let i = 0
while i < tokens
    let enc = setat(enc, i, 0, at(cur, i, 0))
    let i = i + 1
end

# --- decode: разворачиваем составные ID до байтов ---
# ВАЖНО: один ID даёт два байта, поэтому писать надо в ОТДЕЛЬНЫЙ буфер —
# in-place компактация здесь перезаписала бы ещё не прочитанные позиции.
let rounds = 0
while 1
    let big = 0
    let i = 0
    while i < len
        if at(cur, i, 0) >= 256
            let big = 1
        end
        let i = i + 1
    end
    if big == 0
        break
    end
    let dec = zeros(nb, 1)
    let w = 0
    let r = 0
    while r < len
        let id = at(cur, r, 0)
        if id >= 256
            let mk = id - 256
            if mk >= K
                die("decode: id вне таблицы merge")
            end
            let dec = setat(dec, w, 0, at(pairs, mk, 0))
            let w = w + 1
            let dec = setat(dec, w, 0, at(pairs, mk, 1))
            let w = w + 1
            let r = r + 1
        else
            let dec = setat(dec, w, 0, id)
            let w = w + 1
            let r = r + 1
        end
    end
    let len = w
    let cur = dec
    let rounds = rounds + 1
    if rounds > 1024
        die("decode: слишком глубокое дерево merge")
    end
end

# --- roundtrip: побайтовое сравнение ---
print "BPE_CODEC decode len=", len, " rounds=", rounds
if len != nb
    die("roundtrip: длина не совпала")
end
let bad = 0
let i = 0
while i < nb
    if at(cur, i, 0) != bchr(s, i)
        let bad = bad + 1
    end
    let i = i + 1
end

# --- запись ID (для будущей интеграции в train.nr) ---
let idstr = ""
let i = 0
while i < tokens
    let id = at(enc, i, 0)
    if i > 0
        let idstr = strcat(idstr, " ")
    end
    let idstr = strcat(idstr, itos(id))
    let i = i + 1
end
let wids = write_text(out_ids, idstr)

print "BPE_CODEC merges=", mf, " K=", K, " chars=", sample_n, " bytes=", nb, " tokens=", tokens, " bytes_per_token=", ratio, " decode_rounds=", rounds, " bad_bytes=", bad, " ids=", out_ids
if bad == 0
    print "BPE_CODEC roundtrip=OK"
else
    die("roundtrip: байты разошлись")
end
