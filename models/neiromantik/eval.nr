# neiromantik v0.002.0002: оценка чекпоинта без обучения.
# Считает loss/ppl/next-char accuracy на окнах корпуса тем же forward-проходом,
# что и train.nr, и тем же детерминированным train/val-разбиением.
#
# Usage: ni models/neiromantik/eval.nr [out_dir] [data] [split] [max_wins]
#   out_dir  : каталог чекпоинта (по умолчанию kokan/weights/neiromantik);
#              для честного сравнения с metric.txt используйте <out_dir>/best
#   data     : корпус (по умолчанию models/neiromantik/data.txt)
#   split    : val (по умолчанию; последние ~10% окон, как в train) |
#              train (первые ~90%) | all (все окна)
#   max_wins : ограничить число окон (0 = все)
#
# Вывод (одна строка, удобно grep/сортировать):
#   EVAL neiromantik split=... val_loss=... ppl=... acc=... wins=... ...
# Для сравнения нескольких чекпоинтов: sh tools/eval.sh DIR1 DIR2 ...
#
# Неизвестные символы корпуса отображаются в индекс 0 (как в train) и
# считаются в oov=; если oov>0, метрика показывает верхнюю границу качества.

func has_char(vocab, c)
    let i = 0
    let n = slen(vocab)
    while i < n
        if schr(vocab, i) == c
            return 1
        end
        let i = i + 1
    end
    return 0
end

func index_of(vocab, c)
    let i = 0
    let n = slen(vocab)
    while i < n
        if schr(vocab, i) == c
            return i
        end
        let i = i + 1
    end
    return 0
end

func causal_mask(S, T)
    let i = 0
    while i < T
        let j = i + 1
        while j < T
            let S = setat(S, i, j, -1000000000)
            let j = j + 1
        end
        let i = i + 1
    end
    return S
end

let out_dir = "kokan/weights/neiromantik"
if argc() >= 1
    let out_dir = arg(0)
end
let data = "models/neiromantik/data.txt"
if argc() >= 2
    let data = arg(1)
end
let split = "val"
if argc() >= 3
    let split = arg(2)
end
let max_wins = 0
if argc() >= 4
    let max_wins = tonum(arg(3))
    if max_wins < 0
        let max_wins = 0
    end
end

let vocab = read_text(strcat(out_dir, "/vocab.txt"))
let text = read_text(data)
let We = load(strcat(out_dir, "/We.nrw"))
let Pp = load(strcat(out_dir, "/Pp.nrw"))
let Wq1 = load(strcat(out_dir, "/Wq1.nrw"))
let Wk1 = load(strcat(out_dir, "/Wk1.nrw"))
let Wv1 = load(strcat(out_dir, "/Wv1.nrw"))
let Wo1 = load(strcat(out_dir, "/Wo1.nrw"))
let Wf1a = load(strcat(out_dir, "/Wf1a.nrw"))
let Wf1b = load(strcat(out_dir, "/Wf1b.nrw"))
let Wq2 = load(strcat(out_dir, "/Wq2.nrw"))
let Wk2 = load(strcat(out_dir, "/Wk2.nrw"))
let Wv2 = load(strcat(out_dir, "/Wv2.nrw"))
let Wo2 = load(strcat(out_dir, "/Wo2.nrw"))
let Wf2a = load(strcat(out_dir, "/Wf2a.nrw"))
let Wf2b = load(strcat(out_dir, "/Wf2b.nrw"))
let Wh = load(strcat(out_dir, "/Wh.nrw"))
let T = rows(Pp)
let D = cols(Pp)
let V = slen(vocab)
let ntext = slen(text)

if ntext <= T
    print "EVAL FAIL: corpus chars=", ntext, "<=", "T=", T, "data=", data
    exit(2)
end

# индексы символов и предупреждение о символах вне словаря
let ids = zeros(ntext, 1)
let oov = 0
let ii = 0
while ii < ntext
    let c = schr(text, ii)
    if has_char(vocab, c) == 0
        let oov = oov + 1
    end
    let ids = setat(ids, ii, 0, index_of(vocab, c))
    let ii = ii + 1
end

# то же разбиение, что в train.nr: окна с шагом T, последние ~10% — val
let stride = T
let win_total = 0
let wstart = 0
while wstart + T < ntext
    let win_total = win_total + 1
    let wstart = wstart + stride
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

let first = 0
let count = win_total
if streq(split, "train") == 1
    let first = 0
    let count = train_wins
else
    if streq(split, "all") == 0
        let first = train_wins * stride
        let count = val_wins
        if count < 1
            let first = 0
            let count = win_total
            print "eval: no val split for this corpus, using all windows"
        end
    end
end
if max_wins > 0
    if count > max_wins
        let count = max_wins
    end
end

print "eval: out=", out_dir, " data=", data, " split=", split, " T=", T, " D=", D, " V=", V, " chars=", ntext, " windows=", win_total, " using=", count, " oov=", oov

let sc = 1 / sqrt(D)
let loss_sum = 0
let correct = 0
let total = 0
let w = 0
let start = first
while w < count
    let X = zeros(T, V)
    let Y = zeros(T, V)
    let i = 0
    while i < T
        let ci = at(ids, start + i, 0)
        let ni = at(ids, start + i + 1, 0)
        let X = setat(X, i, ci, 1)
        let Y = setat(Y, i, ni, 1)
        let i = i + 1
    end

    let E = addm(matmul(X, We), Pp)
    let Q = matmul(E, Wq1)
    let K = matmul(E, Wk1)
    let Vv = matmul(E, Wv1)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, T))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo1))
    let F = matmul(relu(matmul(H, Wf1a)), Wf1b)
    let H = addm(H, F)

    let Q = matmul(H, Wq2)
    let K = matmul(H, Wk2)
    let Vv = matmul(H, Wv2)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, T))
    let C = matmul(A, Vv)
    let H = addm(H, matmul(C, Wo2))
    let F = matmul(relu(matmul(H, Wf2a)), Wf2b)
    let H = addm(H, F)

    let Z = matmul(H, Wh)
    let Pr = softmax(Z)
    let l = crossentropy(Pr, Y)
    let loss_sum = loss_sum + at(l, 0, 0)

    let i = 0
    while i < T
        if argmaxrow(Pr, i) == at(ids, start + i + 1, 0)
            let correct = correct + 1
        end
        let i = i + 1
    end
    let total = total + T
    let w = w + 1
    let start = start + stride
end

if count < 1
    print "EVAL FAIL: no windows (chars=", ntext, "T=", T, ")"
    exit(3)
end
let loss = loss_sum / count
let acc = correct / total
print "EVAL neiromantik split=", split, " val_loss=", loss, " ppl=", exp(loss), " acc=", acc, " wins=", count, " chars=", ntext, " T=", T, " D=", D, " V=", V, " oov=", oov, " out=", out_dir
