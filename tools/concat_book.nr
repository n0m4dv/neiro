# concat_book.nr — mix-builder (этап 02 §2.4): конкатенация NRW-чанков классики
# в плоский ids-поток для curriculum-трейнера. Языковая политика: mix-builders
# на .nr. .nr не имеет vcat/glob/split — выборку (manifest val=0, первые N)
# делает shell (awk), а этот инструмент принимает пути чанков АРГУМЕНТАМИ и
# склеивает их двухпроходным setat-копированием (pilot-scale; полный корпус —
# батчами, не одним гигантским файлом).
#
# Формат NRW1: magic(4)+rows(u64)+cols(u64)+data(f64 row-major). Чанки — R×1.
# Выход: (sum R)×1 плоский ids-поток (raw BPE-id, offset 4096 — как у чанков).
#
# Usage:
#   CHUNKS=$(awk -F'\t' 'NR>2 && $9==0 {print "kokan/book_stream_babata_w24k/"$8}' \
#             kokan/book_stream_babata_w24k/manifest.tsv | head -400)
#   ./ni tools/concat_book.nr <out.nrw> $CHUNKS
#
# Примечание: ids остаются raw (offset 4096) — трейнер сам делает cmap-маппинг.

let out_path = arg(0)
let n_in = argc() - 1
if n_in < 1
    print "CONCAT FATAL: нет входных чанков (нужен out + >=1 chunk)"
    exit(1)
end

# --- pass 1: сумма строк ---
let total = 0
let i = 1
while i <= n_in
    let m = load(arg(i))
    let total = total + rows(m)
    let i = i + 1
end
print "CONCAT: n_in=", n_in, " total_tokens=", total

if total <= 0
    print "CONCAT FATAL: total=0"
    exit(1)
end

# --- allocate out ---
let out = zeros(total, 1)

# --- pass 2: копирование каждого чанка в out (setat) ---
let off = 0
let i = 1
while i <= n_in
    let m = load(arg(i))
    let r = rows(m)
    let j = 0
    while j < r
        let out = setat(out, off + j, 0, at(m, j, 0))
        let j = j + 1
    end
    let off = off + r
    let i = i + 1
end

# --- save atomic (tmp + mv) ---
let tmp = strcat(out_path, ".tmp")
save(out, tmp)
exec(strcat("mv ", strcat(strcat(tmp, " "), out_path)))
print "CONCAT OK: ", out_path, " tokens=", total, " from ", n_in, " chunks"