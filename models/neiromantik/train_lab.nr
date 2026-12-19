# neiromantik ALGORITHM LAB (копия train.nr от коммита 69dc953).
# Все новые режимы ВКЛЮЧАЮТСЯ ТОЛЬКО env-флагами; при их отсутствии арифметика
# и артефакты побитово совпадают с обычным train.nr. Это сделано намеренно:
# долгий book-run запускает свежий ./ni на каждый чанк и читает train.nr,
# поэтому лабораторный файл не должен влиять на него или на make test.
#
# Флаги:
#   NEIROMANTIK_SEED=n       — seed инициализации (по умолчанию 1337, как в train.nr)
#   NEIROMANTIK_ACCUM=B      — накопление градиентов B окон на один шаг (по умолчанию 1)
#   NEIROMANTIK_OPT=adamw    — AdamW (decoupled wd) вместо SGD+momentum
#   NEIROMANTIK_LS=a         — label smoothing a (по умолчанию 0)
#   NEIROMANTIK_TIE=1        — tying We <-> transpose(Wh) (одна матрица вместо двух)
#   NEIROMANTIK_SCHED=cosine — warmup + cosine вместо линейного decay
#   NEIROMANTIK_WARMUP=n     — число эпох линейного warmup (только с cosine)
#   NEIROMANTIK_GPU_GEMM=1   — gpumatmul вместо matmul в forward (f32/f64 демон,
#                             port через NEIRO_GPU_PORT); по умолчанию 0,
#                             канонический train.nr и веса не затрагиваются.
#
# neiromantik v0.002.0002: char-level LM (2-block transformer, 1 head, FFN, autograd SGD)
# Sliding windows over corpus, train/val split, save-best by val_loss. SGD+momentum, linear LR decay, grad clip.
# Resume restores weights+optimizer state when available (compatible shapes); supports vocab resize.
# Resume inherits wd/momentum/grad_clip from checkpoint meta unless overridden by
# CLI/env; eta0 intentionally restarts the anneal phase for each chunk.
# Usage: ni models/neiromantik/train.nr [data_path] [epochs] [out_dir] [resume|best] [D] [Dff] [T] [eta0] [momentum]
# Env: NEIROMANTIK_PROF=1, NEIROMANTIK_WD=<l2>, NEIROMANTIK_MOMENTUM=<m>, NEIROMANTIK_CLIP=<c>,
#      NEIROMANTIK_SNAP/KEEP (checkpoint snapshots),
#      NEIROMANTIK_METRIC_RESET=1 — новая линия метрик (другой корпус/словарь):
#      не сравнивать с metric.txt скопированного чекпоинта, иначе эпохи
#      новой линии выбрасывались бы при val_loss выше языковой линии.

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

# v0.6.6: построение словаря по кодовым точкам за один проход. Раньше
# `has_char(vocab, schr(text,i))` на каждый символ давал O(n^2): schr
# сканировал строку с начала, а has_char — словарь. Здесь codepoints/text —
# один проход, битовая карта по коду символа — O(1) на проверку.
# Порядок символов — первый встречный, как и раньше (совместимость весов).
func vocab_from_cps(cps)
    let seen = zeros(1114112, 1)
    let v = ""
    let i = 0
    let n = rows(cps)
    while i < n
        let cp = at(cps, i, 0)
        if at(seen, cp, 0) == 0
            let seen = setat(seen, cp, 0, 1)
            let v = strcat(v, chr(cp))
        end
        let i = i + 1
    end
    return v
end

# codepoint -> индекс в vocab, O(1). Неизвестные символы дают 0 — как и
# старый index_of() (fallback на индекс 0).
func cmap_from_vocab(vocab)
    let cps = codepoints(vocab)
    let cmap = zeros(1114112, 1)
    let i = 0
    while i < rows(cps)
        let cmap = setat(cmap, at(cps, i, 0), 0, i)
        let i = i + 1
    end
    return cmap
end


# Косинус без нативного builtin (в neiro нет cos/sin): усечённый ряд Тейлора
# после приведения аргумента к [-pi,pi]. Нужен только для LR-расписания,
# точность ~1e-6 в этой области более чем достаточно.
func lab_cos(x)
    let pi = 3.141592653589793
    let y = x
    while y > pi
        let y = y - 2 * pi
    end
    while y < -pi
        let y = y + 2 * pi
    end
    let t = y * y
    let term = 1
    let s = 1
    let k = 1
    while k <= 6
        let term = -term * t / ((2 * k - 1) * (2 * k))
        let s = s + term
        let k = k + 1
    end
    return s
end

# Один шаг AdamW: дельты по элементно-преобразованным моментам.
# sqrt/pow скалярные, поэтому корень и деление считаем построчно через at/setat.
# m, v уже обновлены; bc1/bc2 — bias-correction, wd — decoupled weight decay.
func lab_adam_delta(m, v, W, bc1, bc2, wd, eps)
    let R = zeros(rows(W), cols(W))
    let i = 0
    while i < rows(W)
        let j = 0
        while j < cols(W)
            let mh = at(m, i, j) * bc1
            let vh = at(v, i, j) * bc2
            let d = sqrt(vh) + eps
            let r = mh / d + wd * at(W, i, j)
            let R = setat(R, i, j, r)
            let j = j + 1
        end
        let i = i + 1
    end
    return R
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

# GPU-forward в lab: тот же контракт, что matmul, но через opt-in демона.
# gpumatmul пишет тот же tape-узел op=1, поэтому backward работает как обычно.
# Флаг передаётся явно: функции neiro не видят глобалы извне.
func lab_mm(a, b, gpu)
    if gpu == 1
        return gpumatmul(a, b)
    end
    return matmul(a, b)
end

let data_path = "models/neiromantik/data.txt"
let max_epoch = 500
let out_dir = "kokan/weights/neiromantik"
if argc() >= 1
    let data_path = arg(0)
end
if argc() >= 2
    let max_epoch = tonum(arg(1))
end
if argc() >= 3
    let out_dir = arg(2)
end
let load_dir = out_dir
let resume = 0
let cfg_D = 32
let cfg_Dff = 64
let cfg_T = 64
let cfg_eta0 = 0.05
let cfg_momentum = 0.9
let momentum_explicit = 0
# NEIROMANTIK_MOMENTUM=<m> / NEIROMANTIK_CLIP=<c> — явные гиперпараметры оптимизатора
let cfg_clip = 1.0
let clip_explicit = 0
if slen(env("NEIROMANTIK_MOMENTUM")) > 0
    let cfg_momentum = tonum(env("NEIROMANTIK_MOMENTUM"))
    if cfg_momentum < 0
        let cfg_momentum = 0
    end
    let momentum_explicit = 1
end
if slen(env("NEIROMANTIK_CLIP")) > 0
    let cfg_clip = tonum(env("NEIROMANTIK_CLIP"))
    if cfg_clip <= 0
        let cfg_clip = 1.0
    end
    let clip_explicit = 1
end
# NEIROMANTIK_WD=<l2> — L2 weight decay (0 = выключен, побитово прежнее поведение)
let cfg_wd = 0
let wd_from_env = 0
if slen(env("NEIROMANTIK_WD")) > 0
    let cfg_wd = tonum(env("NEIROMANTIK_WD"))
    let wd_from_env = 1
    if cfg_wd < 0
        let cfg_wd = 0
    end
end
# NEIROMANTIK_SNAP=<n> — снимок ckpt_<epoch> при улучшении, не чаще n эпох
# (0 = выключено, поведение прежнее). NEIROMANTIK_KEEP=<k> — сколько хранить.
let snap_every = 0
if slen(env("NEIROMANTIK_SNAP")) > 0
    let snap_every = tonum(env("NEIROMANTIK_SNAP"))
    if snap_every < 0
        let snap_every = 0
    end
end
let snap_keep = 3
if slen(env("NEIROMANTIK_KEEP")) > 0
    let snap_keep = tonum(env("NEIROMANTIK_KEEP"))
    if snap_keep < 1
        let snap_keep = 1
    end
end
# NEIROMANTIK_METRIC_RESET=1 — явный старт новой линии метрик: метрика
# скопированного чекпоинта относится к другому корпусу и не является
# знаменателем для этого прогона. Обычный resume без флага сохраняет
# crash-safe поведение (не затирать лучший снимок регрессом).
let metric_reset = 0
if streq(env("NEIROMANTIK_METRIC_RESET"), "1") == 1
    let metric_reset = 1
end

# ===== параметры алгоритмической лаборатории (все по умолчанию = старый train.nr) =====
let lab_seed = 1337
if slen(env("NEIROMANTIK_SEED")) > 0
    let lab_seed = tonum(env("NEIROMANTIK_SEED"))
end
let lab_ls = 0
if slen(env("NEIROMANTIK_LS")) > 0
    let lab_ls = tonum(env("NEIROMANTIK_LS"))
    if lab_ls < 0
        let lab_ls = 0
    end
    if lab_ls >= 0.5
        let lab_ls = 0.499999
    end
end
let lab_accum = 1
if slen(env("NEIROMANTIK_ACCUM")) > 0
    let lab_accum = tonum(env("NEIROMANTIK_ACCUM"))
    if lab_accum < 1
        let lab_accum = 1
    end
    if lab_accum > 64
        let lab_accum = 64
    end
end
let lab_adamw = 0
if streq(env("NEIROMANTIK_OPT"), "adamw") == 1
    let lab_adamw = 1
end
let lab_tie = 0
if streq(env("NEIROMANTIK_TIE"), "1") == 1
    let lab_tie = 1
end
let lab_cos = 0
if streq(env("NEIROMANTIK_SCHED"), "cosine") == 1
    let lab_cos = 1
end
let lab_warm = 0
if slen(env("NEIROMANTIK_WARMUP")) > 0
    let lab_warm = tonum(env("NEIROMANTIK_WARMUP"))
    if lab_warm < 0
        let lab_warm = 0
    end
end
# NEIROMANTIK_GPU_GEMM=1: lab-поход matmul -> gpumatmul (демон f32/f64).
# По умолчанию 0: арифметика и чекпоинты побитово совпадают с train.nr.
let lab_gpu_gemm = 0
if streq(env("NEIROMANTIK_GPU_GEMM"), "1") == 1
    let lab_gpu_gemm = 1
end
let beta1 = 0.9
let beta2 = 0.999
let adam_eps = 0.00000001
let opt_step = 0

let cfg_set = 0
if argc() >= 4
    if streq(arg(3), "resume") == 1
        let resume = 1
    end
    if streq(arg(3), "1") == 1
        let resume = 1
    end
    if streq(arg(3), "best") == 1
        let resume = 1
        let load_dir = strcat(out_dir, "/best")
    end
    if streq(arg(3), "resume-best") == 1
        let resume = 1
        let load_dir = strcat(out_dir, "/best")
    end
end
if argc() >= 5
    let cfg_D = tonum(arg(4))
    if cfg_D < 8
        let cfg_D = 8
    end
    let cfg_set = 1
end
if argc() >= 6
    let cfg_Dff = tonum(arg(5))
    if cfg_Dff < 8
        let cfg_Dff = 8
    end
end
if argc() >= 7
    let cfg_T = tonum(arg(6))
    if cfg_T < 8
        let cfg_T = 8
    end
end
if slen(env("NEIROMANTIK_ETA")) > 0
    let cfg_eta0 = tonum(env("NEIROMANTIK_ETA"))
    if cfg_eta0 <= 0
        let cfg_eta0 = 0.05
    end
end
if argc() >= 8
    let cfg_eta0 = tonum(arg(7))
    if cfg_eta0 <= 0
        let cfg_eta0 = 0.05
    end
end
if argc() >= 9
    let cfg_momentum = tonum(arg(8))
    if cfg_momentum < 0
        let cfg_momentum = 0.9
    end
    let momentum_explicit = 1
end

# NEIROMANTIK_PROF=1 — печать разбивки времени по фазам (make prof)
let prof = 0
if streq(env("NEIROMANTIK_PROF"), "1") == 1
    let prof = 1
end

let text = read_text(data_path)
let ntext = slen(text)
print "neiromantik: chars=", ntext

let can_resume = 0
if resume == 1
    let h1 = exec(strcat("test -f ", strcat(load_dir, "/We.nrw")))
    let h2 = exec(strcat("test -f ", strcat(load_dir, "/Pp.nrw")))
    let h3 = exec(strcat("test -f ", strcat(load_dir, "/Wh.nrw")))
    let h4 = exec(strcat("test -f ", strcat(load_dir, "/vocab.txt")))
    let h5 = exec(strcat("test -f ", strcat(load_dir, "/Wf1a.nrw")))
    if h1 == 0
        if h2 == 0
            if h3 == 0
                if h4 == 0
                    if h5 == 0
                        let can_resume = 1
                    end
                end
            end
        end
    end
    if can_resume == 0
        print "resume requested but compatible weights not found, training from scratch"
    end
end

let prev_epochs = 0
if can_resume == 1
    let mpath0 = strcat(load_dir, "/meta.txt")
    let hm0 = exec(strcat("test -f ", mpath0))
    if hm0 == 0
        let mtext = read_text(mpath0)
        let mp = strfind(mtext, "epoch_run=")
        if mp >= 0
            let mrest = substr(mtext, mp + 10, 12)
            let prev_epochs = tonum(mrest)
        end
        # wd наследуется из чекпоинта, если NEIROMANTIK_WD не задан явно:
        # resume не должен молча менять регуляризацию обученной модели
        if wd_from_env == 0
            let mw = strfind(mtext, "wd=")
            if mw >= 0
                let mwrest = substr(mtext, mw + 3, 24)
                let cfg_wd = tonum(mwrest)
                if cfg_wd < 0
                    let cfg_wd = 0
                end
                if cfg_wd > 0
                    print "inherited wd=", cfg_wd, "from checkpoint meta"
                end
            end
        end
        # Коэффициенты оптимизатора наследуются вместе с состоянием V*.nrw —
        # иначе resume молча сменит momentum=0 на 0.9. eta0 НЕ наследуется:
        # каждый чанк — новая фаза аннелинга (зафиксированное решение).
        if momentum_explicit == 0
            let mm = strfind(mtext, "momentum=")
            if mm >= 0
                let cfg_momentum = tonum(substr(mtext, mm + 9, 24))
                if cfg_momentum < 0
                    let cfg_momentum = 0
                end
                print "inherited momentum=", cfg_momentum, "from checkpoint meta"
            end
        end
        if clip_explicit == 0
            let mc = strfind(mtext, "grad_clip=")
            if mc >= 0
                let cfg_clip = tonum(substr(mtext, mc + 10, 24))
                if cfg_clip <= 0
                    let cfg_clip = 1.0
                end
                print "inherited grad_clip=", cfg_clip, "from checkpoint meta"
            end
        end
    end
end
if prev_epochs > 0
    print "previous epochs=", prev_epochs
end

let vocab = ""
let cps_text = codepoints(text)     # O(n), один проход на весь corpus
let V = 0
let T = 0
let D = 32
let Dff = 64
let eta0 = cfg_eta0
let eta = eta0
let momentum = cfg_momentum
let wd = cfg_wd
let grad_clip = cfg_clip

let We = zeros(1, 1)
let Pp = zeros(1, 1)
let Wq1 = zeros(1, 1)
let Wk1 = zeros(1, 1)
let Wv1 = zeros(1, 1)
let Wo1 = zeros(1, 1)
let Wf1a = zeros(1, 1)
let Wf1b = zeros(1, 1)
let Wq2 = zeros(1, 1)
let Wk2 = zeros(1, 1)
let Wv2 = zeros(1, 1)
let Wo2 = zeros(1, 1)
let Wf2a = zeros(1, 1)
let Wf2b = zeros(1, 1)
let Wh = zeros(1, 1)

if can_resume == 1
    print "resuming from", load_dir
    let vocab = read_text(strcat(load_dir, "/vocab.txt"))
    let We = load(strcat(load_dir, "/We.nrw"))
    let Pp = load(strcat(load_dir, "/Pp.nrw"))
    let Wq1 = load(strcat(load_dir, "/Wq1.nrw"))
    let Wk1 = load(strcat(load_dir, "/Wk1.nrw"))
    let Wv1 = load(strcat(load_dir, "/Wv1.nrw"))
    let Wo1 = load(strcat(load_dir, "/Wo1.nrw"))
    let Wf1a = load(strcat(load_dir, "/Wf1a.nrw"))
    let Wf1b = load(strcat(load_dir, "/Wf1b.nrw"))
    let Wq2 = load(strcat(load_dir, "/Wq2.nrw"))
    let Wk2 = load(strcat(load_dir, "/Wk2.nrw"))
    let Wv2 = load(strcat(load_dir, "/Wv2.nrw"))
    let Wo2 = load(strcat(load_dir, "/Wo2.nrw"))
    let Wf2a = load(strcat(load_dir, "/Wf2a.nrw"))
    let Wf2b = load(strcat(load_dir, "/Wf2b.nrw"))
    let Wh = load(strcat(load_dir, "/Wh.nrw"))
    let V = rows(We)
    let D = cols(We)
    let T = rows(Pp)
    let Dff = cols(Wf1a)
    print "loaded: V=", V, "D=", D, "T=", T, "Dff=", Dff
    if cfg_set == 1
        print "note: D/Dff/T taken from checkpoint on resume (scaling applies to fresh train)"
    end

    let VWe = scalem(We, 0)
    let VPp = scalem(Pp, 0)
    let VWq1 = scalem(Wq1, 0)
    let VWk1 = scalem(Wk1, 0)
    let VWv1 = scalem(Wv1, 0)
    let VWo1 = scalem(Wo1, 0)
    let VWf1a = scalem(Wf1a, 0)
    let VWf1b = scalem(Wf1b, 0)
    let VWq2 = scalem(Wq2, 0)
    let VWk2 = scalem(Wk2, 0)
    let VWv2 = scalem(Wv2, 0)
    let VWo2 = scalem(Wo2, 0)
    let VWf2a = scalem(Wf2a, 0)
    let VWf2b = scalem(Wf2b, 0)
    let VWh = scalem(Wh, 0)
    let ho = exec(strcat("test -f ", strcat(load_dir, "/VWe.nrw")))
    if ho == 0
        let VWe = load(strcat(load_dir, "/VWe.nrw"))
        let VPp = load(strcat(load_dir, "/VPp.nrw"))
        let VWq1 = load(strcat(load_dir, "/VWq1.nrw"))
        let VWk1 = load(strcat(load_dir, "/VWk1.nrw"))
        let VWv1 = load(strcat(load_dir, "/VWv1.nrw"))
        let VWo1 = load(strcat(load_dir, "/VWo1.nrw"))
        let VWf1a = load(strcat(load_dir, "/VWf1a.nrw"))
        let VWf1b = load(strcat(load_dir, "/VWf1b.nrw"))
        let VWq2 = load(strcat(load_dir, "/VWq2.nrw"))
        let VWk2 = load(strcat(load_dir, "/VWk2.nrw"))
        let VWv2 = load(strcat(load_dir, "/VWv2.nrw"))
        let VWo2 = load(strcat(load_dir, "/VWo2.nrw"))
        let VWf2a = load(strcat(load_dir, "/VWf2a.nrw"))
        let VWf2b = load(strcat(load_dir, "/VWf2b.nrw"))
        let VWh = load(strcat(load_dir, "/VWh.nrw"))
        print "loaded optimizer state"
    else
        print "optimizer state not found, starting fresh velocities"
    end

    # расширить словарь новыми символами текста, сохранив порядок existing
    let added = 0
    let seen = zeros(1114112, 1)
    let vcps = codepoints(vocab)
    let k = 0
    while k < rows(vcps)
        let seen = setat(seen, at(vcps, k, 0), 0, 1)
        let k = k + 1
    end
    let i = 0
    while i < rows(cps_text)
        let cp = at(cps_text, i, 0)
        if at(seen, cp, 0) == 0
            let seen = setat(seen, cp, 0, 1)
            let vocab = strcat(vocab, chr(cp))
            let added = added + 1
        end
        let i = i + 1
    end
    if added > 0
        let Vn = slen(vocab)
        print "vocab expanded: +", added, "->", Vn
        seed(lab_seed)
        let Wen = zeros(Vn, D)
        let r = 0
        while r < V
            let d = 0
            while d < D
                let Wen = setat(Wen, r, d, at(We, r, d))
                let d = d + 1
            end
            let r = r + 1
        end
        while r < Vn
            let d = 0
            while d < D
                let Wen = setat(Wen, r, d, (rand() - 0.5) * 0.2)
                let d = d + 1
            end
            let r = r + 1
        end
        let Whn = zeros(D, Vn)
        let d = 0
        while d < D
            let c = 0
            while c < V
                let Whn = setat(Whn, d, c, at(Wh, d, c))
                let c = c + 1
            end
            while c < Vn
                let Whn = setat(Whn, d, c, (rand() - 0.5) * 0.2)
                let c = c + 1
            end
            let d = d + 1
        end
        let VWen = zeros(Vn, D)
        let r = 0
        while r < V
            let d = 0
            while d < D
                let VWen = setat(VWen, r, d, at(VWe, r, d))
                let d = d + 1
            end
            let r = r + 1
        end
        let VWhn = zeros(D, Vn)
        let d = 0
        while d < D
            let c = 0
            while c < V
                let VWhn = setat(VWhn, d, c, at(VWh, d, c))
                let c = c + 1
            end
            let d = d + 1
        end
        let We = Wen
        let Wh = Whn
        let VWe = VWen
        let VWh = VWhn
        let V = Vn
    end
else
    let vocab = vocab_from_cps(cps_text)
    let V = slen(vocab)
    print "neiromantik: vocab=", V
    let T = ntext - 1
    if T > cfg_T
        let T = cfg_T
    end
    if T < 8
        let T = ntext - 1
        if T > cfg_T
            let T = cfg_T
        end
    end
    if T < 2
        let T = 2
    end
    let D = cfg_D
    let Dff = cfg_Dff
    seed(lab_seed)
    let We = random(V, D, 0.2)
    let Pp = random(T, D, 0.05)
    let Wq1 = random(D, D, 0.2)
    let Wk1 = random(D, D, 0.2)
    let Wv1 = random(D, D, 0.2)
    let Wo1 = random(D, D, 0.2)
    let Wf1a = random(D, Dff, 0.2)
    let Wf1b = random(Dff, D, 0.2)
    let Wq2 = random(D, D, 0.2)
    let Wk2 = random(D, D, 0.2)
    let Wv2 = random(D, D, 0.2)
    let Wo2 = random(D, D, 0.2)
    let Wf2a = random(D, Dff, 0.2)
    let Wf2b = random(Dff, D, 0.2)
    let Wh = random(D, V, 0.2)
end

if can_resume == 0
    let VWe = scalem(We, 0)
    let VPp = scalem(Pp, 0)
    let VWq1 = scalem(Wq1, 0)
    let VWk1 = scalem(Wk1, 0)
    let VWv1 = scalem(Wv1, 0)
    let VWo1 = scalem(Wo1, 0)
    let VWf1a = scalem(Wf1a, 0)
    let VWf1b = scalem(Wf1b, 0)
    let VWq2 = scalem(Wq2, 0)
    let VWk2 = scalem(Wk2, 0)
    let VWv2 = scalem(Wv2, 0)
    let VWo2 = scalem(Wo2, 0)
    let VWf2a = scalem(Wf2a, 0)
    let VWf2b = scalem(Wf2b, 0)
    let VWh = scalem(Wh, 0)
end

# ===== algorithm lab: вторые моменты AdamW, tying, счётчик шагов =====
# Инициализируем всегда (дешево), чтобы переменные существовали в любой ветке.
let SWe = scalem(We, 0)
let SPp = scalem(Pp, 0)
let SWq1 = scalem(Wq1, 0)
let SWk1 = scalem(Wk1, 0)
let SWv1 = scalem(Wv1, 0)
let SWo1 = scalem(Wo1, 0)
let SWf1a = scalem(Wf1a, 0)
let SWf1b = scalem(Wf1b, 0)
let SWq2 = scalem(Wq2, 0)
let SWk2 = scalem(Wk2, 0)
let SWv2 = scalem(Wv2, 0)
let SWo2 = scalem(Wo2, 0)
let SWf2a = scalem(Wf2a, 0)
let SWf2b = scalem(Wf2b, 0)
let SWh = scalem(Wh, 0)

if lab_adamw == 1
    if can_resume == 1
        let hs = exec(strcat("test -f ", strcat(load_dir, "/SWe.nrw")))
        if hs == 0
            let SWe = load(strcat(load_dir, "/SWe.nrw"))
            let SPp = load(strcat(load_dir, "/SPp.nrw"))
            let SWq1 = load(strcat(load_dir, "/SWq1.nrw"))
            let SWk1 = load(strcat(load_dir, "/SWk1.nrw"))
            let SWv1 = load(strcat(load_dir, "/SWv1.nrw"))
            let SWo1 = load(strcat(load_dir, "/SWo1.nrw"))
            let SWf1a = load(strcat(load_dir, "/SWf1a.nrw"))
            let SWf1b = load(strcat(load_dir, "/SWf1b.nrw"))
            let SWq2 = load(strcat(load_dir, "/SWq2.nrw"))
            let SWk2 = load(strcat(load_dir, "/SWk2.nrw"))
            let SWv2 = load(strcat(load_dir, "/SWv2.nrw"))
            let SWo2 = load(strcat(load_dir, "/SWo2.nrw"))
            let SWf2a = load(strcat(load_dir, "/SWf2a.nrw"))
            let SWf2b = load(strcat(load_dir, "/SWf2b.nrw"))
            let SWh = load(strcat(load_dir, "/SWh.nrw"))
            let mtext_s = read_text(strcat(load_dir, "/meta.txt"))
            let ps = strfind(mtext_s, "opt_step=")
            if ps >= 0
                let opt_step = tonum(substr(mtext_s, ps + 9, 16))
            end
            print "loaded adamw state, opt_step=", opt_step
            if rows(SWe) != rows(We)
                let SWe = scalem(We, 0)
                let SWh = scalem(Wh, 0)
                print "adamw second moments reshaped after vocab expansion"
            end
        else
            print "adamw state not found, fresh second moments"
        end
    end
end

if lab_tie == 1
    # одна матрица вместо двух: Wh — это транспонированный We. Старый Wh из
    # чекпоинта отбрасывается (новая линия experiments), eval/generate читают
    # сохранённый Wh как transpose(We), поэтому формат файлов не меняется.
    let Wh = transpose(We)
    let VWh = scalem(Wh, 0)
    let SWh = scalem(Wh, 0)
end

print "neiromantik: D=", D, "Dff=", Dff, "T=", T, "V=", V
print "neiromantik: eta0=", eta0, "momentum=", momentum, "clip=", grad_clip, "wd=", wd
print "LAB: seed=", lab_seed, " ls=", lab_ls, " accum=", lab_accum, " adamw=", lab_adamw, " tie=", lab_tie, " cosine=", lab_cos, " warmup=", lab_warm

if ntext - 1 < T
    if ntext - 1 < 2
        print "ASSERT FAIL: text too short for context window"
        let m = zeros(1, 1)
        print at(m, 1, 1)
    end
    let Tn = ntext - 1
    print "context reduced:", T, "->", Tn
    let Ppn = zeros(Tn, D)
    let VPpn = zeros(Tn, D)
    let r = 0
    while r < Tn
        let d = 0
        while d < D
            let Ppn = setat(Ppn, r, d, at(Pp, r, d))
            let VPpn = setat(VPpn, r, d, at(VPp, r, d))
            let d = d + 1
        end
        let r = r + 1
    end
    let Pp = Ppn
    let VPp = VPpn
    let T = Tn
end

let stride = T
let sc = 1 / sqrt(D)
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
print "neiromantik: windows=", win_total, "train=", train_wins, "val=", val_wins

# Индексы символов предвычисляются один раз по готовым codepoints и O(1)-карте
# codepoint -> индекс. Раньше здесь был `index_of(vocab, schr(text,ii))`:
# O(n) на символ из-за schr плюс линейный поиск по словарю => O(n^2).
let cmap = cmap_from_vocab(vocab)
let ids = zeros(ntext, 1)
let ii = 0
while ii < ntext
    let ids = setat(ids, ii, 0, at(cmap, at(cps_text, ii, 0), 0))
    let ii = ii + 1
end

let loss = 1
let epoch = 0
let t0 = time()
let loss_v = 1000000000
let acc = 0
let val_loss = 1000000000
let val_acc = 0
let lr_last = eta0
let t_data = 0
let t_fwd = 0
let t_bwd = 0
let t_norm = 0
let t_upd = 0
let t_metric = 0
let t_val = 0
let best_seen = 1000000000
let best_epoch = 0
let best_loss_v = 0
let best_acc = 0
let best_val_acc = 0
let bWe = We
let bPp = Pp
let bWq1 = Wq1
let bWk1 = Wk1
let bWv1 = Wv1
let bWo1 = Wo1
let bWf1a = Wf1a
let bWf1b = Wf1b
let bWq2 = Wq2
let bWk2 = Wk2
let bWv2 = Wv2
let bWo2 = Wo2
let bWf2a = Wf2a
let bWf2b = Wf2b
let bWh = Wh
let bVWe = VWe
let bVPp = VPp
let bVWq1 = VWq1
let bVWk1 = VWk1
let bVWv1 = VWv1
let bVWo1 = VWo1
let bVWf1a = VWf1a
let bVWf1b = VWf1b
let bVWq2 = VWq2
let bVWk2 = VWk2
let bVWv2 = VWv2
let bVWo2 = VWo2
let bVWf2a = VWf2a
let bVWf2b = VWf2b
let bVWh = VWh
let bSWe = SWe
let bSPp = SPp
let bSWq1 = SWq1
let bSWk1 = SWk1
let bSWv1 = SWv1
let bSWo1 = SWo1
let bSWf1a = SWf1a
let bSWf1b = SWf1b
let bSWq2 = SWq2
let bSWk2 = SWk2
let bSWv2 = SWv2
let bSWo2 = SWo2
let bSWf2a = SWf2a
let bSWf2b = SWf2b
let bSWh = SWh
let best_opt_step = 0
exec(strcat("mkdir -p ", out_dir))
let hpath = strcat(out_dir, "/history.txt")
# каталог лучших весов и метрика предыдущего чекпоинта нужны уже в цикле:
# best/ пишется на каждом улучшении (crash-safe), но только если прогон
# действительно бьёт сохранённый metric.txt (иначе не затираем хороший снимок)
let bdir = strcat(out_dir, "/best")
let mpath = strcat(out_dir, "/metric.txt")
let prev = 1000000000
let has_prev = exec(strcat("test -f ", mpath))
if has_prev == 0
    let prev = tonum(read_text(mpath))
    if metric_reset == 1
        print "metric reset: prev=", prev
        let prev = 1000000000
    else
        print "prev metric=", prev
    end
end

while epoch < max_epoch
    let start = 0
    let wi = 0
    let loss_sum = 0
    let correct_sum = 0
    let total_sum = 0
    let Pr = zeros(T, V)
    # накопление градиентов: создаём один раз на эпоху, сбрасываем на границе batch
    let accWe = scalem(We, 0)
    let accPp = scalem(Pp, 0)
    let accWq1 = scalem(Wq1, 0)
    let accWk1 = scalem(Wk1, 0)
    let accWv1 = scalem(Wv1, 0)
    let accWo1 = scalem(Wo1, 0)
    let accWf1a = scalem(Wf1a, 0)
    let accWf1b = scalem(Wf1b, 0)
    let accWq2 = scalem(Wq2, 0)
    let accWk2 = scalem(Wk2, 0)
    let accWv2 = scalem(Wv2, 0)
    let accWo2 = scalem(Wo2, 0)
    let accWf2a = scalem(Wf2a, 0)
    let accWf2b = scalem(Wf2b, 0)
    let accWh = scalem(Wh, 0)
    let accum_count = 0

    while wi < train_wins
        tape_start()
        gc()
        let q0 = 0
        if prof == 1
            let q0 = time()
        end
        let X = zeros(T, V)
        let Y = zeros(T, V)
        let i = 0
        while i < T
            let ci = at(ids, start + i, 0)
            let ni = at(ids, start + i + 1, 0)
            let X = setat(X, i, ci, 1)
            if lab_ls > 0
                let j = 0
                while j < V
                    let Y = setat(Y, i, j, lab_ls / V)
                    let j = j + 1
                end
                let Y = setat(Y, i, ni, 1 - lab_ls + lab_ls / V)
            else
                let Y = setat(Y, i, ni, 1)
            end
            let i = i + 1
        end

        if prof == 1
            let t_data = t_data + (time() - q0)
        end
        let q1 = 0
        if prof == 1
            let q1 = time()
        end
        let E = addm(lab_mm(X, We, lab_gpu_gemm), Pp)

        let Q = lab_mm(E, Wq1, lab_gpu_gemm)
        let K = lab_mm(E, Wk1, lab_gpu_gemm)
        let Vv = lab_mm(E, Wv1, lab_gpu_gemm)
        let S = scalem(lab_mm(Q, transpose(K), lab_gpu_gemm), sc)
        let A = softmax(causal_mask(S, T))
        let C = lab_mm(A, Vv, lab_gpu_gemm)
        let H = addm(E, lab_mm(C, Wo1, lab_gpu_gemm))
        let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu_gemm)), Wf1b, lab_gpu_gemm)
        let H = addm(H, F)

        let Q = lab_mm(H, Wq2, lab_gpu_gemm)
        let K = lab_mm(H, Wk2, lab_gpu_gemm)
        let Vv = lab_mm(H, Wv2, lab_gpu_gemm)
        let S = scalem(lab_mm(Q, transpose(K), lab_gpu_gemm), sc)
        let A = softmax(causal_mask(S, T))
        let C = lab_mm(A, Vv, lab_gpu_gemm)
        let H = addm(H, lab_mm(C, Wo2, lab_gpu_gemm))
        let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu_gemm)), Wf2b, lab_gpu_gemm)
        let H = addm(H, F)

        if lab_tie == 1
            # transpose() participates in autograd: градиент от Z вернётся
            # прямо в We и суммируется с вкладом через E=matmul(X,We).
            let Z = lab_mm(H, transpose(We), lab_gpu_gemm)
        else
            let Z = lab_mm(H, Wh, lab_gpu_gemm)
        end
        let Pr = softmax(Z)
        let loss = crossentropy(Pr, Y)
        if prof == 1
            let t_fwd = t_fwd + (time() - q1)
        end
        let q2 = 0
        if prof == 1
            let q2 = time()
        end
        backward(loss, ones(1, 1))

        let total_epochs = prev_epochs + max_epoch
        if total_epochs < 1
            let total_epochs = 1
        end
        let eta_t = eta0 * (1 - 0.9 * (prev_epochs + epoch) / total_epochs)
        if lab_cos == 1
            let cur_ep = prev_epochs + epoch
            if cur_ep < lab_warm
                let eta_t = eta0 * (cur_ep + 1) / (lab_warm + 1)
            else
                let span = total_epochs - lab_warm
                if span < 1
                    let span = 1
                end
                let prog = (cur_ep - lab_warm) / span
                if prog > 1
                    let prog = 1
                end
                let eta_cos = lab_cos(3.141592653589793 * prog)
                let eta_t = 0.0000001 + 0.5 * (eta0 - 0.0000001) * (1 + eta_cos)
            end
        end
        let lr_last = eta_t
        let gWe = grad_of(We)
        let gPp = grad_of(Pp)
        let gWq1 = grad_of(Wq1)
        let gWk1 = grad_of(Wk1)
        let gWv1 = grad_of(Wv1)
        let gWo1 = grad_of(Wo1)
        let gWf1a = grad_of(Wf1a)
        let gWf1b = grad_of(Wf1b)
        let gWq2 = grad_of(Wq2)
        let gWk2 = grad_of(Wk2)
        let gWv2 = grad_of(Wv2)
        let gWo2 = grad_of(Wo2)
        let gWf2a = grad_of(Wf2a)
        let gWf2b = grad_of(Wf2b)
        let gWh = grad_of(Wh)

        # При B>1 backward() всё равно обнуляет gtab, поэтому складываем
        # уже полученные grad_of() вручную. tape_stop(), чтобы операции
        # оптимизатора не попадали в ленту следующего мини-батча.
        let do_update = 0
        if lab_accum == 1
            let do_update = 1
        else
            tape_stop()
            let accWe = addm(accWe, gWe)
            let accPp = addm(accPp, gPp)
            let accWq1 = addm(accWq1, gWq1)
            let accWk1 = addm(accWk1, gWk1)
            let accWv1 = addm(accWv1, gWv1)
            let accWo1 = addm(accWo1, gWo1)
            let accWf1a = addm(accWf1a, gWf1a)
            let accWf1b = addm(accWf1b, gWf1b)
            let accWq2 = addm(accWq2, gWq2)
            let accWk2 = addm(accWk2, gWk2)
            let accWv2 = addm(accWv2, gWv2)
            let accWo2 = addm(accWo2, gWo2)
            let accWf2a = addm(accWf2a, gWf2a)
            let accWf2b = addm(accWf2b, gWf2b)
            let accWh = addm(accWh, gWh)
            let accum_count = accum_count + 1
            if accum_count >= lab_accum
                let do_update = 1
            end
            if wi + 1 >= train_wins
                let do_update = 1
            end
        end

        if do_update == 1
            if lab_accum > 1
                let inv_count = 1 / accum_count
                let gWe = scalem(accWe, inv_count)
                let gPp = scalem(accPp, inv_count)
                let gWq1 = scalem(accWq1, inv_count)
                let gWk1 = scalem(accWk1, inv_count)
                let gWv1 = scalem(accWv1, inv_count)
                let gWo1 = scalem(accWo1, inv_count)
                let gWf1a = scalem(accWf1a, inv_count)
                let gWf1b = scalem(accWf1b, inv_count)
                let gWq2 = scalem(accWq2, inv_count)
                let gWk2 = scalem(accWk2, inv_count)
                let gWv2 = scalem(accWv2, inv_count)
                let gWo2 = scalem(accWo2, inv_count)
                let gWf2a = scalem(accWf2a, inv_count)
                let gWf2b = scalem(accWf2b, inv_count)
                let gWh = scalem(accWh, inv_count)
            end
            # L2 weight decay (legacy): g += wd*W до клипа. AdamW использует
            # decoupled wd внутри lab_adam_delta() и сюда не заходит.
            if lab_adamw == 0
                if wd > 0
                    let gWe = addm(gWe, scalem(We, wd))
                    let gPp = addm(gPp, scalem(Pp, wd))
                    let gWq1 = addm(gWq1, scalem(Wq1, wd))
                    let gWk1 = addm(gWk1, scalem(Wk1, wd))
                    let gWv1 = addm(gWv1, scalem(Wv1, wd))
                    let gWo1 = addm(gWo1, scalem(Wo1, wd))
                    let gWf1a = addm(gWf1a, scalem(Wf1a, wd))
                    let gWf1b = addm(gWf1b, scalem(Wf1b, wd))
                    let gWq2 = addm(gWq2, scalem(Wq2, wd))
                    let gWk2 = addm(gWk2, scalem(Wk2, wd))
                    let gWv2 = addm(gWv2, scalem(Wv2, wd))
                    let gWo2 = addm(gWo2, scalem(Wo2, wd))
                    let gWf2a = addm(gWf2a, scalem(Wf2a, wd))
                    let gWf2b = addm(gWf2b, scalem(Wf2b, wd))
                    let gWh = addm(gWh, scalem(Wh, wd))
                end
            end

            if prof == 1
                let t_bwd = t_bwd + (time() - q2)
            end
            let q3 = 0
            if prof == 1
                let q3 = time()
            end

            let g2 = at(sum(sum(mulm(gWe, gWe), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gPp, gPp), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWq1, gWq1), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWk1, gWk1), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWv1, gWv1), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWo1, gWo1), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWf1a, gWf1a), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWf1b, gWf1b), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWq2, gWq2), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWk2, gWk2), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWv2, gWv2), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWo2, gWo2), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWf2a, gWf2a), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWf2b, gWf2b), 1), 0), 0, 0)
            let g2 = g2 + at(sum(sum(mulm(gWh, gWh), 1), 0), 0, 0)
            let gn = sqrt(g2)
            let gscale = 1
            if gn > grad_clip
                let gscale = grad_clip / gn
            end
            let step = eta_t * gscale

            if prof == 1
                let t_norm = t_norm + (time() - q3)
            end
            let q4 = 0
            if prof == 1
                let q4 = time()
            end
            if lab_adamw == 1
                # AdamW: V* переиспользуются как первый момент m, S* — второй.
                # Clip применяется к градиенту до моментов (gscale).
                let opt_step = opt_step + 1
                let bc1 = 1 / (1 - pow(beta1, opt_step))
                let bc2 = 1 / (1 - pow(beta2, opt_step))
                let VWe = addm(scalem(VWe, beta1), scalem(gWe, (1 - beta1) * gscale))
                let SWe = addm(scalem(SWe, beta2), scalem(mulm(gWe, gWe), (1 - beta2) * gscale * gscale))
                let dWe = lab_adam_delta(VWe, SWe, We, bc1, bc2, wd, adam_eps)
                let We = subm(We, scalem(dWe, eta_t))
                let VPp = addm(scalem(VPp, beta1), scalem(gPp, (1 - beta1) * gscale))
                let SPp = addm(scalem(SPp, beta2), scalem(mulm(gPp, gPp), (1 - beta2) * gscale * gscale))
                let dPp = lab_adam_delta(VPp, SPp, Pp, bc1, bc2, wd, adam_eps)
                let Pp = subm(Pp, scalem(dPp, eta_t))
                let VWq1 = addm(scalem(VWq1, beta1), scalem(gWq1, (1 - beta1) * gscale))
                let SWq1 = addm(scalem(SWq1, beta2), scalem(mulm(gWq1, gWq1), (1 - beta2) * gscale * gscale))
                let dWq1 = lab_adam_delta(VWq1, SWq1, Wq1, bc1, bc2, wd, adam_eps)
                let Wq1 = subm(Wq1, scalem(dWq1, eta_t))
                let VWk1 = addm(scalem(VWk1, beta1), scalem(gWk1, (1 - beta1) * gscale))
                let SWk1 = addm(scalem(SWk1, beta2), scalem(mulm(gWk1, gWk1), (1 - beta2) * gscale * gscale))
                let dWk1 = lab_adam_delta(VWk1, SWk1, Wk1, bc1, bc2, wd, adam_eps)
                let Wk1 = subm(Wk1, scalem(dWk1, eta_t))
                let VWv1 = addm(scalem(VWv1, beta1), scalem(gWv1, (1 - beta1) * gscale))
                let SWv1 = addm(scalem(SWv1, beta2), scalem(mulm(gWv1, gWv1), (1 - beta2) * gscale * gscale))
                let dWv1 = lab_adam_delta(VWv1, SWv1, Wv1, bc1, bc2, wd, adam_eps)
                let Wv1 = subm(Wv1, scalem(dWv1, eta_t))
                let VWo1 = addm(scalem(VWo1, beta1), scalem(gWo1, (1 - beta1) * gscale))
                let SWo1 = addm(scalem(SWo1, beta2), scalem(mulm(gWo1, gWo1), (1 - beta2) * gscale * gscale))
                let dWo1 = lab_adam_delta(VWo1, SWo1, Wo1, bc1, bc2, wd, adam_eps)
                let Wo1 = subm(Wo1, scalem(dWo1, eta_t))
                let VWf1a = addm(scalem(VWf1a, beta1), scalem(gWf1a, (1 - beta1) * gscale))
                let SWf1a = addm(scalem(SWf1a, beta2), scalem(mulm(gWf1a, gWf1a), (1 - beta2) * gscale * gscale))
                let dWf1a = lab_adam_delta(VWf1a, SWf1a, Wf1a, bc1, bc2, wd, adam_eps)
                let Wf1a = subm(Wf1a, scalem(dWf1a, eta_t))
                let VWf1b = addm(scalem(VWf1b, beta1), scalem(gWf1b, (1 - beta1) * gscale))
                let SWf1b = addm(scalem(SWf1b, beta2), scalem(mulm(gWf1b, gWf1b), (1 - beta2) * gscale * gscale))
                let dWf1b = lab_adam_delta(VWf1b, SWf1b, Wf1b, bc1, bc2, wd, adam_eps)
                let Wf1b = subm(Wf1b, scalem(dWf1b, eta_t))
                let VWq2 = addm(scalem(VWq2, beta1), scalem(gWq2, (1 - beta1) * gscale))
                let SWq2 = addm(scalem(SWq2, beta2), scalem(mulm(gWq2, gWq2), (1 - beta2) * gscale * gscale))
                let dWq2 = lab_adam_delta(VWq2, SWq2, Wq2, bc1, bc2, wd, adam_eps)
                let Wq2 = subm(Wq2, scalem(dWq2, eta_t))
                let VWk2 = addm(scalem(VWk2, beta1), scalem(gWk2, (1 - beta1) * gscale))
                let SWk2 = addm(scalem(SWk2, beta2), scalem(mulm(gWk2, gWk2), (1 - beta2) * gscale * gscale))
                let dWk2 = lab_adam_delta(VWk2, SWk2, Wk2, bc1, bc2, wd, adam_eps)
                let Wk2 = subm(Wk2, scalem(dWk2, eta_t))
                let VWv2 = addm(scalem(VWv2, beta1), scalem(gWv2, (1 - beta1) * gscale))
                let SWv2 = addm(scalem(SWv2, beta2), scalem(mulm(gWv2, gWv2), (1 - beta2) * gscale * gscale))
                let dWv2 = lab_adam_delta(VWv2, SWv2, Wv2, bc1, bc2, wd, adam_eps)
                let Wv2 = subm(Wv2, scalem(dWv2, eta_t))
                let VWo2 = addm(scalem(VWo2, beta1), scalem(gWo2, (1 - beta1) * gscale))
                let SWo2 = addm(scalem(SWo2, beta2), scalem(mulm(gWo2, gWo2), (1 - beta2) * gscale * gscale))
                let dWo2 = lab_adam_delta(VWo2, SWo2, Wo2, bc1, bc2, wd, adam_eps)
                let Wo2 = subm(Wo2, scalem(dWo2, eta_t))
                let VWf2a = addm(scalem(VWf2a, beta1), scalem(gWf2a, (1 - beta1) * gscale))
                let SWf2a = addm(scalem(SWf2a, beta2), scalem(mulm(gWf2a, gWf2a), (1 - beta2) * gscale * gscale))
                let dWf2a = lab_adam_delta(VWf2a, SWf2a, Wf2a, bc1, bc2, wd, adam_eps)
                let Wf2a = subm(Wf2a, scalem(dWf2a, eta_t))
                let VWf2b = addm(scalem(VWf2b, beta1), scalem(gWf2b, (1 - beta1) * gscale))
                let SWf2b = addm(scalem(SWf2b, beta2), scalem(mulm(gWf2b, gWf2b), (1 - beta2) * gscale * gscale))
                let dWf2b = lab_adam_delta(VWf2b, SWf2b, Wf2b, bc1, bc2, wd, adam_eps)
                let Wf2b = subm(Wf2b, scalem(dWf2b, eta_t))
                let VWh = addm(scalem(VWh, beta1), scalem(gWh, (1 - beta1) * gscale))
                let SWh = addm(scalem(SWh, beta2), scalem(mulm(gWh, gWh), (1 - beta2) * gscale * gscale))
                let dWh = lab_adam_delta(VWh, SWh, Wh, bc1, bc2, wd, adam_eps)
                let Wh = subm(Wh, scalem(dWh, eta_t))
                if lab_tie == 1
                    let Wh = transpose(We)
                end
            else
                let VWe = addm(scalem(VWe, momentum), scalem(gWe, step))
                let We = subm(We, VWe)
                let VPp = addm(scalem(VPp, momentum), scalem(gPp, step))
                let Pp = subm(Pp, VPp)
                let VWq1 = addm(scalem(VWq1, momentum), scalem(gWq1, step))
                let Wq1 = subm(Wq1, VWq1)
                let VWk1 = addm(scalem(VWk1, momentum), scalem(gWk1, step))
                let Wk1 = subm(Wk1, VWk1)
                let VWv1 = addm(scalem(VWv1, momentum), scalem(gWv1, step))
                let Wv1 = subm(Wv1, VWv1)
                let VWo1 = addm(scalem(VWo1, momentum), scalem(gWo1, step))
                let Wo1 = subm(Wo1, VWo1)
                let VWf1a = addm(scalem(VWf1a, momentum), scalem(gWf1a, step))
                let Wf1a = subm(Wf1a, VWf1a)
                let VWf1b = addm(scalem(VWf1b, momentum), scalem(gWf1b, step))
                let Wf1b = subm(Wf1b, VWf1b)
                let VWq2 = addm(scalem(VWq2, momentum), scalem(gWq2, step))
                let Wq2 = subm(Wq2, VWq2)
                let VWk2 = addm(scalem(VWk2, momentum), scalem(gWk2, step))
                let Wk2 = subm(Wk2, VWk2)
                let VWv2 = addm(scalem(VWv2, momentum), scalem(gWv2, step))
                let Wv2 = subm(Wv2, VWv2)
                let VWo2 = addm(scalem(VWo2, momentum), scalem(gWo2, step))
                let Wo2 = subm(Wo2, VWo2)
                let VWf2a = addm(scalem(VWf2a, momentum), scalem(gWf2a, step))
                let Wf2a = subm(Wf2a, VWf2a)
                let VWf2b = addm(scalem(VWf2b, momentum), scalem(gWf2b, step))
                let Wf2b = subm(Wf2b, VWf2b)
                let VWh = addm(scalem(VWh, momentum), scalem(gWh, step))
                let Wh = subm(Wh, VWh)
                if lab_tie == 1
                    let Wh = transpose(We)
                end
            end

            if prof == 1
                let t_upd = t_upd + (time() - q4)
            end
            if lab_accum > 1
                let accWe = scalem(accWe, 0)
                let accPp = scalem(accPp, 0)
                let accWq1 = scalem(accWq1, 0)
                let accWk1 = scalem(accWk1, 0)
                let accWv1 = scalem(accWv1, 0)
                let accWo1 = scalem(accWo1, 0)
                let accWf1a = scalem(accWf1a, 0)
                let accWf1b = scalem(accWf1b, 0)
                let accWq2 = scalem(accWq2, 0)
                let accWk2 = scalem(accWk2, 0)
                let accWv2 = scalem(accWv2, 0)
                let accWo2 = scalem(accWo2, 0)
                let accWf2a = scalem(accWf2a, 0)
                let accWf2b = scalem(accWf2b, 0)
                let accWh = scalem(accWh, 0)
                let accum_count = 0
            end
        end
        let q5 = 0
        if prof == 1
            let q5 = time()
        end
        let loss_sum = loss_sum + at(loss, 0, 0)
        let i = 0
        while i < T
            let pred = argmaxrow(Pr, i)
            let want = at(ids, start + i + 1, 0)
            if pred == want
                let correct_sum = correct_sum + 1
            end
            let i = i + 1
        end
        if prof == 1
            let t_metric = t_metric + (time() - q5)
        end
        let total_sum = total_sum + T
        let wi = wi + 1
        let start = start + stride
    end

    let v_loss_sum = 0
    let v_correct_sum = 0
    let v_total_sum = 0
    let vwi = 0
    let vstart = train_wins * stride
    let q6 = 0
    if prof == 1
        let q6 = time()
    end
    while vwi < val_wins
        let X = zeros(T, V)
        let Y = zeros(T, V)
        let i = 0
        while i < T
            let ci = at(ids, vstart + i, 0)
            let ni = at(ids, vstart + i + 1, 0)
            let X = setat(X, i, ci, 1)
            let Y = setat(Y, i, ni, 1)
            let i = i + 1
        end

        let E = addm(lab_mm(X, We, lab_gpu_gemm), Pp)
        let Q = lab_mm(E, Wq1, lab_gpu_gemm)
        let K = lab_mm(E, Wk1, lab_gpu_gemm)
        let Vv = lab_mm(E, Wv1, lab_gpu_gemm)
        let S = scalem(lab_mm(Q, transpose(K), lab_gpu_gemm), sc)
        let A = softmax(causal_mask(S, T))
        let C = lab_mm(A, Vv, lab_gpu_gemm)
        let H = addm(E, lab_mm(C, Wo1, lab_gpu_gemm))
        let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu_gemm)), Wf1b, lab_gpu_gemm)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq2, lab_gpu_gemm)
        let K = lab_mm(H, Wk2, lab_gpu_gemm)
        let Vv = lab_mm(H, Wv2, lab_gpu_gemm)
        let S = scalem(lab_mm(Q, transpose(K), lab_gpu_gemm), sc)
        let A = softmax(causal_mask(S, T))
        let C = lab_mm(A, Vv, lab_gpu_gemm)
        let H = addm(H, lab_mm(C, Wo2, lab_gpu_gemm))
        let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu_gemm)), Wf2b, lab_gpu_gemm)
        let H = addm(H, F)
        let Z = lab_mm(H, Wh, lab_gpu_gemm)
        let Pr = softmax(Z)
        let vloss = crossentropy(Pr, Y)

        let v_loss_sum = v_loss_sum + at(vloss, 0, 0)
        let i = 0
        while i < T
            let pred = argmaxrow(Pr, i)
            let want = at(ids, vstart + i + 1, 0)
            if pred == want
                let v_correct_sum = v_correct_sum + 1
            end
            let i = i + 1
        end
        let v_total_sum = v_total_sum + T
        let vwi = vwi + 1
        let vstart = vstart + stride
    end

    if prof == 1
        let t_val = t_val + (time() - q6)
    end
    let epoch = epoch + 1
    if train_wins > 0
        let loss_v = loss_sum / train_wins
        let acc = correct_sum / total_sum
    else
        let loss_v = 1000000000
        let acc = 0
    end
    if val_wins > 0
        let val_loss = v_loss_sum / val_wins
        let val_acc = v_correct_sum / v_total_sum
    else
        let val_loss = loss_v
        let val_acc = acc
    end
    if val_loss < best_seen
        let best_seen = val_loss
        let best_epoch = prev_epochs + epoch
        let best_loss_v = loss_v
        let best_acc = acc
        let best_val_acc = val_acc
        let bWe = We
        let bPp = Pp
        let bWq1 = Wq1
        let bWk1 = Wk1
        let bWv1 = Wv1
        let bWo1 = Wo1
        let bWf1a = Wf1a
        let bWf1b = Wf1b
        let bWq2 = Wq2
        let bWk2 = Wk2
        let bWv2 = Wv2
        let bWo2 = Wo2
        let bWf2a = Wf2a
        let bWf2b = Wf2b
        let bWh = Wh
        let bVWe = VWe
        let bVPp = VPp
        let bVWq1 = VWq1
        let bVWk1 = VWk1
        let bVWv1 = VWv1
        let bVWo1 = VWo1
        let bVWf1a = VWf1a
        let bVWf1b = VWf1b
        let bVWq2 = VWq2
        let bVWk2 = VWk2
        let bVWv2 = VWv2
        let bVWo2 = VWo2
        let bVWf2a = VWf2a
        let bVWf2b = VWf2b
        let bVWh = VWh
        let bSWe = SWe
        let bSPp = SPp
        let bSWq1 = SWq1
        let bSWk1 = SWk1
        let bSWv1 = SWv1
        let bSWo1 = SWo1
        let bSWf1a = SWf1a
        let bSWf1b = SWf1b
        let bSWq2 = SWq2
        let bSWk2 = SWk2
        let bSWv2 = SWv2
        let bSWo2 = SWo2
        let bSWf2a = SWf2a
        let bSWf2b = SWf2b
        let bSWh = SWh
        let best_opt_step = opt_step
        let hline = "epoch_run="
        let hline = strcat(hline, itos(prev_epochs + epoch))
        let hline = strcat(hline, " loss=")
        let hline = strcat(hline, tostr(loss_v))
        let hline = strcat(hline, " val_loss=")
        let hline = strcat(hline, tostr(val_loss))
        let hline = strcat(hline, " acc=")
        let hline = strcat(hline, tostr(acc))
        let hline = strcat(hline, " val_acc=")
        let hline = strcat(hline, tostr(val_acc))
        let hline = strcat(hline, " ppl=")
        let hline = strcat(hline, tostr(exp(val_loss)))
        let hline = strcat(hline, " V=")
        let hline = strcat(hline, itos(V))
        let hline = strcat(hline, " T=")
        let hline = strcat(hline, itos(T))
        let hline = strcat(hline, chr(10))
        append_text(hpath, hline)
        print "improved: epoch", epoch, "val_loss", val_loss
        # crash-safe best: сохраняем сразу, не дожидаясь конца прогона
        if best_seen < prev
            exec(strcat("mkdir -p ", bdir))
            save(bWe, strcat(bdir, "/We.nrw.tmp"))
            save(bPp, strcat(bdir, "/Pp.nrw.tmp"))
            save(bWq1, strcat(bdir, "/Wq1.nrw.tmp"))
            save(bWk1, strcat(bdir, "/Wk1.nrw.tmp"))
            save(bWv1, strcat(bdir, "/Wv1.nrw.tmp"))
            save(bWo1, strcat(bdir, "/Wo1.nrw.tmp"))
            save(bWf1a, strcat(bdir, "/Wf1a.nrw.tmp"))
            save(bWf1b, strcat(bdir, "/Wf1b.nrw.tmp"))
            save(bWq2, strcat(bdir, "/Wq2.nrw.tmp"))
            save(bWk2, strcat(bdir, "/Wk2.nrw.tmp"))
            save(bWv2, strcat(bdir, "/Wv2.nrw.tmp"))
            save(bWo2, strcat(bdir, "/Wo2.nrw.tmp"))
            save(bWf2a, strcat(bdir, "/Wf2a.nrw.tmp"))
            save(bWf2b, strcat(bdir, "/Wf2b.nrw.tmp"))
            save(bWh, strcat(bdir, "/Wh.nrw.tmp"))
            exec(strcat("mv ", strcat(strcat(bdir, "/We.nrw.tmp "), strcat(bdir, "/We.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Pp.nrw.tmp "), strcat(bdir, "/Pp.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wq1.nrw.tmp "), strcat(bdir, "/Wq1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wk1.nrw.tmp "), strcat(bdir, "/Wk1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wv1.nrw.tmp "), strcat(bdir, "/Wv1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wo1.nrw.tmp "), strcat(bdir, "/Wo1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wf1a.nrw.tmp "), strcat(bdir, "/Wf1a.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wf1b.nrw.tmp "), strcat(bdir, "/Wf1b.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wq2.nrw.tmp "), strcat(bdir, "/Wq2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wk2.nrw.tmp "), strcat(bdir, "/Wk2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wv2.nrw.tmp "), strcat(bdir, "/Wv2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wo2.nrw.tmp "), strcat(bdir, "/Wo2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wf2a.nrw.tmp "), strcat(bdir, "/Wf2a.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wf2b.nrw.tmp "), strcat(bdir, "/Wf2b.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/Wh.nrw.tmp "), strcat(bdir, "/Wh.nrw"))))
            save(bVWe, strcat(bdir, "/VWe.nrw.tmp"))
            save(bVPp, strcat(bdir, "/VPp.nrw.tmp"))
            save(bVWq1, strcat(bdir, "/VWq1.nrw.tmp"))
            save(bVWk1, strcat(bdir, "/VWk1.nrw.tmp"))
            save(bVWv1, strcat(bdir, "/VWv1.nrw.tmp"))
            save(bVWo1, strcat(bdir, "/VWo1.nrw.tmp"))
            save(bVWf1a, strcat(bdir, "/VWf1a.nrw.tmp"))
            save(bVWf1b, strcat(bdir, "/VWf1b.nrw.tmp"))
            save(bVWq2, strcat(bdir, "/VWq2.nrw.tmp"))
            save(bVWk2, strcat(bdir, "/VWk2.nrw.tmp"))
            save(bVWv2, strcat(bdir, "/VWv2.nrw.tmp"))
            save(bVWo2, strcat(bdir, "/VWo2.nrw.tmp"))
            save(bVWf2a, strcat(bdir, "/VWf2a.nrw.tmp"))
            save(bVWf2b, strcat(bdir, "/VWf2b.nrw.tmp"))
            save(bVWh, strcat(bdir, "/VWh.nrw.tmp"))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWe.nrw.tmp "), strcat(bdir, "/VWe.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VPp.nrw.tmp "), strcat(bdir, "/VPp.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWq1.nrw.tmp "), strcat(bdir, "/VWq1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWk1.nrw.tmp "), strcat(bdir, "/VWk1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWv1.nrw.tmp "), strcat(bdir, "/VWv1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWo1.nrw.tmp "), strcat(bdir, "/VWo1.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWf1a.nrw.tmp "), strcat(bdir, "/VWf1a.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWf1b.nrw.tmp "), strcat(bdir, "/VWf1b.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWq2.nrw.tmp "), strcat(bdir, "/VWq2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWk2.nrw.tmp "), strcat(bdir, "/VWk2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWv2.nrw.tmp "), strcat(bdir, "/VWv2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWo2.nrw.tmp "), strcat(bdir, "/VWo2.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWf2a.nrw.tmp "), strcat(bdir, "/VWf2a.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWf2b.nrw.tmp "), strcat(bdir, "/VWf2b.nrw"))))
            exec(strcat("mv ", strcat(strcat(bdir, "/VWh.nrw.tmp "), strcat(bdir, "/VWh.nrw"))))
            if lab_adamw == 1
                save(bSWe, strcat(bdir, "/SWe.nrw.tmp"))
                save(bSPp, strcat(bdir, "/SPp.nrw.tmp"))
                save(bSWq1, strcat(bdir, "/SWq1.nrw.tmp"))
                save(bSWk1, strcat(bdir, "/SWk1.nrw.tmp"))
                save(bSWv1, strcat(bdir, "/SWv1.nrw.tmp"))
                save(bSWo1, strcat(bdir, "/SWo1.nrw.tmp"))
                save(bSWf1a, strcat(bdir, "/SWf1a.nrw.tmp"))
                save(bSWf1b, strcat(bdir, "/SWf1b.nrw.tmp"))
                save(bSWq2, strcat(bdir, "/SWq2.nrw.tmp"))
                save(bSWk2, strcat(bdir, "/SWk2.nrw.tmp"))
                save(bSWv2, strcat(bdir, "/SWv2.nrw.tmp"))
                save(bSWo2, strcat(bdir, "/SWo2.nrw.tmp"))
                save(bSWf2a, strcat(bdir, "/SWf2a.nrw.tmp"))
                save(bSWf2b, strcat(bdir, "/SWf2b.nrw.tmp"))
                save(bSWh, strcat(bdir, "/SWh.nrw.tmp"))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWe.nrw.tmp "), strcat(bdir, "/SWe.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SPp.nrw.tmp "), strcat(bdir, "/SPp.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWq1.nrw.tmp "), strcat(bdir, "/SWq1.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWk1.nrw.tmp "), strcat(bdir, "/SWk1.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWv1.nrw.tmp "), strcat(bdir, "/SWv1.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWo1.nrw.tmp "), strcat(bdir, "/SWo1.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWf1a.nrw.tmp "), strcat(bdir, "/SWf1a.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWf1b.nrw.tmp "), strcat(bdir, "/SWf1b.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWq2.nrw.tmp "), strcat(bdir, "/SWq2.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWk2.nrw.tmp "), strcat(bdir, "/SWk2.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWv2.nrw.tmp "), strcat(bdir, "/SWv2.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWo2.nrw.tmp "), strcat(bdir, "/SWo2.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWf2a.nrw.tmp "), strcat(bdir, "/SWf2a.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWf2b.nrw.tmp "), strcat(bdir, "/SWf2b.nrw"))))
                exec(strcat("mv ", strcat(strcat(bdir, "/SWh.nrw.tmp "), strcat(bdir, "/SWh.nrw"))))
            end
            write_text(strcat(bdir, "/vocab.txt.tmp"), vocab)
            exec(strcat("mv ", strcat(strcat(bdir, "/vocab.txt.tmp "), strcat(bdir, "/vocab.txt"))))
            let bmeta = "name=neiromantik\nv=0.002.0002\narch=2block-ffn\nT="
            let bmeta = strcat(bmeta, itos(T))
            let bmeta = strcat(bmeta, "\nD=")
            let bmeta = strcat(bmeta, itos(D))
            let bmeta = strcat(bmeta, "\nDff=")
            let bmeta = strcat(bmeta, itos(Dff))
            let bmeta = strcat(bmeta, "\nV=")
            let bmeta = strcat(bmeta, itos(V))
            let bmeta = strcat(bmeta, "\nepoch_run=")
            let bmeta = strcat(bmeta, itos(best_epoch))
            let bmeta = strcat(bmeta, "\nbest_epoch=")
            let bmeta = strcat(bmeta, itos(best_epoch))
            let bmeta = strcat(bmeta, "\nresume=")
            let bmeta = strcat(bmeta, itos(can_resume))
            let bmeta = strcat(bmeta, "\nload_dir=")
            let bmeta = strcat(bmeta, bdir)
            let bmeta = strcat(bmeta, "\nloss=")
            let bmeta = strcat(bmeta, tostr(best_loss_v))
            let bmeta = strcat(bmeta, "\nval_loss=")
            let bmeta = strcat(bmeta, tostr(best_seen))
            let bmeta = strcat(bmeta, "\nacc=")
            let bmeta = strcat(bmeta, tostr(best_acc))
            let bmeta = strcat(bmeta, "\nval_acc=")
            let bmeta = strcat(bmeta, tostr(best_val_acc))
            let bmeta = strcat(bmeta, "\nppl=")
            let bmeta = strcat(bmeta, tostr(exp(best_seen)))
            let bmeta = strcat(bmeta, "\neta0=")
            let bmeta = strcat(bmeta, tostr(eta0))
            let bmeta = strcat(bmeta, "\nmomentum=")
            let bmeta = strcat(bmeta, tostr(momentum))
            let bmeta = strcat(bmeta, "\ngrad_clip=")
            let bmeta = strcat(bmeta, tostr(grad_clip))
            let bmeta = strcat(bmeta, "\nwd=")
            let bmeta = strcat(bmeta, tostr(wd))
            if lab_adamw == 1
                let bmeta = strcat(bmeta, "\nopt_step=")
                let bmeta = strcat(bmeta, itos(best_opt_step))
            end
            let bmeta = strcat(bmeta, "\ntrain_windows=")
            let bmeta = strcat(bmeta, itos(train_wins))
            let bmeta = strcat(bmeta, "\nval_windows=")
            let bmeta = strcat(bmeta, itos(val_wins))
            let bmeta = strcat(bmeta, "\nni_version=")
            let bmeta = strcat(bmeta, version())
            let bmeta = strcat(bmeta, "\n")
            write_text(strcat(bdir, "/meta.txt.tmp"), bmeta)
            exec(strcat("mv ", strcat(strcat(bdir, "/meta.txt.tmp "), strcat(bdir, "/meta.txt"))))
            write_text(strcat(bdir, "/metric.txt.tmp"), tostr(best_seen))
            exec(strcat("mv ", strcat(strcat(bdir, "/metric.txt.tmp "), strcat(bdir, "/metric.txt"))))
            if snap_every > 0
                if best_epoch % snap_every == 0
                    let sdir = strcat(out_dir, "/ckpt_")
                    let sdir = strcat(sdir, itos(best_epoch))
                    exec(strcat("rm -rf ", sdir))
                    let cmd = strcat("cp -a ", bdir)
                    let cmd = strcat(cmd, " ")
                    let cmd = strcat(cmd, sdir)
                    exec(cmd)
                    let rot = strcat("ls -1d ", out_dir)
                    let rot = strcat(rot, "/ckpt_* 2>/dev/null | sort -V | head -n -")
                    let rot = strcat(rot, itos(snap_keep))
                    let rot = strcat(rot, " | xargs -r rm -rf")
                    exec(rot)
                    print "snapshot ->", sdir
                end
            end
        end
    end
    if epoch % 10 == 0
        print "epoch", epoch, "loss", loss_v, "acc", acc, "val_loss", val_loss, "val_acc", val_acc
    end
end

let dt = time() - t0
let best_loss = best_seen
let ppl = exp(val_loss)
let ppl_best = exp(best_loss)
print "RESULT neiromantik loss=", loss_v, "val_loss=", val_loss, "ppl=", ppl, "acc=", acc, "val_acc=", val_acc, "epoch=", epoch, "time=", dt, "wins=", train_wins, "lr=", lr_last, "momentum=", momentum, "clip=", grad_clip
print "BEST neiromantik epoch=", best_epoch, "loss=", best_loss_v, "val_loss=", best_loss, "ppl=", ppl_best, "acc=", best_acc, "val_acc=", best_val_acc
if prof == 1
    let t_sum = t_data + t_fwd + t_bwd + t_norm + t_upd + t_metric + t_val
    print "PROFILE data=", t_data, "fwd=", t_fwd, "bwd=", t_bwd, "norm=", t_norm, "upd=", t_upd, "metric=", t_metric, "val=", t_val, "accounted=", t_sum, "total=", dt
end

if best_loss < prev
    print "improved: saving"
    # веса лучшего снимка уже на диске в best/ (пишутся в цикле, crash-safe)
    let cpcmd = strcat("cp -a ", bdir)
    let cpcmd = strcat(cpcmd, "/*.nrw ")
    let cpcmd = strcat(cpcmd, out_dir)
    let cpcmd = strcat(cpcmd, "/")
    exec(cpcmd)
    write_text(strcat(out_dir, "/vocab.txt.tmp"), vocab)
    exec(strcat("mv ", strcat(strcat(out_dir, "/vocab.txt.tmp "), strcat(out_dir, "/vocab.txt"))))
    let meta = "name=neiromantik\nv=0.002.0002\narch=2block-ffn\nT="
    let meta = strcat(meta, itos(T))
    let meta = strcat(meta, "\nD=")
    let meta = strcat(meta, itos(D))
    let meta = strcat(meta, "\nDff=")
    let meta = strcat(meta, itos(Dff))
    let meta = strcat(meta, "\nV=")
    let meta = strcat(meta, itos(V))
    let meta = strcat(meta, "\nepoch_run=")
    let meta = strcat(meta, itos(prev_epochs + epoch))
    let meta = strcat(meta, "\nbest_epoch=")
    let meta = strcat(meta, itos(best_epoch))
    let meta = strcat(meta, "\nresume=")
    let meta = strcat(meta, itos(can_resume))
    let meta = strcat(meta, "\nload_dir=")
    let meta = strcat(meta, load_dir)
    let meta = strcat(meta, "\nloss=")
    let meta = strcat(meta, tostr(best_loss_v))
    let meta = strcat(meta, "\nval_loss=")
    let meta = strcat(meta, tostr(best_loss))
    let meta = strcat(meta, "\nacc=")
    let meta = strcat(meta, tostr(best_acc))
    let meta = strcat(meta, "\nval_acc=")
    let meta = strcat(meta, tostr(best_val_acc))
    let meta = strcat(meta, "\nppl=")
    let meta = strcat(meta, tostr(ppl_best))
    let meta = strcat(meta, "\neta0=")
    let meta = strcat(meta, tostr(eta0))
    let meta = strcat(meta, "\nmomentum=")
    let meta = strcat(meta, tostr(momentum))
    let meta = strcat(meta, "\ngrad_clip=")
    let meta = strcat(meta, tostr(grad_clip))
    let meta = strcat(meta, "\nwd=")
    let meta = strcat(meta, tostr(wd))
    if lab_adamw == 1
        let meta = strcat(meta, "\nopt_step=")
        let meta = strcat(meta, itos(best_opt_step))
    end
    let meta = strcat(meta, "\ntrain_windows=")
    let meta = strcat(meta, itos(train_wins))
    let meta = strcat(meta, "\nval_windows=")
    let meta = strcat(meta, itos(val_wins))
    let meta = strcat(meta, "\nni_version=")
    let meta = strcat(meta, version())
    let meta = strcat(meta, "\n")
    write_text(strcat(out_dir, "/meta.txt.tmp"), meta)
    exec(strcat("mv ", strcat(strcat(out_dir, "/meta.txt.tmp "), strcat(out_dir, "/meta.txt"))))
    write_text(strcat(out_dir, "/metric.txt.tmp"), tostr(best_loss))
    exec(strcat("mv ", strcat(strcat(out_dir, "/metric.txt.tmp "), strcat(out_dir, "/metric.txt"))))

    # реестр прогонов: <out_dir>/../progression.txt (для kokan/weights/* — общий)
    let ppath = strcat(out_dir, "/../progression.txt")
    let prow = out_dir
    let prow = strcat(prow, "|")
    let prow = strcat(prow, tostr(dt))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, tostr(best_loss))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, tostr(ppl_best))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, tostr(best_acc))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, tostr(best_val_acc))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(best_epoch))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(prev_epochs + epoch))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(T))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(D))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(Dff))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(V))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, version())
    let prow = strcat(prow, "|")
    let prow = strcat(prow, tostr(wd))
    let prow = strcat(prow, "|")
    let prow = strcat(prow, itos(ntext))
    let prow = strcat(prow, chr(10))
    append_text(ppath, prow)

    print "saved ->", out_dir, "(best epoch", best_epoch, "val_loss", best_loss, ")"
else
    print "not improved, keeping previous best"
end
