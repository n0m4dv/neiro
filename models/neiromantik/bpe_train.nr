# bpe_train.nr — F5.2, этап 1: наивный byte-level BPE merge-тренер.
# Вход: корпус, выход: <out> (K строк "a b" — ID склеиваемых токенов)
# и <out>.stats (параметры, контрольные точки времени).
# Usage: ni models/neiromantik/bpe_train.nr [corpus] [sample_chars] [K] [out]
#   corpus       — по умолчанию kokan/data.books.next.txt
#   sample_chars — по умолчанию 200000 (половина из начала + половина
#                  из середины корпуса, как в bpe_probe.nr)
#   K            — число merge (по умолчанию 512)
#   out          — kokan/bpe.merges
#
# Алгоритм (честный, без ускорений): на каждой итерации считаем частоты
# ВСЕХ пар текущей сегментации (O(len) вызовов at/setat), берём argmax,
# применяем пару слева направо несмежными вхождениями. IDs 0..255 — байты,
# 256+k — результат k-го merge. Никаких builtin-ов не добавляет: решение
# по L3 принимается по замеру времени итерации, а не заранее.

func brepr(a, b)
    let s = "<bytes>"
    if a >= 32
        if a <= 126
            if b >= 32
                if b <= 126
                    let s = strcat(chr(a), chr(b))
                end
            end
        end
    end
    if a >= 194
        if a <= 223
            if b >= 128
                if b <= 191
                    let s = chr((a - 192) * 64 + (b - 128))
                end
            end
        end
    end
    return s
end

let corpus = "kokan/data.books.next.txt"
if argc() >= 1
    let corpus = arg(0)
end
let sample_n = 200000
if argc() >= 2
    let sample_n = tonum(arg(1))
end
let K = 512
if argc() >= 3
    let K = tonum(arg(2))
end
let out = "kokan/bpe.merges"
if argc() >= 4
    let out = arg(3)
end

let t0 = time()
let text = read_text(corpus)
let total = slen(text)
if total < 2
    print "BPE_TRAIN corpus too short"
    exit(1)
end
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
if nb < 2
    print "BPE_TRAIN sample too short"
    exit(1)
end

# байтовая матрица текущей сегментации: cur[0..len-1] — ID токенов
let cur = zeros(nb, 1)
let i = 0
while i < nb
    let cur = setat(cur, i, 0, bchr(s, i))
    let i = i + 1
end
let len = nb
let V = 256 + K
let nl = chr(10)
let merges = ""
let stats = strcat("# bpe_train: corpus=", corpus)
let stats = strcat(stats, " sample_n=")
let stats = strcat(stats, itos(sample_n))
let stats = strcat(stats, " sample_bytes=")
let stats = strcat(stats, itos(nb))
let stats = strcat(stats, " K=")
let stats = strcat(stats, itos(K))
let stats = strcat(stats, nl)
let t_build = time() - t0

let k = 0
while k < K
    let ti = time()
    if k > 0
        let freed = freem(P)
    end
    let P = zeros(V, V)
    let i = 0
    while i < len - 1
        let a = at(cur, i, 0)
        let b = at(cur, i + 1, 0)
        let P = setat(P, a, b, at(P, a, b) + 1)
        let i = i + 1
    end
    let t_count = time() - ti
    let ti2 = time()
    let idx = argmax(P)
    let a = floor(idx / V)
    let b = idx - a * V
    let c = at(P, a, b)
    if c < 1
        let stats = strcat(stats, strcat("no pairs left at k=", itos(k + 1), nl))
        break
    end
    let newid = 256 + k

    # in-place компактация: w <= r, перезапись уже прочитанных позиций безопасна
    let w = 0
    let r = 0
    let applied = 0
    while r < len
        let take = 1
        if r < len - 1
            if at(cur, r, 0) == a
                if at(cur, r + 1, 0) == b
                    let cur = setat(cur, w, 0, newid)
                    let w = w + 1
                    let r = r + 2
                    let take = 0
                    let applied = applied + 1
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
    let t_apply = time() - ti2

    let line = strcat(itos(a), strcat(" ", strcat(itos(b), nl)))
    let merges = strcat(merges, line)

    let milestone = 0
    if k < 5
        let milestone = 1
    end
    if (k + 1) % 32 == 0
        let milestone = 1
    end
    if k == K - 1
        let milestone = 1
    end
    if milestone == 1
        let ratio = nb / len
        print "BPE_MERGE k=", k + 1, " pair=", a, ",", b, " '", brepr(a, b), "' freq=", c, " applied=", applied, " len=", len, " bytes_per_token=", ratio, " count_s=", t_count, " apply_s=", t_apply, " iter_s=", time() - ti, " total_s=", time() - t0
        let st = strcat("k=", itos(k + 1))
        let st = strcat(st, " pair=")
        let st = strcat(st, itos(a))
        let st = strcat(st, ",")
        let st = strcat(st, itos(b))
        let st = strcat(st, " freq=")
        let st = strcat(st, itos(c))
        let st = strcat(st, " len=")
        let st = strcat(st, itos(len))
        let st = strcat(st, " bytes_per_token=")
        let st = strcat(st, tostr(ratio))
        let st = strcat(st, " iter_s=")
        let st = strcat(st, tostr(time() - ti))
        let st = strcat(st, " total_s=")
        let st = strcat(st, tostr(time() - t0))
        let stats = strcat(stats, strcat(st, nl))
    end
    let k = k + 1
end

let wm = write_text(out, merges)
let ws = write_text(strcat(out, ".stats"), stats)
print "BPE_TRAIN corpus=", corpus, " sample_chars=", slen(s), " sample_bytes=", nb, " K_done=", k, " final_len=", len, " bytes_per_token=", nb / len, " build_s=", t_build, " total_s=", time() - t0, " merges=", out
