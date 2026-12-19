# interleave_mix.nr — mix-builder (этап 02, путь A): ОКОННЫЙ интерливер
# main-потока (book) + replay-потока (task/longctx-данные capability) в один
# плоский ids-поток для curriculum-трейнера. Языковая политика: mix-builders
# на .nr (см. concat_book.nr).
#
# Зачем: трейнер train_v4*.nr режет плоский ids на окна по W БЕЗ перемешивания
# (st = wi * W). Простая конкатенация = «сначала весь book, replay в конце» —
# replay не защищает capability во время book-фазы. Интерливер evenly
# распределяет replay-окна по всей последовательности (Bresenham), детерминированно.
#
# Механика: main и replay режутся на окна по W (floor, остаток отбрасывается);
# выходное окно i — replay, если floor((i+1)*n_rep/N) > floor(i*n_rep/N),
# иначе main. Всего replay-слотов = ровно n_rep, распределены равномерно.
# Окна replay режутся по своим W-границам (неоригинальная выравнивка — допустимо:
# трейнер и так режет непрерывный поток; pair-триггеры ловятся внутри окон).
#
# Формат NRW1: magic(4)+rows(u64)+cols(u64)+data(f64 row-major), входы R×1.
# Выход: (N*W)×1 плоский ids-поток (raw BPE-id, offset 4096 — как на входе).
#
# Usage:
#   ./ni tools/interleave_mix.nr <out.nrw> <W> <main.nrw> <replay.nrw> [max_main_win]
#   max_main_win — обрез main до первых K окон (0 или опуск = все окна).

let out_path = arg(0)
let W = tonum(arg(1))
let main_path = arg(2)
let rep_path = arg(3)
let max_main_win = 0
if argc() > 4
    let max_main_win = tonum(arg(4))
end

if W < 1
    print "INTERLEAVE FATAL: W<1"
    exit(1)
end

let main_m = load(main_path)
let rep_m = load(rep_path)

let n_main_all = floor(rows(main_m) / W)
let n_main = n_main_all
if max_main_win > 0
    if max_main_win < n_main
        let n_main = max_main_win
    end
end
let n_rep = floor(rows(rep_m) / W)

if n_main < 1
    print "INTERLEAVE FATAL: main has no full windows"
    exit(1)
end
if n_rep < 1
    print "INTERLEAVE FATAL: replay has no full windows"
    exit(1)
end

let N = n_main + n_rep
print "INTERLEAVE: W=", W, " n_main=", n_main, " n_rep=", n_rep, " N=", N

let out = zeros(N * W, 1)

let mi = 0
let ri = 0
let i = 0
while i < N
    let is_rep = 0
    if floor((i + 1) * n_rep / N) > floor(i * n_rep / N)
        let is_rep = 1
    end
    if is_rep == 1
        let j = 0
        while j < W
            let out = setat(out, i * W + j, 0, at(rep_m, ri * W + j, 0))
            let j = j + 1
        end
        let ri = ri + 1
    else
        let j = 0
        while j < W
            let out = setat(out, i * W + j, 0, at(main_m, mi * W + j, 0))
            let j = j + 1
        end
        let mi = mi + 1
    end
    let i = i + 1
end

# --- save atomic (tmp + mv) ---
let tmp = strcat(out_path, ".tmp")
save(out, tmp)
exec(strcat("mv ", strcat(strcat(tmp, " "), out_path)))
print "INTERLEAVE OK: ", out_path, " tokens=", N * W, " (main=", mi, " rep=", ri, ")"