# models/neiromantik/train_v3t.nr — СГЕНЕРИРОВАНО tools/gen_arch_v3.py.
# Линия neiromantik-v0.2-ru: обучение с нуля на русском, chunked window.
# T=245760 (×4), W=4096, nchunks=60 — окно данных; рецептивное поле = W.
# Внимание локально внутри чанка (рецептивное поле W), градиенты
# накапливаются по всем чанкам окна. Полный T-контекст НЕ заявлен.
#
# Usage: ni models/neiromantik/train_v3.nr [ids.nrw] [epochs] [out_dir]
#        [fresh|resume|best] [D] [Dff] [T] [eta0] [momentum] [W]
# Env: NEIROMANTIK_OPT=adamw, NEIROMANTIK_SCHED=cosine,
#      NEIROMANTIK_WARMUP, WD, CLIP, SEED, LS, METRIC_RESET, PROF,
#      NEIROMANTIK_GPU_GEMM=1 — это тот же gpu-мост, что и в v2.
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

func causal_mask(S, W)
    let i = 0
    while i < W
        let j = i + 1
        while j < W
            let S = setat(S, i, j, -1000000000)
            let j = j + 1
        end
        let i = i + 1
    end
    return S
end

func lab_mm(a, b, gpu)
    if gpu == 1
        return gpumatmul(a, b)
    end
    return matmul(a, b)
end

let ids_path = "kokan/ru_v02/ids/ids.nrw"
let max_epoch = 2
let out_dir = "kokan/weights/neiromantik-v0.2-ru"
let load_dir = out_dir
let resume = 0
let cfg_D = 256
let cfg_Dff = 512
let cfg_T = 245760
let cfg_W = 4096
let cfg_accum = 3
let cfg_eta0 = 0.0003
let cfg_momentum = 0.9
if argc() >= 1
    let ids_path = arg(0)
end
if argc() >= 2
    let max_epoch = tonum(arg(1))
end
if argc() >= 3
    let out_dir = arg(2)
end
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
end
if argc() >= 5
    let cfg_D = tonum(arg(4))
    if cfg_D < 8
        let cfg_D = 8
    end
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
if argc() >= 8
    let cfg_eta0 = tonum(arg(7))
    if cfg_eta0 <= 0
        let cfg_eta0 = 0.0003
    end
end
if argc() >= 9
    let cfg_momentum = tonum(arg(8))
    if cfg_momentum < 0
        let cfg_momentum = 0.9
    end
end
if argc() >= 10
    let cfg_W = tonum(arg(9))
    if cfg_W < 8
        let cfg_W = 8
    end
end
if argc() >= 11
    let cfg_accum = tonum(arg(10))
    if cfg_accum < 1
        let cfg_accum = 1
    end
end
let lab_seed = 1337
if slen(env("NEIROMANTIK_SEED")) > 0
    let lab_seed = tonum(env("NEIROMANTIK_SEED"))
end
let lab_adamw = 0
if streq(env("NEIROMANTIK_OPT"), "adamw") == 1
    let lab_adamw = 1
end
let lab_cos = 0
if streq(env("NEIROMANTIK_SCHED"), "cosine") == 1
    let lab_cos = 1
end
let lab_warm = 1
if slen(env("NEIROMANTIK_WARMUP")) > 0
    let lab_warm = tonum(env("NEIROMANTIK_WARMUP"))
    if lab_warm < 0
        let lab_warm = 0
    end
end
let lab_gpu = 0
if streq(env("NEIROMANTIK_GPU_GEMM"), "1") == 1
    let lab_gpu = 1
end
let prof = 0
if streq(env("NEIROMANTIK_PROF"), "1") == 1
    let prof = 1
end
let metric_reset = 0
if streq(env("NEIROMANTIK_METRIC_RESET"), "1") == 1
    let metric_reset = 1
end
let cfg_clip = 1.0
if slen(env("NEIROMANTIK_CLIP")) > 0
    let cfg_clip = tonum(env("NEIROMANTIK_CLIP"))
end
let cfg_wd = 0
if slen(env("NEIROMANTIK_WD")) > 0
    let cfg_wd = tonum(env("NEIROMANTIK_WD"))
end
let beta1 = 0.9
let beta2 = 0.999
let adam_eps = 0.000001
let opt_step = 0

let ids = load(ids_path)
let ntext = rows(ids)
let bpe_offset = 4096
let V = 0
let ii = 0
while ii < ntext
    let cp = at(ids, ii, 0)
    if cp - bpe_offset + 1 > V
        let V = cp - bpe_offset + 1
    end
    let ii = ii + 1
end
let vocab = ""
let vi = 0
while vi < V
    let vocab = strcat(vocab, chr(bpe_offset + vi))
    let vi = vi + 1
end
print "V3: ids=", ntext, " V=", V, " BPE_OFFSET=", bpe_offset
let T = cfg_T
if T > ntext - 1
    let T = ntext - 1
end
if T < 2
    let T = 2
end
let W = cfg_W
if W > T
    let W = T
end
if W < 2
    let W = 2
end
let nchunks = floor(T / W)
if nchunks < 1
    let nchunks = 1
end
let W = floor(T / nchunks)
let D = cfg_D
let Dff = cfg_Dff
let eta0 = cfg_eta0
let momentum = cfg_momentum
let grad_clip = cfg_clip
let wd = cfg_wd
if matcap() < W * W
    print "V3: FATAL matcap < W*W"
    exit(1)
end

# --- веса, оптимизатор и накопители градиентов ---
let We = zeros(1, 1)
let Pp = zeros(1, 1)
let Wq_1 = zeros(1, 1)
let Wq_2 = zeros(1, 1)
let Wq_3 = zeros(1, 1)
let Wq_4 = zeros(1, 1)
let Wk_1 = zeros(1, 1)
let Wk_2 = zeros(1, 1)
let Wk_3 = zeros(1, 1)
let Wk_4 = zeros(1, 1)
let Wv_1 = zeros(1, 1)
let Wv_2 = zeros(1, 1)
let Wv_3 = zeros(1, 1)
let Wv_4 = zeros(1, 1)
let Wo_1 = zeros(1, 1)
let Wo_2 = zeros(1, 1)
let Wo_3 = zeros(1, 1)
let Wo_4 = zeros(1, 1)
let Wf1a = zeros(1, 1)
let Wf2a = zeros(1, 1)
let Wf3a = zeros(1, 1)
let Wf4a = zeros(1, 1)
let Wf1b = zeros(1, 1)
let Wf2b = zeros(1, 1)
let Wf3b = zeros(1, 1)
let Wf4b = zeros(1, 1)
let Wh = zeros(1, 1)
let VWe = zeros(1, 1)
let VPp = zeros(1, 1)
let VWq_1 = zeros(1, 1)
let VWq_2 = zeros(1, 1)
let VWq_3 = zeros(1, 1)
let VWq_4 = zeros(1, 1)
let VWk_1 = zeros(1, 1)
let VWk_2 = zeros(1, 1)
let VWk_3 = zeros(1, 1)
let VWk_4 = zeros(1, 1)
let VWv_1 = zeros(1, 1)
let VWv_2 = zeros(1, 1)
let VWv_3 = zeros(1, 1)
let VWv_4 = zeros(1, 1)
let VWo_1 = zeros(1, 1)
let VWo_2 = zeros(1, 1)
let VWo_3 = zeros(1, 1)
let VWo_4 = zeros(1, 1)
let VWf1a = zeros(1, 1)
let VWf2a = zeros(1, 1)
let VWf3a = zeros(1, 1)
let VWf4a = zeros(1, 1)
let VWf1b = zeros(1, 1)
let VWf2b = zeros(1, 1)
let VWf3b = zeros(1, 1)
let VWf4b = zeros(1, 1)
let VWh = zeros(1, 1)
let SWe = zeros(1, 1)
let SPp = zeros(1, 1)
let SWq_1 = zeros(1, 1)
let SWq_2 = zeros(1, 1)
let SWq_3 = zeros(1, 1)
let SWq_4 = zeros(1, 1)
let SWk_1 = zeros(1, 1)
let SWk_2 = zeros(1, 1)
let SWk_3 = zeros(1, 1)
let SWk_4 = zeros(1, 1)
let SWv_1 = zeros(1, 1)
let SWv_2 = zeros(1, 1)
let SWv_3 = zeros(1, 1)
let SWv_4 = zeros(1, 1)
let SWo_1 = zeros(1, 1)
let SWo_2 = zeros(1, 1)
let SWo_3 = zeros(1, 1)
let SWo_4 = zeros(1, 1)
let SWf1a = zeros(1, 1)
let SWf2a = zeros(1, 1)
let SWf3a = zeros(1, 1)
let SWf4a = zeros(1, 1)
let SWf1b = zeros(1, 1)
let SWf2b = zeros(1, 1)
let SWf3b = zeros(1, 1)
let SWf4b = zeros(1, 1)
let SWh = zeros(1, 1)
let GWe = zeros(1, 1)
let GPp = zeros(1, 1)
let GWq_1 = zeros(1, 1)
let GWq_2 = zeros(1, 1)
let GWq_3 = zeros(1, 1)
let GWq_4 = zeros(1, 1)
let GWk_1 = zeros(1, 1)
let GWk_2 = zeros(1, 1)
let GWk_3 = zeros(1, 1)
let GWk_4 = zeros(1, 1)
let GWv_1 = zeros(1, 1)
let GWv_2 = zeros(1, 1)
let GWv_3 = zeros(1, 1)
let GWv_4 = zeros(1, 1)
let GWo_1 = zeros(1, 1)
let GWo_2 = zeros(1, 1)
let GWo_3 = zeros(1, 1)
let GWo_4 = zeros(1, 1)
let GWf1a = zeros(1, 1)
let GWf2a = zeros(1, 1)
let GWf3a = zeros(1, 1)
let GWf4a = zeros(1, 1)
let GWf1b = zeros(1, 1)
let GWf2b = zeros(1, 1)
let GWf3b = zeros(1, 1)
let GWf4b = zeros(1, 1)
let GWh = zeros(1, 1)
let can_resume = 0
if resume == 1
    let h = exec(strcat("test -f ", strcat(load_dir, "/Wh.nrw")))
    if h == 0
        let can_resume = 1
    end
end
if can_resume == 1
    print "V3: resuming from ", load_dir
    let We = load(strcat(load_dir, "/We.nrw"))
    let Pp = load(strcat(load_dir, "/Pp.nrw"))
    let Wq_1 = load(strcat(load_dir, "/Wq_1.nrw"))
    let Wq_2 = load(strcat(load_dir, "/Wq_2.nrw"))
    let Wq_3 = load(strcat(load_dir, "/Wq_3.nrw"))
    let Wq_4 = load(strcat(load_dir, "/Wq_4.nrw"))
    let Wk_1 = load(strcat(load_dir, "/Wk_1.nrw"))
    let Wk_2 = load(strcat(load_dir, "/Wk_2.nrw"))
    let Wk_3 = load(strcat(load_dir, "/Wk_3.nrw"))
    let Wk_4 = load(strcat(load_dir, "/Wk_4.nrw"))
    let Wv_1 = load(strcat(load_dir, "/Wv_1.nrw"))
    let Wv_2 = load(strcat(load_dir, "/Wv_2.nrw"))
    let Wv_3 = load(strcat(load_dir, "/Wv_3.nrw"))
    let Wv_4 = load(strcat(load_dir, "/Wv_4.nrw"))
    let Wo_1 = load(strcat(load_dir, "/Wo_1.nrw"))
    let Wo_2 = load(strcat(load_dir, "/Wo_2.nrw"))
    let Wo_3 = load(strcat(load_dir, "/Wo_3.nrw"))
    let Wo_4 = load(strcat(load_dir, "/Wo_4.nrw"))
    let Wf1a = load(strcat(load_dir, "/Wf1a.nrw"))
    let Wf2a = load(strcat(load_dir, "/Wf2a.nrw"))
    let Wf3a = load(strcat(load_dir, "/Wf3a.nrw"))
    let Wf4a = load(strcat(load_dir, "/Wf4a.nrw"))
    let Wf1b = load(strcat(load_dir, "/Wf1b.nrw"))
    let Wf2b = load(strcat(load_dir, "/Wf2b.nrw"))
    let Wf3b = load(strcat(load_dir, "/Wf3b.nrw"))
    let Wf4b = load(strcat(load_dir, "/Wf4b.nrw"))
    let Wh = load(strcat(load_dir, "/Wh.nrw"))
    let V = rows(We)
    let D = cols(We)
    let Dff = cols(Wf1a)
    if rows(Pp) != W
        print "V3: WARNING Pp rows=", rows(Pp), " != W=", W
    end
    let html = exec(strcat("test -f ", strcat(load_dir, "/VWe.nrw")))
    if html == 0
        let VWe = load(strcat(load_dir, "/VWe.nrw"))
        let VPp = load(strcat(load_dir, "/VPp.nrw"))
        let VWq_1 = load(strcat(load_dir, "/VWq_1.nrw"))
        let VWq_2 = load(strcat(load_dir, "/VWq_2.nrw"))
        let VWq_3 = load(strcat(load_dir, "/VWq_3.nrw"))
        let VWq_4 = load(strcat(load_dir, "/VWq_4.nrw"))
        let VWk_1 = load(strcat(load_dir, "/VWk_1.nrw"))
        let VWk_2 = load(strcat(load_dir, "/VWk_2.nrw"))
        let VWk_3 = load(strcat(load_dir, "/VWk_3.nrw"))
        let VWk_4 = load(strcat(load_dir, "/VWk_4.nrw"))
        let VWv_1 = load(strcat(load_dir, "/VWv_1.nrw"))
        let VWv_2 = load(strcat(load_dir, "/VWv_2.nrw"))
        let VWv_3 = load(strcat(load_dir, "/VWv_3.nrw"))
        let VWv_4 = load(strcat(load_dir, "/VWv_4.nrw"))
        let VWo_1 = load(strcat(load_dir, "/VWo_1.nrw"))
        let VWo_2 = load(strcat(load_dir, "/VWo_2.nrw"))
        let VWo_3 = load(strcat(load_dir, "/VWo_3.nrw"))
        let VWo_4 = load(strcat(load_dir, "/VWo_4.nrw"))
        let VWf1a = load(strcat(load_dir, "/VWf1a.nrw"))
        let VWf2a = load(strcat(load_dir, "/VWf2a.nrw"))
        let VWf3a = load(strcat(load_dir, "/VWf3a.nrw"))
        let VWf4a = load(strcat(load_dir, "/VWf4a.nrw"))
        let VWf1b = load(strcat(load_dir, "/VWf1b.nrw"))
        let VWf2b = load(strcat(load_dir, "/VWf2b.nrw"))
        let VWf3b = load(strcat(load_dir, "/VWf3b.nrw"))
        let VWf4b = load(strcat(load_dir, "/VWf4b.nrw"))
        let VWh = load(strcat(load_dir, "/VWh.nrw"))
    end
    let hsm = exec(strcat("test -f ", strcat(load_dir, "/SWe.nrw")))
    if hsm == 0
        let SWe = load(strcat(load_dir, "/SWe.nrw"))
        let SPp = load(strcat(load_dir, "/SPp.nrw"))
        let SWq_1 = load(strcat(load_dir, "/SWq_1.nrw"))
        let SWq_2 = load(strcat(load_dir, "/SWq_2.nrw"))
        let SWq_3 = load(strcat(load_dir, "/SWq_3.nrw"))
        let SWq_4 = load(strcat(load_dir, "/SWq_4.nrw"))
        let SWk_1 = load(strcat(load_dir, "/SWk_1.nrw"))
        let SWk_2 = load(strcat(load_dir, "/SWk_2.nrw"))
        let SWk_3 = load(strcat(load_dir, "/SWk_3.nrw"))
        let SWk_4 = load(strcat(load_dir, "/SWk_4.nrw"))
        let SWv_1 = load(strcat(load_dir, "/SWv_1.nrw"))
        let SWv_2 = load(strcat(load_dir, "/SWv_2.nrw"))
        let SWv_3 = load(strcat(load_dir, "/SWv_3.nrw"))
        let SWv_4 = load(strcat(load_dir, "/SWv_4.nrw"))
        let SWo_1 = load(strcat(load_dir, "/SWo_1.nrw"))
        let SWo_2 = load(strcat(load_dir, "/SWo_2.nrw"))
        let SWo_3 = load(strcat(load_dir, "/SWo_3.nrw"))
        let SWo_4 = load(strcat(load_dir, "/SWo_4.nrw"))
        let SWf1a = load(strcat(load_dir, "/SWf1a.nrw"))
        let SWf2a = load(strcat(load_dir, "/SWf2a.nrw"))
        let SWf3a = load(strcat(load_dir, "/SWf3a.nrw"))
        let SWf4a = load(strcat(load_dir, "/SWf4a.nrw"))
        let SWf1b = load(strcat(load_dir, "/SWf1b.nrw"))
        let SWf2b = load(strcat(load_dir, "/SWf2b.nrw"))
        let SWf3b = load(strcat(load_dir, "/SWf3b.nrw"))
        let SWf4b = load(strcat(load_dir, "/SWf4b.nrw"))
        let SWh = load(strcat(load_dir, "/SWh.nrw"))
    end
    let hm = exec(strcat("test -f ", strcat(load_dir, "/meta.txt")))
    if hm == 0
        let mt = read_text(strcat(load_dir, "/meta.txt"))
        let po = strfind(mt, "opt_step=")
        if po >= 0
            let opt_step = tonum(substr(mt, po + 9, 16))
        end
    end
else
    seed(lab_seed)
    let We = random(V, D, 0.02)
    let Pp = random(W, D, 0.02)
    let Wq_1 = random(D, D, 0.02)
    let Wk_1 = random(D, D, 0.02)
    let Wv_1 = random(D, D, 0.02)
    let Wo_1 = random(D, D, 0.02)
    let Wf1a = random(D, Dff, 0.02)
    let Wf1b = random(Dff, D, 0.02)
    let Wq_2 = random(D, D, 0.02)
    let Wk_2 = random(D, D, 0.02)
    let Wv_2 = random(D, D, 0.02)
    let Wo_2 = random(D, D, 0.02)
    let Wf2a = random(D, Dff, 0.02)
    let Wf2b = random(Dff, D, 0.02)
    let Wq_3 = random(D, D, 0.02)
    let Wk_3 = random(D, D, 0.02)
    let Wv_3 = random(D, D, 0.02)
    let Wo_3 = random(D, D, 0.02)
    let Wf3a = random(D, Dff, 0.02)
    let Wf3b = random(Dff, D, 0.02)
    let Wq_4 = random(D, D, 0.02)
    let Wk_4 = random(D, D, 0.02)
    let Wv_4 = random(D, D, 0.02)
    let Wo_4 = random(D, D, 0.02)
    let Wf4a = random(D, Dff, 0.02)
    let Wf4b = random(Dff, D, 0.02)
    let Wh = random(D, V, 0.02)
    let VWe = scalem(We, 0)
    let SWe = scalem(We, 0)
    let VPp = scalem(Pp, 0)
    let SPp = scalem(Pp, 0)
    let VWq_1 = scalem(Wq_1, 0)
    let SWq_1 = scalem(Wq_1, 0)
    let VWq_2 = scalem(Wq_2, 0)
    let SWq_2 = scalem(Wq_2, 0)
    let VWq_3 = scalem(Wq_3, 0)
    let SWq_3 = scalem(Wq_3, 0)
    let VWq_4 = scalem(Wq_4, 0)
    let SWq_4 = scalem(Wq_4, 0)
    let VWk_1 = scalem(Wk_1, 0)
    let SWk_1 = scalem(Wk_1, 0)
    let VWk_2 = scalem(Wk_2, 0)
    let SWk_2 = scalem(Wk_2, 0)
    let VWk_3 = scalem(Wk_3, 0)
    let SWk_3 = scalem(Wk_3, 0)
    let VWk_4 = scalem(Wk_4, 0)
    let SWk_4 = scalem(Wk_4, 0)
    let VWv_1 = scalem(Wv_1, 0)
    let SWv_1 = scalem(Wv_1, 0)
    let VWv_2 = scalem(Wv_2, 0)
    let SWv_2 = scalem(Wv_2, 0)
    let VWv_3 = scalem(Wv_3, 0)
    let SWv_3 = scalem(Wv_3, 0)
    let VWv_4 = scalem(Wv_4, 0)
    let SWv_4 = scalem(Wv_4, 0)
    let VWo_1 = scalem(Wo_1, 0)
    let SWo_1 = scalem(Wo_1, 0)
    let VWo_2 = scalem(Wo_2, 0)
    let SWo_2 = scalem(Wo_2, 0)
    let VWo_3 = scalem(Wo_3, 0)
    let SWo_3 = scalem(Wo_3, 0)
    let VWo_4 = scalem(Wo_4, 0)
    let SWo_4 = scalem(Wo_4, 0)
    let VWf1a = scalem(Wf1a, 0)
    let SWf1a = scalem(Wf1a, 0)
    let VWf2a = scalem(Wf2a, 0)
    let SWf2a = scalem(Wf2a, 0)
    let VWf3a = scalem(Wf3a, 0)
    let SWf3a = scalem(Wf3a, 0)
    let VWf4a = scalem(Wf4a, 0)
    let SWf4a = scalem(Wf4a, 0)
    let VWf1b = scalem(Wf1b, 0)
    let SWf1b = scalem(Wf1b, 0)
    let VWf2b = scalem(Wf2b, 0)
    let SWf2b = scalem(Wf2b, 0)
    let VWf3b = scalem(Wf3b, 0)
    let SWf3b = scalem(Wf3b, 0)
    let VWf4b = scalem(Wf4b, 0)
    let SWf4b = scalem(Wf4b, 0)
    let VWh = scalem(Wh, 0)
    let SWh = scalem(Wh, 0)
end
let GWe = scalem(We, 0)
let GPp = scalem(Pp, 0)
let GWq_1 = scalem(Wq_1, 0)
let GWq_2 = scalem(Wq_2, 0)
let GWq_3 = scalem(Wq_3, 0)
let GWq_4 = scalem(Wq_4, 0)
let GWk_1 = scalem(Wk_1, 0)
let GWk_2 = scalem(Wk_2, 0)
let GWk_3 = scalem(Wk_3, 0)
let GWk_4 = scalem(Wk_4, 0)
let GWv_1 = scalem(Wv_1, 0)
let GWv_2 = scalem(Wv_2, 0)
let GWv_3 = scalem(Wv_3, 0)
let GWv_4 = scalem(Wv_4, 0)
let GWo_1 = scalem(Wo_1, 0)
let GWo_2 = scalem(Wo_2, 0)
let GWo_3 = scalem(Wo_3, 0)
let GWo_4 = scalem(Wo_4, 0)
let GWf1a = scalem(Wf1a, 0)
let GWf2a = scalem(Wf2a, 0)
let GWf3a = scalem(Wf3a, 0)
let GWf4a = scalem(Wf4a, 0)
let GWf1b = scalem(Wf1b, 0)
let GWf2b = scalem(Wf2b, 0)
let GWf3b = scalem(Wf3b, 0)
let GWf4b = scalem(Wf4b, 0)
let GWh = scalem(Wh, 0)
print "V3: D=", D, " Dff=", Dff, " T=", T, " W=", W, " chunks=", nchunks, " V=", V, " layers=", 4, " adamw=", lab_adamw, " cosine=", lab_cos, " gpu=", lab_gpu, " seed=", lab_seed

let stride = T
let sc = 1 / sqrt(D)
let Cmask = zeros(W, W)
let mi = 0
while mi < W
    let mj = mi + 1
    while mj < W
        let Cmask = setat(Cmask, mi, mj, -1000000000)
        let mj = mj + 1
    end
    let mi = mi + 1
end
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
print "V3: windows=", win_total, " train=", train_wins, " val=", val_wins
let cmap = cmap_from_vocab(vocab)

let bWe = We
let bPp = Pp
let bWq_1 = Wq_1
let bWq_2 = Wq_2
let bWq_3 = Wq_3
let bWq_4 = Wq_4
let bWk_1 = Wk_1
let bWk_2 = Wk_2
let bWk_3 = Wk_3
let bWk_4 = Wk_4
let bWv_1 = Wv_1
let bWv_2 = Wv_2
let bWv_3 = Wv_3
let bWv_4 = Wv_4
let bWo_1 = Wo_1
let bWo_2 = Wo_2
let bWo_3 = Wo_3
let bWo_4 = Wo_4
let bWf1a = Wf1a
let bWf2a = Wf2a
let bWf3a = Wf3a
let bWf4a = Wf4a
let bWf1b = Wf1b
let bWf2b = Wf2b
let bWf3b = Wf3b
let bWf4b = Wf4b
let bWh = Wh
let epoch = 0
let t0 = time()
let best_seen = 1000000000
let best_epoch = 0
let best_loss_v = 0
let best_acc = 0
let best_val_acc = 0
let loss_v = 1
let val_loss = 1
let acc = 0
let val_acc = 0
let lr_last = eta0
exec(strcat("mkdir -p ", out_dir))
let hpath = strcat(out_dir, "/history.txt")
let bdir = strcat(out_dir, "/best")
let mpath = strcat(out_dir, "/metric.txt")
let prev = 1000000000
if exec(strcat("test -f ", mpath)) == 0
    let prev = tonum(read_text(mpath))
    if metric_reset == 1
        print "V3: metric reset from ", prev
        let prev = 1000000000
    end
end

let accum = cfg_accum
if accum > nchunks
    let accum = nchunks
end
if accum < 1
    let accum = 1
end
print "V3: accum_chunks=", accum, " steps_per_window=", floor((nchunks + accum - 1) / accum)

let shard_id = 0
let nshards = 1
if slen(env("NEIROMANTIK_SHARD")) > 0
    let shard_id = tonum(env("NEIROMANTIK_SHARD"))
end
if slen(env("NEIROMANTIK_NSHARDS")) > 0
    let nshards = tonum(env("NEIROMANTIK_NSHARDS"))
end
if nshards < 1
    let nshards = 1
end
if shard_id < 0
    let shard_id = 0
end
if shard_id >= nshards
    let shard_id = nshards - 1
end
print "V3 SHARD id=", shard_id, " n=", nshards

while epoch < max_epoch
    let start = 0
    let wi = 0
    let pwin = 0
    let local_wins = 0
    let loss_sum = 0
    let correct_sum = 0
    let total_sum = 0
    while wi < train_wins
        let owned = wi - floor(wi / nshards) * nshards
        if owned != shard_id
            let wi = wi + 1
            let start = start + stride
        end
        if owned == shard_id
        let local_wins = local_wins + 1
        let chk = 0
        let accn = 0
        while chk < nchunks
            if accn == 0
                let win_loss = 0
                let GWe = scalem(GWe, 0)
                let GPp = scalem(GPp, 0)
                let GWq_1 = scalem(GWq_1, 0)
                let GWq_2 = scalem(GWq_2, 0)
                let GWq_3 = scalem(GWq_3, 0)
                let GWq_4 = scalem(GWq_4, 0)
                let GWk_1 = scalem(GWk_1, 0)
                let GWk_2 = scalem(GWk_2, 0)
                let GWk_3 = scalem(GWk_3, 0)
                let GWk_4 = scalem(GWk_4, 0)
                let GWv_1 = scalem(GWv_1, 0)
                let GWv_2 = scalem(GWv_2, 0)
                let GWv_3 = scalem(GWv_3, 0)
                let GWv_4 = scalem(GWv_4, 0)
                let GWo_1 = scalem(GWo_1, 0)
                let GWo_2 = scalem(GWo_2, 0)
                let GWo_3 = scalem(GWo_3, 0)
                let GWo_4 = scalem(GWo_4, 0)
                let GWf1a = scalem(GWf1a, 0)
                let GWf2a = scalem(GWf2a, 0)
                let GWf3a = scalem(GWf3a, 0)
                let GWf4a = scalem(GWf4a, 0)
                let GWf1b = scalem(GWf1b, 0)
                let GWf2b = scalem(GWf2b, 0)
                let GWf3b = scalem(GWf3b, 0)
                let GWf4b = scalem(GWf4b, 0)
                let GWh = scalem(GWh, 0)
            end
            let cstart = start + chk * W
            tape_start()
            gc()
            let X = zeros(W, V)
            let Y = zeros(W, V)
            let ti = 0
            while ti < W
                let vc = at(cmap, at(ids, cstart + ti, 0), 0)
                let nc = at(cmap, at(ids, cstart + ti + 1, 0), 0)
                let X = setat(X, ti, vc, 1)
                let Y = setat(Y, ti, nc, 1)
                let ti = ti + 1
            end
            let E = addm(lab_mm(X, We, lab_gpu), Pp)
            let Q = lab_mm(E, Wq_1, lab_gpu)
            let K = lab_mm(E, Wk_1, lab_gpu)
            let Vv = lab_mm(E, Wv_1, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_1, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu)), Wf1b, lab_gpu)
            let H = addm(H, F)
            # блок 1 закончен
            let Q = lab_mm(E, Wq_2, lab_gpu)
            let K = lab_mm(E, Wk_2, lab_gpu)
            let Vv = lab_mm(E, Wv_2, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_2, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu)), Wf2b, lab_gpu)
            let H = addm(H, F)
            # блок 2 закончен
            let Q = lab_mm(E, Wq_3, lab_gpu)
            let K = lab_mm(E, Wk_3, lab_gpu)
            let Vv = lab_mm(E, Wv_3, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_3, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf3a, lab_gpu)), Wf3b, lab_gpu)
            let H = addm(H, F)
            # блок 3 закончен
            let Q = lab_mm(E, Wq_4, lab_gpu)
            let K = lab_mm(E, Wk_4, lab_gpu)
            let Vv = lab_mm(E, Wv_4, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_4, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf4a, lab_gpu)), Wf4b, lab_gpu)
            let H = addm(H, F)
            # блок 4 закончен
            let Z = lab_mm(H, Wh, lab_gpu)
            let Pr = softmax(Z)
            let closs = crossentropy(Pr, Y)
            backward(closs, ones(1, 1))
            let win_loss = win_loss + at(closs, 0, 0)
            let GWe = addm(GWe, grad_of(We))
            let GPp = addm(GPp, grad_of(Pp))
            let GWq_1 = addm(GWq_1, grad_of(Wq_1))
            let GWq_2 = addm(GWq_2, grad_of(Wq_2))
            let GWq_3 = addm(GWq_3, grad_of(Wq_3))
            let GWq_4 = addm(GWq_4, grad_of(Wq_4))
            let GWk_1 = addm(GWk_1, grad_of(Wk_1))
            let GWk_2 = addm(GWk_2, grad_of(Wk_2))
            let GWk_3 = addm(GWk_3, grad_of(Wk_3))
            let GWk_4 = addm(GWk_4, grad_of(Wk_4))
            let GWv_1 = addm(GWv_1, grad_of(Wv_1))
            let GWv_2 = addm(GWv_2, grad_of(Wv_2))
            let GWv_3 = addm(GWv_3, grad_of(Wv_3))
            let GWv_4 = addm(GWv_4, grad_of(Wv_4))
            let GWo_1 = addm(GWo_1, grad_of(Wo_1))
            let GWo_2 = addm(GWo_2, grad_of(Wo_2))
            let GWo_3 = addm(GWo_3, grad_of(Wo_3))
            let GWo_4 = addm(GWo_4, grad_of(Wo_4))
            let GWf1a = addm(GWf1a, grad_of(Wf1a))
            let GWf2a = addm(GWf2a, grad_of(Wf2a))
            let GWf3a = addm(GWf3a, grad_of(Wf3a))
            let GWf4a = addm(GWf4a, grad_of(Wf4a))
            let GWf1b = addm(GWf1b, grad_of(Wf1b))
            let GWf2b = addm(GWf2b, grad_of(Wf2b))
            let GWf3b = addm(GWf3b, grad_of(Wf3b))
            let GWf4b = addm(GWf4b, grad_of(Wf4b))
            let GWh = addm(GWh, grad_of(Wh))
            let ti = 0
            while ti < W
                let pred = argmaxrow(Pr, ti)
                let want = at(cmap, at(ids, cstart + ti + 1, 0), 0)
                if pred == want
                    let correct_sum = correct_sum + 1
                end
                let ti = ti + 1
            end
            let total_sum = total_sum + W
            let chk = chk + 1
            let accn = accn + 1
            let do_step = 0
            if accn >= accum
                let do_step = 1
            end
            if chk >= nchunks
                let do_step = 1
            end
            if do_step == 1
                let total_epochs = max_epoch
                if total_epochs < 1
                    let total_epochs = 1
                end
                let epf = epoch
                if epf < lab_warm
                    let eta_t = eta0 * (epf + 1) / lab_warm
                else
                    if lab_cos == 1
                        let frac = (epf - lab_warm) / (total_epochs - lab_warm)
                        if frac > 1
                            let frac = 1
                        end
                        let eta_t = eta0 * (0.05 + 0.95 * (1 + lab_cos(3.141592653589793 * frac)) / 2)
                    else
                        let eta_t = eta0 * (1 - 0.9 * epf / total_epochs)
                    end
                end
                let lr_last = eta_t
                let inv_acc = 1 / accn
                let gWe = scalem(GWe, inv_acc)
                let gPp = scalem(GPp, inv_acc)
                let gWq_1 = scalem(GWq_1, inv_acc)
                let gWq_2 = scalem(GWq_2, inv_acc)
                let gWq_3 = scalem(GWq_3, inv_acc)
                let gWq_4 = scalem(GWq_4, inv_acc)
                let gWk_1 = scalem(GWk_1, inv_acc)
                let gWk_2 = scalem(GWk_2, inv_acc)
                let gWk_3 = scalem(GWk_3, inv_acc)
                let gWk_4 = scalem(GWk_4, inv_acc)
                let gWv_1 = scalem(GWv_1, inv_acc)
                let gWv_2 = scalem(GWv_2, inv_acc)
                let gWv_3 = scalem(GWv_3, inv_acc)
                let gWv_4 = scalem(GWv_4, inv_acc)
                let gWo_1 = scalem(GWo_1, inv_acc)
                let gWo_2 = scalem(GWo_2, inv_acc)
                let gWo_3 = scalem(GWo_3, inv_acc)
                let gWo_4 = scalem(GWo_4, inv_acc)
                let gWf1a = scalem(GWf1a, inv_acc)
                let gWf2a = scalem(GWf2a, inv_acc)
                let gWf3a = scalem(GWf3a, inv_acc)
                let gWf4a = scalem(GWf4a, inv_acc)
                let gWf1b = scalem(GWf1b, inv_acc)
                let gWf2b = scalem(GWf2b, inv_acc)
                let gWf3b = scalem(GWf3b, inv_acc)
                let gWf4b = scalem(GWf4b, inv_acc)
                let gWh = scalem(GWh, inv_acc)
                let g2 = 0
                let g2 = g2 + at(sum(sum(mulm(gWe, gWe), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gPp, gPp), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWq_1, gWq_1), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWq_2, gWq_2), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWq_3, gWq_3), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWq_4, gWq_4), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWk_1, gWk_1), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWk_2, gWk_2), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWk_3, gWk_3), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWk_4, gWk_4), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWv_1, gWv_1), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWv_2, gWv_2), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWv_3, gWv_3), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWv_4, gWv_4), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWo_1, gWo_1), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWo_2, gWo_2), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWo_3, gWo_3), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWo_4, gWo_4), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf1a, gWf1a), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf2a, gWf2a), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf3a, gWf3a), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf4a, gWf4a), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf1b, gWf1b), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf2b, gWf2b), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf3b, gWf3b), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWf4b, gWf4b), 1), 0), 0, 0)
                let g2 = g2 + at(sum(sum(mulm(gWh, gWh), 1), 0), 0, 0)
                let gn = sqrt(g2)
                let gscale = 1
                if gn > grad_clip
                    let gscale = grad_clip / gn
                end
                let step = eta_t * gscale
                if lab_adamw == 1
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
                    let VWq_1 = addm(scalem(VWq_1, beta1), scalem(gWq_1, (1 - beta1) * gscale))
                    let SWq_1 = addm(scalem(SWq_1, beta2), scalem(mulm(gWq_1, gWq_1), (1 - beta2) * gscale * gscale))
                    let dWq_1 = lab_adam_delta(VWq_1, SWq_1, Wq_1, bc1, bc2, wd, adam_eps)
                    let Wq_1 = subm(Wq_1, scalem(dWq_1, eta_t))
                    let VWq_2 = addm(scalem(VWq_2, beta1), scalem(gWq_2, (1 - beta1) * gscale))
                    let SWq_2 = addm(scalem(SWq_2, beta2), scalem(mulm(gWq_2, gWq_2), (1 - beta2) * gscale * gscale))
                    let dWq_2 = lab_adam_delta(VWq_2, SWq_2, Wq_2, bc1, bc2, wd, adam_eps)
                    let Wq_2 = subm(Wq_2, scalem(dWq_2, eta_t))
                    let VWq_3 = addm(scalem(VWq_3, beta1), scalem(gWq_3, (1 - beta1) * gscale))
                    let SWq_3 = addm(scalem(SWq_3, beta2), scalem(mulm(gWq_3, gWq_3), (1 - beta2) * gscale * gscale))
                    let dWq_3 = lab_adam_delta(VWq_3, SWq_3, Wq_3, bc1, bc2, wd, adam_eps)
                    let Wq_3 = subm(Wq_3, scalem(dWq_3, eta_t))
                    let VWq_4 = addm(scalem(VWq_4, beta1), scalem(gWq_4, (1 - beta1) * gscale))
                    let SWq_4 = addm(scalem(SWq_4, beta2), scalem(mulm(gWq_4, gWq_4), (1 - beta2) * gscale * gscale))
                    let dWq_4 = lab_adam_delta(VWq_4, SWq_4, Wq_4, bc1, bc2, wd, adam_eps)
                    let Wq_4 = subm(Wq_4, scalem(dWq_4, eta_t))
                    let VWk_1 = addm(scalem(VWk_1, beta1), scalem(gWk_1, (1 - beta1) * gscale))
                    let SWk_1 = addm(scalem(SWk_1, beta2), scalem(mulm(gWk_1, gWk_1), (1 - beta2) * gscale * gscale))
                    let dWk_1 = lab_adam_delta(VWk_1, SWk_1, Wk_1, bc1, bc2, wd, adam_eps)
                    let Wk_1 = subm(Wk_1, scalem(dWk_1, eta_t))
                    let VWk_2 = addm(scalem(VWk_2, beta1), scalem(gWk_2, (1 - beta1) * gscale))
                    let SWk_2 = addm(scalem(SWk_2, beta2), scalem(mulm(gWk_2, gWk_2), (1 - beta2) * gscale * gscale))
                    let dWk_2 = lab_adam_delta(VWk_2, SWk_2, Wk_2, bc1, bc2, wd, adam_eps)
                    let Wk_2 = subm(Wk_2, scalem(dWk_2, eta_t))
                    let VWk_3 = addm(scalem(VWk_3, beta1), scalem(gWk_3, (1 - beta1) * gscale))
                    let SWk_3 = addm(scalem(SWk_3, beta2), scalem(mulm(gWk_3, gWk_3), (1 - beta2) * gscale * gscale))
                    let dWk_3 = lab_adam_delta(VWk_3, SWk_3, Wk_3, bc1, bc2, wd, adam_eps)
                    let Wk_3 = subm(Wk_3, scalem(dWk_3, eta_t))
                    let VWk_4 = addm(scalem(VWk_4, beta1), scalem(gWk_4, (1 - beta1) * gscale))
                    let SWk_4 = addm(scalem(SWk_4, beta2), scalem(mulm(gWk_4, gWk_4), (1 - beta2) * gscale * gscale))
                    let dWk_4 = lab_adam_delta(VWk_4, SWk_4, Wk_4, bc1, bc2, wd, adam_eps)
                    let Wk_4 = subm(Wk_4, scalem(dWk_4, eta_t))
                    let VWv_1 = addm(scalem(VWv_1, beta1), scalem(gWv_1, (1 - beta1) * gscale))
                    let SWv_1 = addm(scalem(SWv_1, beta2), scalem(mulm(gWv_1, gWv_1), (1 - beta2) * gscale * gscale))
                    let dWv_1 = lab_adam_delta(VWv_1, SWv_1, Wv_1, bc1, bc2, wd, adam_eps)
                    let Wv_1 = subm(Wv_1, scalem(dWv_1, eta_t))
                    let VWv_2 = addm(scalem(VWv_2, beta1), scalem(gWv_2, (1 - beta1) * gscale))
                    let SWv_2 = addm(scalem(SWv_2, beta2), scalem(mulm(gWv_2, gWv_2), (1 - beta2) * gscale * gscale))
                    let dWv_2 = lab_adam_delta(VWv_2, SWv_2, Wv_2, bc1, bc2, wd, adam_eps)
                    let Wv_2 = subm(Wv_2, scalem(dWv_2, eta_t))
                    let VWv_3 = addm(scalem(VWv_3, beta1), scalem(gWv_3, (1 - beta1) * gscale))
                    let SWv_3 = addm(scalem(SWv_3, beta2), scalem(mulm(gWv_3, gWv_3), (1 - beta2) * gscale * gscale))
                    let dWv_3 = lab_adam_delta(VWv_3, SWv_3, Wv_3, bc1, bc2, wd, adam_eps)
                    let Wv_3 = subm(Wv_3, scalem(dWv_3, eta_t))
                    let VWv_4 = addm(scalem(VWv_4, beta1), scalem(gWv_4, (1 - beta1) * gscale))
                    let SWv_4 = addm(scalem(SWv_4, beta2), scalem(mulm(gWv_4, gWv_4), (1 - beta2) * gscale * gscale))
                    let dWv_4 = lab_adam_delta(VWv_4, SWv_4, Wv_4, bc1, bc2, wd, adam_eps)
                    let Wv_4 = subm(Wv_4, scalem(dWv_4, eta_t))
                    let VWo_1 = addm(scalem(VWo_1, beta1), scalem(gWo_1, (1 - beta1) * gscale))
                    let SWo_1 = addm(scalem(SWo_1, beta2), scalem(mulm(gWo_1, gWo_1), (1 - beta2) * gscale * gscale))
                    let dWo_1 = lab_adam_delta(VWo_1, SWo_1, Wo_1, bc1, bc2, wd, adam_eps)
                    let Wo_1 = subm(Wo_1, scalem(dWo_1, eta_t))
                    let VWo_2 = addm(scalem(VWo_2, beta1), scalem(gWo_2, (1 - beta1) * gscale))
                    let SWo_2 = addm(scalem(SWo_2, beta2), scalem(mulm(gWo_2, gWo_2), (1 - beta2) * gscale * gscale))
                    let dWo_2 = lab_adam_delta(VWo_2, SWo_2, Wo_2, bc1, bc2, wd, adam_eps)
                    let Wo_2 = subm(Wo_2, scalem(dWo_2, eta_t))
                    let VWo_3 = addm(scalem(VWo_3, beta1), scalem(gWo_3, (1 - beta1) * gscale))
                    let SWo_3 = addm(scalem(SWo_3, beta2), scalem(mulm(gWo_3, gWo_3), (1 - beta2) * gscale * gscale))
                    let dWo_3 = lab_adam_delta(VWo_3, SWo_3, Wo_3, bc1, bc2, wd, adam_eps)
                    let Wo_3 = subm(Wo_3, scalem(dWo_3, eta_t))
                    let VWo_4 = addm(scalem(VWo_4, beta1), scalem(gWo_4, (1 - beta1) * gscale))
                    let SWo_4 = addm(scalem(SWo_4, beta2), scalem(mulm(gWo_4, gWo_4), (1 - beta2) * gscale * gscale))
                    let dWo_4 = lab_adam_delta(VWo_4, SWo_4, Wo_4, bc1, bc2, wd, adam_eps)
                    let Wo_4 = subm(Wo_4, scalem(dWo_4, eta_t))
                    let VWf1a = addm(scalem(VWf1a, beta1), scalem(gWf1a, (1 - beta1) * gscale))
                    let SWf1a = addm(scalem(SWf1a, beta2), scalem(mulm(gWf1a, gWf1a), (1 - beta2) * gscale * gscale))
                    let dWf1a = lab_adam_delta(VWf1a, SWf1a, Wf1a, bc1, bc2, wd, adam_eps)
                    let Wf1a = subm(Wf1a, scalem(dWf1a, eta_t))
                    let VWf2a = addm(scalem(VWf2a, beta1), scalem(gWf2a, (1 - beta1) * gscale))
                    let SWf2a = addm(scalem(SWf2a, beta2), scalem(mulm(gWf2a, gWf2a), (1 - beta2) * gscale * gscale))
                    let dWf2a = lab_adam_delta(VWf2a, SWf2a, Wf2a, bc1, bc2, wd, adam_eps)
                    let Wf2a = subm(Wf2a, scalem(dWf2a, eta_t))
                    let VWf3a = addm(scalem(VWf3a, beta1), scalem(gWf3a, (1 - beta1) * gscale))
                    let SWf3a = addm(scalem(SWf3a, beta2), scalem(mulm(gWf3a, gWf3a), (1 - beta2) * gscale * gscale))
                    let dWf3a = lab_adam_delta(VWf3a, SWf3a, Wf3a, bc1, bc2, wd, adam_eps)
                    let Wf3a = subm(Wf3a, scalem(dWf3a, eta_t))
                    let VWf4a = addm(scalem(VWf4a, beta1), scalem(gWf4a, (1 - beta1) * gscale))
                    let SWf4a = addm(scalem(SWf4a, beta2), scalem(mulm(gWf4a, gWf4a), (1 - beta2) * gscale * gscale))
                    let dWf4a = lab_adam_delta(VWf4a, SWf4a, Wf4a, bc1, bc2, wd, adam_eps)
                    let Wf4a = subm(Wf4a, scalem(dWf4a, eta_t))
                    let VWf1b = addm(scalem(VWf1b, beta1), scalem(gWf1b, (1 - beta1) * gscale))
                    let SWf1b = addm(scalem(SWf1b, beta2), scalem(mulm(gWf1b, gWf1b), (1 - beta2) * gscale * gscale))
                    let dWf1b = lab_adam_delta(VWf1b, SWf1b, Wf1b, bc1, bc2, wd, adam_eps)
                    let Wf1b = subm(Wf1b, scalem(dWf1b, eta_t))
                    let VWf2b = addm(scalem(VWf2b, beta1), scalem(gWf2b, (1 - beta1) * gscale))
                    let SWf2b = addm(scalem(SWf2b, beta2), scalem(mulm(gWf2b, gWf2b), (1 - beta2) * gscale * gscale))
                    let dWf2b = lab_adam_delta(VWf2b, SWf2b, Wf2b, bc1, bc2, wd, adam_eps)
                    let Wf2b = subm(Wf2b, scalem(dWf2b, eta_t))
                    let VWf3b = addm(scalem(VWf3b, beta1), scalem(gWf3b, (1 - beta1) * gscale))
                    let SWf3b = addm(scalem(SWf3b, beta2), scalem(mulm(gWf3b, gWf3b), (1 - beta2) * gscale * gscale))
                    let dWf3b = lab_adam_delta(VWf3b, SWf3b, Wf3b, bc1, bc2, wd, adam_eps)
                    let Wf3b = subm(Wf3b, scalem(dWf3b, eta_t))
                    let VWf4b = addm(scalem(VWf4b, beta1), scalem(gWf4b, (1 - beta1) * gscale))
                    let SWf4b = addm(scalem(SWf4b, beta2), scalem(mulm(gWf4b, gWf4b), (1 - beta2) * gscale * gscale))
                    let dWf4b = lab_adam_delta(VWf4b, SWf4b, Wf4b, bc1, bc2, wd, adam_eps)
                    let Wf4b = subm(Wf4b, scalem(dWf4b, eta_t))
                    let VWh = addm(scalem(VWh, beta1), scalem(gWh, (1 - beta1) * gscale))
                    let SWh = addm(scalem(SWh, beta2), scalem(mulm(gWh, gWh), (1 - beta2) * gscale * gscale))
                    let dWh = lab_adam_delta(VWh, SWh, Wh, bc1, bc2, wd, adam_eps)
                    let Wh = subm(Wh, scalem(dWh, eta_t))
                else
                    let VWe = addm(scalem(VWe, momentum), scalem(gWe, step))
                    let We = subm(We, VWe)
                    let VPp = addm(scalem(VPp, momentum), scalem(gPp, step))
                    let Pp = subm(Pp, VPp)
                    let VWq_1 = addm(scalem(VWq_1, momentum), scalem(gWq_1, step))
                    let Wq_1 = subm(Wq_1, VWq_1)
                    let VWq_2 = addm(scalem(VWq_2, momentum), scalem(gWq_2, step))
                    let Wq_2 = subm(Wq_2, VWq_2)
                    let VWq_3 = addm(scalem(VWq_3, momentum), scalem(gWq_3, step))
                    let Wq_3 = subm(Wq_3, VWq_3)
                    let VWq_4 = addm(scalem(VWq_4, momentum), scalem(gWq_4, step))
                    let Wq_4 = subm(Wq_4, VWq_4)
                    let VWk_1 = addm(scalem(VWk_1, momentum), scalem(gWk_1, step))
                    let Wk_1 = subm(Wk_1, VWk_1)
                    let VWk_2 = addm(scalem(VWk_2, momentum), scalem(gWk_2, step))
                    let Wk_2 = subm(Wk_2, VWk_2)
                    let VWk_3 = addm(scalem(VWk_3, momentum), scalem(gWk_3, step))
                    let Wk_3 = subm(Wk_3, VWk_3)
                    let VWk_4 = addm(scalem(VWk_4, momentum), scalem(gWk_4, step))
                    let Wk_4 = subm(Wk_4, VWk_4)
                    let VWv_1 = addm(scalem(VWv_1, momentum), scalem(gWv_1, step))
                    let Wv_1 = subm(Wv_1, VWv_1)
                    let VWv_2 = addm(scalem(VWv_2, momentum), scalem(gWv_2, step))
                    let Wv_2 = subm(Wv_2, VWv_2)
                    let VWv_3 = addm(scalem(VWv_3, momentum), scalem(gWv_3, step))
                    let Wv_3 = subm(Wv_3, VWv_3)
                    let VWv_4 = addm(scalem(VWv_4, momentum), scalem(gWv_4, step))
                    let Wv_4 = subm(Wv_4, VWv_4)
                    let VWo_1 = addm(scalem(VWo_1, momentum), scalem(gWo_1, step))
                    let Wo_1 = subm(Wo_1, VWo_1)
                    let VWo_2 = addm(scalem(VWo_2, momentum), scalem(gWo_2, step))
                    let Wo_2 = subm(Wo_2, VWo_2)
                    let VWo_3 = addm(scalem(VWo_3, momentum), scalem(gWo_3, step))
                    let Wo_3 = subm(Wo_3, VWo_3)
                    let VWo_4 = addm(scalem(VWo_4, momentum), scalem(gWo_4, step))
                    let Wo_4 = subm(Wo_4, VWo_4)
                    let VWf1a = addm(scalem(VWf1a, momentum), scalem(gWf1a, step))
                    let Wf1a = subm(Wf1a, VWf1a)
                    let VWf2a = addm(scalem(VWf2a, momentum), scalem(gWf2a, step))
                    let Wf2a = subm(Wf2a, VWf2a)
                    let VWf3a = addm(scalem(VWf3a, momentum), scalem(gWf3a, step))
                    let Wf3a = subm(Wf3a, VWf3a)
                    let VWf4a = addm(scalem(VWf4a, momentum), scalem(gWf4a, step))
                    let Wf4a = subm(Wf4a, VWf4a)
                    let VWf1b = addm(scalem(VWf1b, momentum), scalem(gWf1b, step))
                    let Wf1b = subm(Wf1b, VWf1b)
                    let VWf2b = addm(scalem(VWf2b, momentum), scalem(gWf2b, step))
                    let Wf2b = subm(Wf2b, VWf2b)
                    let VWf3b = addm(scalem(VWf3b, momentum), scalem(gWf3b, step))
                    let Wf3b = subm(Wf3b, VWf3b)
                    let VWf4b = addm(scalem(VWf4b, momentum), scalem(gWf4b, step))
                    let Wf4b = subm(Wf4b, VWf4b)
                    let VWh = addm(scalem(VWh, momentum), scalem(gWh, step))
                    let Wh = subm(Wh, VWh)
                end
                let loss_sum = loss_sum + win_loss / nchunks
                let accn = 0
            end
        end
        let wi = wi + 1
        let start = start + stride
        let pwin = pwin + 1
        if pwin >= 10
            print "V3 progress epoch=", epoch, " win=", wi, "/", train_wins, " loss=", loss_sum / local_wins, " elapsed_s=", time() - t0
            let pwin = 0
        end
        end
    end
    let v_loss_sum = 0
    let v_correct_sum = 0
    let v_total_sum = 0
    let vwi = 0
    let vstart = train_wins * stride
    tape_stop()
    while vwi < val_wins
        let chk = 0
        while chk < nchunks
            let cstart = vstart + chk * W
            gc()
            let X = zeros(W, V)
            let Y = zeros(W, V)
            let ti = 0
            while ti < W
                let vc = at(cmap, at(ids, cstart + ti, 0), 0)
                let nc = at(cmap, at(ids, cstart + ti + 1, 0), 0)
                let X = setat(X, ti, vc, 1)
                let Y = setat(Y, ti, nc, 1)
                let ti = ti + 1
            end
            let E = addm(lab_mm(X, We, lab_gpu), Pp)
            let Q = lab_mm(E, Wq_1, lab_gpu)
            let K = lab_mm(E, Wk_1, lab_gpu)
            let Vv = lab_mm(E, Wv_1, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_1, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu)), Wf1b, lab_gpu)
            let H = addm(H, F)
            let Q = lab_mm(E, Wq_2, lab_gpu)
            let K = lab_mm(E, Wk_2, lab_gpu)
            let Vv = lab_mm(E, Wv_2, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_2, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu)), Wf2b, lab_gpu)
            let H = addm(H, F)
            let Q = lab_mm(E, Wq_3, lab_gpu)
            let K = lab_mm(E, Wk_3, lab_gpu)
            let Vv = lab_mm(E, Wv_3, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_3, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf3a, lab_gpu)), Wf3b, lab_gpu)
            let H = addm(H, F)
            let Q = lab_mm(E, Wq_4, lab_gpu)
            let K = lab_mm(E, Wk_4, lab_gpu)
            let Vv = lab_mm(E, Wv_4, lab_gpu)
            let S = scalem(lab_mm(Q, transpose(K), lab_gpu), sc)
            let A = softmax(addm(S, Cmask))
            let C = lab_mm(A, Vv, lab_gpu)
            let H = addm(E, lab_mm(C, Wo_4, lab_gpu))
            let F = lab_mm(relu(lab_mm(H, Wf4a, lab_gpu)), Wf4b, lab_gpu)
            let H = addm(H, F)
            let Z = lab_mm(H, Wh, lab_gpu)
            let Pr = softmax(Z)
            let vloss = crossentropy(Pr, Y)
            let v_loss_sum = v_loss_sum + at(vloss, 0, 0)
            let ti = 0
            while ti < W
                let pred = argmaxrow(Pr, ti)
                let want = at(cmap, at(ids, cstart + ti + 1, 0), 0)
                if pred == want
                    let v_correct_sum = v_correct_sum + 1
                end
                let ti = ti + 1
            end
            let v_total_sum = v_total_sum + W
            let chk = chk + 1
        end
        let vwi = vwi + 1
        let vstart = vstart + stride
    end
    let epoch = epoch + 1
    if train_wins > 0
        let loss_v = loss_sum / local_wins
        let acc = correct_sum / total_sum
    else
        let loss_v = 1000000000
        let acc = 0
    end
    let val_chunks = val_wins * nchunks
    if val_chunks > 0
        let val_loss = v_loss_sum / val_chunks
        let val_acc = v_correct_sum / v_total_sum
    else
        let val_loss = loss_v
        let val_acc = acc
    end
    print "V3 epoch=", epoch, " loss=", loss_v, " val_loss=", val_loss, " acc=", acc, " val_acc=", val_acc, " lr=", lr_last
    if val_loss < best_seen
        let best_seen = val_loss
        let best_epoch = epoch
        let best_loss_v = loss_v
        let best_acc = acc
        let best_val_acc = val_acc
        let bWe = We
        let bPp = Pp
        let bWq_1 = Wq_1
        let bWq_2 = Wq_2
        let bWq_3 = Wq_3
        let bWq_4 = Wq_4
        let bWk_1 = Wk_1
        let bWk_2 = Wk_2
        let bWk_3 = Wk_3
        let bWk_4 = Wk_4
        let bWv_1 = Wv_1
        let bWv_2 = Wv_2
        let bWv_3 = Wv_3
        let bWv_4 = Wv_4
        let bWo_1 = Wo_1
        let bWo_2 = Wo_2
        let bWo_3 = Wo_3
        let bWo_4 = Wo_4
        let bWf1a = Wf1a
        let bWf2a = Wf2a
        let bWf3a = Wf3a
        let bWf4a = Wf4a
        let bWf1b = Wf1b
        let bWf2b = Wf2b
        let bWf3b = Wf3b
        let bWf4b = Wf4b
        let bWh = Wh
        let hline = "epoch_run="
        let hline = strcat(hline, itos(epoch))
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
        let hline = strcat(hline, " W=")
        let hline = strcat(hline, itos(W))
        let hline = strcat(hline, chr(10))
        append_text(hpath, hline)
        print "V3 improved: epoch ", epoch, " val_loss ", val_loss
    end
end

let dt = time() - t0
let ppl_best = exp(best_seen)
print "RESULT v3 loss=", best_loss_v, " val_loss=", best_seen, " ppl=", ppl_best, " acc=", best_acc, " val_acc=", best_val_acc, " epoch=", best_epoch, " time=", dt, " wins=", local_wins, " chunks=", nchunks, " lr=", lr_last, " layers=4"
if best_seen < prev
    print "V3: saving best"
    exec(strcat("mkdir -p ", bdir))
    save(bWe, strcat(bdir, "/We.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/We.nrw.tmp "), strcat(bdir, "/We.nrw"))))
    save(bPp, strcat(bdir, "/Pp.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Pp.nrw.tmp "), strcat(bdir, "/Pp.nrw"))))
    save(bWq_1, strcat(bdir, "/Wq_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wq_1.nrw.tmp "), strcat(bdir, "/Wq_1.nrw"))))
    save(bWq_2, strcat(bdir, "/Wq_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wq_2.nrw.tmp "), strcat(bdir, "/Wq_2.nrw"))))
    save(bWq_3, strcat(bdir, "/Wq_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wq_3.nrw.tmp "), strcat(bdir, "/Wq_3.nrw"))))
    save(bWq_4, strcat(bdir, "/Wq_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wq_4.nrw.tmp "), strcat(bdir, "/Wq_4.nrw"))))
    save(bWk_1, strcat(bdir, "/Wk_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wk_1.nrw.tmp "), strcat(bdir, "/Wk_1.nrw"))))
    save(bWk_2, strcat(bdir, "/Wk_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wk_2.nrw.tmp "), strcat(bdir, "/Wk_2.nrw"))))
    save(bWk_3, strcat(bdir, "/Wk_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wk_3.nrw.tmp "), strcat(bdir, "/Wk_3.nrw"))))
    save(bWk_4, strcat(bdir, "/Wk_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wk_4.nrw.tmp "), strcat(bdir, "/Wk_4.nrw"))))
    save(bWv_1, strcat(bdir, "/Wv_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wv_1.nrw.tmp "), strcat(bdir, "/Wv_1.nrw"))))
    save(bWv_2, strcat(bdir, "/Wv_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wv_2.nrw.tmp "), strcat(bdir, "/Wv_2.nrw"))))
    save(bWv_3, strcat(bdir, "/Wv_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wv_3.nrw.tmp "), strcat(bdir, "/Wv_3.nrw"))))
    save(bWv_4, strcat(bdir, "/Wv_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wv_4.nrw.tmp "), strcat(bdir, "/Wv_4.nrw"))))
    save(bWo_1, strcat(bdir, "/Wo_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wo_1.nrw.tmp "), strcat(bdir, "/Wo_1.nrw"))))
    save(bWo_2, strcat(bdir, "/Wo_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wo_2.nrw.tmp "), strcat(bdir, "/Wo_2.nrw"))))
    save(bWo_3, strcat(bdir, "/Wo_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wo_3.nrw.tmp "), strcat(bdir, "/Wo_3.nrw"))))
    save(bWo_4, strcat(bdir, "/Wo_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wo_4.nrw.tmp "), strcat(bdir, "/Wo_4.nrw"))))
    save(bWf1a, strcat(bdir, "/Wf1a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf1a.nrw.tmp "), strcat(bdir, "/Wf1a.nrw"))))
    save(bWf2a, strcat(bdir, "/Wf2a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf2a.nrw.tmp "), strcat(bdir, "/Wf2a.nrw"))))
    save(bWf3a, strcat(bdir, "/Wf3a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf3a.nrw.tmp "), strcat(bdir, "/Wf3a.nrw"))))
    save(bWf4a, strcat(bdir, "/Wf4a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf4a.nrw.tmp "), strcat(bdir, "/Wf4a.nrw"))))
    save(bWf1b, strcat(bdir, "/Wf1b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf1b.nrw.tmp "), strcat(bdir, "/Wf1b.nrw"))))
    save(bWf2b, strcat(bdir, "/Wf2b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf2b.nrw.tmp "), strcat(bdir, "/Wf2b.nrw"))))
    save(bWf3b, strcat(bdir, "/Wf3b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf3b.nrw.tmp "), strcat(bdir, "/Wf3b.nrw"))))
    save(bWf4b, strcat(bdir, "/Wf4b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wf4b.nrw.tmp "), strcat(bdir, "/Wf4b.nrw"))))
    save(bWh, strcat(bdir, "/Wh.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/Wh.nrw.tmp "), strcat(bdir, "/Wh.nrw"))))
    save(VWe, strcat(bdir, "/VWe.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWe.nrw.tmp "), strcat(bdir, "/VWe.nrw"))))
    save(SWe, strcat(bdir, "/SWe.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWe.nrw.tmp "), strcat(bdir, "/SWe.nrw"))))
    save(VPp, strcat(bdir, "/VPp.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VPp.nrw.tmp "), strcat(bdir, "/VPp.nrw"))))
    save(SPp, strcat(bdir, "/SPp.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SPp.nrw.tmp "), strcat(bdir, "/SPp.nrw"))))
    save(VWq_1, strcat(bdir, "/VWq_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWq_1.nrw.tmp "), strcat(bdir, "/VWq_1.nrw"))))
    save(SWq_1, strcat(bdir, "/SWq_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWq_1.nrw.tmp "), strcat(bdir, "/SWq_1.nrw"))))
    save(VWq_2, strcat(bdir, "/VWq_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWq_2.nrw.tmp "), strcat(bdir, "/VWq_2.nrw"))))
    save(SWq_2, strcat(bdir, "/SWq_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWq_2.nrw.tmp "), strcat(bdir, "/SWq_2.nrw"))))
    save(VWq_3, strcat(bdir, "/VWq_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWq_3.nrw.tmp "), strcat(bdir, "/VWq_3.nrw"))))
    save(SWq_3, strcat(bdir, "/SWq_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWq_3.nrw.tmp "), strcat(bdir, "/SWq_3.nrw"))))
    save(VWq_4, strcat(bdir, "/VWq_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWq_4.nrw.tmp "), strcat(bdir, "/VWq_4.nrw"))))
    save(SWq_4, strcat(bdir, "/SWq_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWq_4.nrw.tmp "), strcat(bdir, "/SWq_4.nrw"))))
    save(VWk_1, strcat(bdir, "/VWk_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWk_1.nrw.tmp "), strcat(bdir, "/VWk_1.nrw"))))
    save(SWk_1, strcat(bdir, "/SWk_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWk_1.nrw.tmp "), strcat(bdir, "/SWk_1.nrw"))))
    save(VWk_2, strcat(bdir, "/VWk_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWk_2.nrw.tmp "), strcat(bdir, "/VWk_2.nrw"))))
    save(SWk_2, strcat(bdir, "/SWk_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWk_2.nrw.tmp "), strcat(bdir, "/SWk_2.nrw"))))
    save(VWk_3, strcat(bdir, "/VWk_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWk_3.nrw.tmp "), strcat(bdir, "/VWk_3.nrw"))))
    save(SWk_3, strcat(bdir, "/SWk_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWk_3.nrw.tmp "), strcat(bdir, "/SWk_3.nrw"))))
    save(VWk_4, strcat(bdir, "/VWk_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWk_4.nrw.tmp "), strcat(bdir, "/VWk_4.nrw"))))
    save(SWk_4, strcat(bdir, "/SWk_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWk_4.nrw.tmp "), strcat(bdir, "/SWk_4.nrw"))))
    save(VWv_1, strcat(bdir, "/VWv_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWv_1.nrw.tmp "), strcat(bdir, "/VWv_1.nrw"))))
    save(SWv_1, strcat(bdir, "/SWv_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWv_1.nrw.tmp "), strcat(bdir, "/SWv_1.nrw"))))
    save(VWv_2, strcat(bdir, "/VWv_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWv_2.nrw.tmp "), strcat(bdir, "/VWv_2.nrw"))))
    save(SWv_2, strcat(bdir, "/SWv_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWv_2.nrw.tmp "), strcat(bdir, "/SWv_2.nrw"))))
    save(VWv_3, strcat(bdir, "/VWv_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWv_3.nrw.tmp "), strcat(bdir, "/VWv_3.nrw"))))
    save(SWv_3, strcat(bdir, "/SWv_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWv_3.nrw.tmp "), strcat(bdir, "/SWv_3.nrw"))))
    save(VWv_4, strcat(bdir, "/VWv_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWv_4.nrw.tmp "), strcat(bdir, "/VWv_4.nrw"))))
    save(SWv_4, strcat(bdir, "/SWv_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWv_4.nrw.tmp "), strcat(bdir, "/SWv_4.nrw"))))
    save(VWo_1, strcat(bdir, "/VWo_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWo_1.nrw.tmp "), strcat(bdir, "/VWo_1.nrw"))))
    save(SWo_1, strcat(bdir, "/SWo_1.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWo_1.nrw.tmp "), strcat(bdir, "/SWo_1.nrw"))))
    save(VWo_2, strcat(bdir, "/VWo_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWo_2.nrw.tmp "), strcat(bdir, "/VWo_2.nrw"))))
    save(SWo_2, strcat(bdir, "/SWo_2.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWo_2.nrw.tmp "), strcat(bdir, "/SWo_2.nrw"))))
    save(VWo_3, strcat(bdir, "/VWo_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWo_3.nrw.tmp "), strcat(bdir, "/VWo_3.nrw"))))
    save(SWo_3, strcat(bdir, "/SWo_3.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWo_3.nrw.tmp "), strcat(bdir, "/SWo_3.nrw"))))
    save(VWo_4, strcat(bdir, "/VWo_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWo_4.nrw.tmp "), strcat(bdir, "/VWo_4.nrw"))))
    save(SWo_4, strcat(bdir, "/SWo_4.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWo_4.nrw.tmp "), strcat(bdir, "/SWo_4.nrw"))))
    save(VWf1a, strcat(bdir, "/VWf1a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf1a.nrw.tmp "), strcat(bdir, "/VWf1a.nrw"))))
    save(SWf1a, strcat(bdir, "/SWf1a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf1a.nrw.tmp "), strcat(bdir, "/SWf1a.nrw"))))
    save(VWf2a, strcat(bdir, "/VWf2a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf2a.nrw.tmp "), strcat(bdir, "/VWf2a.nrw"))))
    save(SWf2a, strcat(bdir, "/SWf2a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf2a.nrw.tmp "), strcat(bdir, "/SWf2a.nrw"))))
    save(VWf3a, strcat(bdir, "/VWf3a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf3a.nrw.tmp "), strcat(bdir, "/VWf3a.nrw"))))
    save(SWf3a, strcat(bdir, "/SWf3a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf3a.nrw.tmp "), strcat(bdir, "/SWf3a.nrw"))))
    save(VWf4a, strcat(bdir, "/VWf4a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf4a.nrw.tmp "), strcat(bdir, "/VWf4a.nrw"))))
    save(SWf4a, strcat(bdir, "/SWf4a.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf4a.nrw.tmp "), strcat(bdir, "/SWf4a.nrw"))))
    save(VWf1b, strcat(bdir, "/VWf1b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf1b.nrw.tmp "), strcat(bdir, "/VWf1b.nrw"))))
    save(SWf1b, strcat(bdir, "/SWf1b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf1b.nrw.tmp "), strcat(bdir, "/SWf1b.nrw"))))
    save(VWf2b, strcat(bdir, "/VWf2b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf2b.nrw.tmp "), strcat(bdir, "/VWf2b.nrw"))))
    save(SWf2b, strcat(bdir, "/SWf2b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf2b.nrw.tmp "), strcat(bdir, "/SWf2b.nrw"))))
    save(VWf3b, strcat(bdir, "/VWf3b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf3b.nrw.tmp "), strcat(bdir, "/VWf3b.nrw"))))
    save(SWf3b, strcat(bdir, "/SWf3b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf3b.nrw.tmp "), strcat(bdir, "/SWf3b.nrw"))))
    save(VWf4b, strcat(bdir, "/VWf4b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWf4b.nrw.tmp "), strcat(bdir, "/VWf4b.nrw"))))
    save(SWf4b, strcat(bdir, "/SWf4b.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWf4b.nrw.tmp "), strcat(bdir, "/SWf4b.nrw"))))
    save(VWh, strcat(bdir, "/VWh.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/VWh.nrw.tmp "), strcat(bdir, "/VWh.nrw"))))
    save(SWh, strcat(bdir, "/SWh.nrw.tmp"))
    exec(strcat("mv ", strcat(strcat(bdir, "/SWh.nrw.tmp "), strcat(bdir, "/SWh.nrw"))))
    let meta = "name=neiromantik-v0.2-ru\narch=4block-ffn-chunked\ntok=bpe-ids\n"
    let meta = strcat(meta, "T=")
    let meta = strcat(meta, itos(T))
    let meta = strcat(meta, "\nW=")
    let meta = strcat(meta, itos(W))
    let meta = strcat(meta, "\nnchunks=")
    let meta = strcat(meta, itos(nchunks))
    let meta = strcat(meta, "\nreceptive_field=")
    let meta = strcat(meta, itos(W))
    let meta = strcat(meta, "\naccum_chunks=")
    let meta = strcat(meta, itos(accum))
    let meta = strcat(meta, "\nD=")
    let meta = strcat(meta, itos(D))
    let meta = strcat(meta, "\nDff=")
    let meta = strcat(meta, itos(Dff))
    let meta = strcat(meta, "\nV=")
    let meta = strcat(meta, itos(V))
    let meta = strcat(meta, "\nlayers=4")
    let meta = strcat(meta, "\nepoch_run=")
    let meta = strcat(meta, itos(epoch))
    let meta = strcat(meta, "\nbest_epoch=")
    let meta = strcat(meta, itos(best_epoch))
    let meta = strcat(meta, "\nval_loss=")
    let meta = strcat(meta, tostr(best_seen))
    let meta = strcat(meta, "\nacc=")
    let meta = strcat(meta, tostr(best_acc))
    let meta = strcat(meta, "\nval_acc=")
    let meta = strcat(meta, tostr(best_val_acc))
    let meta = strcat(meta, "\nppl=")
    let meta = strcat(meta, tostr(ppl_best))
    let meta = strcat(meta, "\nloss=")
    let meta = strcat(meta, tostr(best_loss_v))
    let meta = strcat(meta, "\neta0=")
    let meta = strcat(meta, tostr(eta0))
    let meta = strcat(meta, "\nopt_step=")
    let meta = strcat(meta, itos(opt_step))
    let meta = strcat(meta, "\ntrain_windows=")
    let meta = strcat(meta, itos(train_wins))
    let meta = strcat(meta, "\nval_windows=")
    let meta = strcat(meta, itos(val_wins))
    let meta = strcat(meta, "\nids=")
    let meta = strcat(meta, ids_path)
    let meta = strcat(meta, "\nseed=")
    let meta = strcat(meta, itos(lab_seed))
    let meta = strcat(meta, "\nadamw=")
    let meta = strcat(meta, itos(lab_adamw))
    let meta = strcat(meta, "\ncosine=")
    let meta = strcat(meta, itos(lab_cos))
    let meta = strcat(meta, "\n")
    write_text(strcat(bdir, "/vocab.txt.tmp"), vocab)
    exec(strcat("mv ", strcat(strcat(bdir, "/vocab.txt.tmp "), strcat(bdir, "/vocab.txt"))))
    write_text(strcat(bdir, "/meta.txt.tmp"), meta)
    exec(strcat("mv ", strcat(strcat(bdir, "/meta.txt.tmp "), strcat(bdir, "/meta.txt"))))
    write_text(strcat(bdir, "/metric.txt.tmp"), tostr(best_seen))
    exec(strcat("mv ", strcat(strcat(bdir, "/metric.txt.tmp "), strcat(bdir, "/metric.txt"))))
    exec(strcat("cp -a ", strcat(strcat(bdir, "/* "), out_dir)))
    print "V3 saved -> ", bdir
else
    print "V3: not improved, keeping previous best"
end
