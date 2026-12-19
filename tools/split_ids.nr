# split_ids.nr — оконный сегментатор плоского ids-потока (chain-билдер этапа 02).
# Языковая политика: data-prep тулинг на .nr (см. concat_book.nr, interleave_mix.nr).
#
# Зачем: эпоха W=32768 ≈ 10.7 дней — слишком длинный горизонт для одного
# запуска (риск потери прогресса при отключении электричества). curr17 чекпоинтит
# только на границах эпох, поэтому длинная эпоха режется на НЕЗАВИСИМЫЕ запуски-
# сегменты: сегмент NN = epochs=1 по своему ids-файлу, load_dir = best() сегмента
# NN-1 (веса + V*-momentum + Pp — полная continuity через best/).
#
# Механика: плоский ids (R×1) режется на окна по W; берётся непрерывный срез
# окон [start_win, start_win+n_wins) = строки [start_win*W, (start_win+n_wins)*W)
# через rowslice (op=15, C-скорость). Выход — те же R×1 ids, окно-выравнивание
# сохранено (кратность W), трейнер режет его без остатка.
#
# Формат NRW1: magic(4)+rows+cols+data(f64 row-major). Вход и выход R×1.
#
# Usage:
#   ./ni tools/split_ids.nr <out.nrw> <in.nrw> <W> <start_win> <n_wins>
# Example (цепочка книг @W=32768, 1030 окон → 10 сегментов × 103):
#   ./ni tools/split_ids.nr chain/seg01.nrw mix_w32768.nrw 32768 0 103
#   ./ni tools/split_ids.nr chain/seg02.nrw mix_w32768.nrw 32768 103 103
#   ...

let out_path = arg(0)
let in_path = arg(1)
let W = tonum(arg(2))
let start_win = tonum(arg(3))
let n_wins = tonum(arg(4))
if argc() < 5
    print "SPLIT FATAL: need out in W start_win n_wins"
    exit(1)
end
if W < 1
    print "SPLIT FATAL: W=", W
    exit(1)
end

let m = load(in_path)
let r0 = start_win * W
let n = n_wins * W
if r0 < 0
    print "SPLIT FATAL: start_win=", start_win
    exit(1)
end
if r0 + n > rows(m)
    print "SPLIT FATAL: r0+n=", r0 + n, " > rows=", rows(m)
    exit(1)
end

let s = rowslice(m, r0, n)
let tmp = strcat(out_path, ".tmp")
save(s, tmp)
let dst = exec(strcat("mv ", strcat(strcat(tmp, " "), out_path)))
print "SPLIT OK: ", out_path, "  rows=", rows(s), "  win=[", start_win, ", ", start_win + n_wins, ")"