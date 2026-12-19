# rope_prep.nr — подготовка RoPE-матриц (Фаза 0 Babata, 17.12, B12).
#
# Языковая политика: на .nr. В языке НЕТ sin/cos builtin'ов — считаем через
# ряд Тейлора с редукцией аргумента в [-pi, pi] (сходимость до ~1e-16 при
# 15 членах). Расчёт ОДНОРАЗОВЫЙ: результаты кешируются в .nrw, трейнер
# (train_babata_rope.nr) грузит их как константы.
#
# Математика (D=256, 128 пар, base=10000):
#   theta(t,i) = t * base^(-2i/D),  t — позиция строки, i — номер пары
#   Q_rot[t,2i]   = Q[t,2i]*cos(theta)   - Q[t,2i+1]*sin(theta)
#   Q_rot[t,2i+1] = Q[t,2i]*sin(theta)   + Q[t,2i+1]*cos(theta)
# Матричная форма (все op'ы дифференцируемы через tape):
#   Q_rot = mulm(Q, CosM) + mulm(matmul(Q, Perm), SinM)
# где Perm — знаковая перестановка пар: Perm[2i+1,2i]=-1, Perm[2i,2i+1]=+1
#   => (Q@Perm)[t,2i]=-Q[t,2i+1], (Q@Perm)[t,2i+1]=+Q[t,2i].
#
# Выход (в out_dir):
#   rope_cos.nrw  W×D  (f64)
#   rope_sin.nrw  W×D  (f64)
#   rope_perm.nrw D×D  (f64)
#
# Usage: ./ni tools/rope_prep.nr <out_dir> <W> [D] [base]
#   пример: ./ni tools/rope_prep.nr kokan/runs/babata_w32768_v1/phase0 32768 256 10000

let out_dir = arg(0)
let W = tonum(arg(1))
let D = 256
if argc() > 2
    let D = tonum(arg(2))
end
let base = 10000.0
if argc() > 3
    let base = tonum(arg(3))
end

if W != floor(W)
    print "ROPE_PREP FATAL: W должно быть целым"
    exit(1)
end
if D != floor(D)
    print "ROPE_PREP FATAL: D должно быть целым"
    exit(1)
end
if D < 2
    print "ROPE_PREP FATAL: D должно быть >= 2"
    exit(1)
end

let PI = 3.141592653589793
let TWO_PI = 6.283185307179586

# --- Taylor cos/sin с редукцией в [-pi, pi] ---
# возвращаем через глобальные переменные (язык без return-значений у block'ов:
# используем ostack-приём — проще: считаем-inplace в цикле ниже)

# --- Perm (D×D) ---
let Perm = zeros(D, D)
let i = 0
while i < D / 2
    let Perm = setat(Perm, 2 * i + 1, 2 * i, -1.0)
    let Perm = setat(Perm, 2 * i, 2 * i + 1, 1.0)
    let i = i + 1
end
print "ROPE_PREP: Perm готов (", D, "x", D, ")"

# --- CosM / SinM (W×D) ---
# память: W×D×8 байт ×2; при W=32768 D=256 => 2×67 МБ — ок.
let CosM = zeros(W, D)
let SinM = zeros(W, D)

let log_base = log(base)
let t = 0
let t0 = time()
while t < W
    # редукция: угол для пары i grows с t; редукция ПОСЛЕ умножения
    let j = 0
    while j < D / 2
        let x = t * exp(-log_base * (2.0 * j) / D)
        # редукция в [-pi, pi]
        let x = x - TWO_PI * floor(x / TWO_PI + 0.5)
        # cos Тейлор: c = sum (-1)^k x^2k/(2k)!
        let c = 1.0
        let term = 1.0
        let k = 1
        let x2 = x * x
        while k <= 15
            let term = term * (-x2) / ((2 * k) * (2 * k - 1))
            let c = c + term
            let k = k + 1
        end
        # sin Тейлор: s = sum (-1)^k x^(2k+1)/(2k+1)!
        let s = x
        let term2 = x
        let k2 = 1
        while k2 <= 15
            let term2 = term2 * (-x2) / ((2 * k2 + 1) * (2 * k2))
            let s = s + term2
            let k2 = k2 + 1
        end
        let CosM = setat(CosM, t, 2 * j, c)
        let CosM = setat(CosM, t, 2 * j + 1, c)
        let SinM = setat(SinM, t, 2 * j, s)
        let SinM = setat(SinM, t, 2 * j + 1, s)
        let j = j + 1
    end
    if t % 4096 == 0
        print "ROPE_PREP: t=", t, "/", W, " elapsed=", round(time() - t0), "s"
    end
    let t = t + 1
end

# --- save atomic ---
let c_tmp = strcat(out_dir, "/rope_cos.nrw.tmp")
let s_tmp = strcat(out_dir, "/rope_sin.nrw.tmp")
let p_tmp = strcat(out_dir, "/rope_perm.nrw.tmp")
save(CosM, c_tmp)
save(SinM, s_tmp)
save(Perm, p_tmp)
exec(strcat("mv ", strcat(strcat(c_tmp, " "), strcat(out_dir, "/rope_cos.nrw"))))
exec(strcat("mv ", strcat(strcat(s_tmp, " "), strcat(out_dir, "/rope_sin.nrw"))))
exec(strcat("mv ", strcat(strcat(p_tmp, " "), strcat(out_dir, "/rope_perm.nrw"))))

print "ROPE_PREP OK: ", out_dir, "/rope_{cos,sin,perm}.nrw  W=", W, " D=", D, " base=", base
print "ROPE_PREP: elapsed=", round(time() - t0), "s"
