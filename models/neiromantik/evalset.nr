# neiromantik v0.002.0002: заморозить val-часть корпуса в отдельный eval-файл.
# Новый текст не создаётся: берётся хвост уже существующего корпуса с того же
# окна, с которого train.nr начинает val-сплит. Окна выровнены по T, поэтому
# eval замороженного файла с split=all даёт ровно val-метрику исходного прогона.
#
# Usage: ni models/neiromantik/evalset.nr [data] [out_dir] [T]
#   data    : корпус (по умолчанию models/neiromantik/data.txt)
#   out_dir : куда писать eval.txt (каталог должен существовать)
#   T       : длина окна (по умолчанию 32; должна совпадать с чекпоинтом)
# Пишет <out_dir>/eval.txt и печатает строку FROZEN ... с параметрами сплита
# (их использует tools/freeze_eval.sh для manifest).

let data = "models/neiromantik/data.txt"
if argc() >= 1
    let data = arg(0)
end
let out_dir = "kokan/eval"
if argc() >= 2
    let out_dir = arg(1)
end
let T = 32
if argc() >= 3
    let T = tonum(arg(2))
    if T < 2
        let T = 2
    end
end

let text = read_text(data)
let n = slen(text)
if n <= T
    print "FROZEN FAIL: corpus chars=", n, "<=", "T=", T, " data=", data
    exit(2)
end

# то же разбиение, что в train.nr / eval.nr: окна с шагом T, последние ~10% — val
let win_total = 0
let wstart = 0
while wstart + T < n
    let win_total = win_total + 1
    let wstart = wstart + T
end
let val_wins = 0
if win_total > 1
    let val_wins = floor(win_total / 10)
    if val_wins < 1
        let val_wins = 1
    end
end
let train_wins = win_total - val_wins
if train_wins < 1
    let train_wins = win_total
    let val_wins = 0
end
let offset = train_wins * T
let hold_chars = n - offset
let held = substr(text, offset, hold_chars)

write_text(strcat(out_dir, "/eval.txt"), held)
print "FROZEN neiromantik data=", data, " out=", out_dir, " chars=", n, " T=", T, " windows=", win_total, " train=", train_wins, " val=", val_wins, " offset=", offset, " hold_chars=", hold_chars
