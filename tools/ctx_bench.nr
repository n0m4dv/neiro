# v0.7 long-context: staging-бенчмарк attn(q,k,v) на T до 20480.
# С 0.7.0.7 — также attn_tiled(q,k,v,mask,sc) (tape op=16, обучаемая):
# 4-й аргумент R (kv_stride) включает mode-B конфиг одного чанка:
# W = T/(R+1) запросов, кольцо B = (R+1)·W ключей, маска W×B (для чистого
# замера compute — все нули; Semantika маски не влияет на время).
# Usage: ni tools/ctx_bench.nr T [D] [Dv] [R]
# По умолчанию D=Dv=4: этом масштабе проверяется o(T^2) время и o(T) память
# тайла; реальная модель D=128 требует GPU и будет измеряться отдельно.
# Прод-конфиг Babata: T=32768, R=7 => W=4096, B=32768, маска ~1.07 ГБ f64.

let t = 512
if argc() >= 1
    let t = tonum(arg(0))
end
let d = 4
if argc() >= 2
    let d = tonum(arg(1))
end
let dv = 4
if argc() >= 3
    let dv = tonum(arg(2))
end
let r = -1
if argc() >= 4
    let r = tonum(arg(3))
end

let q = zeros(t, d)
let k = zeros(t, d)
let v = ones(t, dv)

let t0 = time()
let o = attn(q, k, v)
let t1 = time()

# RSS измеряется внешней обёрткой: resource.getrusage(RUSAGE_CHILDREN).
# /proc/self/status has st_size=0 and is not readable via read_text's mmap path.
print "CTX", t, d, dv, "sec", t1-t0, "cap", matcap()

# mode B (0.7.0.7): один чанк attn_tiled — W запросов, кольцо B=(R+1)·W.
if r >= 0
    let w = floor(t / (r + 1))
    let b = (r + 1) * w
    let qc = zeros(w, d)
    let mask = zeros(w, b)
    let sc = 1 / sqrt(d)
    let t2 = time()
    let ot = attn_tiled(qc, k, v, mask, sc)
    let t3 = time()
    print "CTX_TILED", t, w, b, r, "sec", t3-t2
end
