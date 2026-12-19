# rope_identity.nr — identity-RoPE таблицы для separator-диагностики (19.12 B14).
#
# CosM = W×D все ЕДИНИЦЫ, SinM = W×D все НУЛИ, Perm = D×D (знаковая перестановка,
# зеркало rope_prep.nr). Q_rot = Q*CosM + (Q@Perm)*SinM = Q — поворот выключен,
# позиционный сигнал отсутствует (Pp трейнер пропускает в любом случае).
# Вопрос: что ломает book-val под RoPE-swap — сам поворот или пропуск Pp?
#   probe (load_blk + identity + 1win@4k): val≈6.5 -> виноват поворот;
#                                          val≈62  -> виноват Pp-skip/no-position.
# Usage: ./ni tools/rope_identity.nr <out_dir> <W> <D>
# Заметки: setat-заполнение W×D (~1M ячеек ≈ 15-25с @E-ядро); house-style let-реассиг;
# языковая политика — .nr.

let out_dir = arg(0)
let W = tonum(arg(1))
let D = tonum(arg(2))
if argc() < 3
    print "ROPE_ID FATAL: need out_dir W D"
    exit(1)
end
exec(strcat("mkdir -p ", out_dir))

# --- Perm (D×D) — зеркало rope_prep.nr ---
let Perm = zeros(D, D)
let i = 0
while i < D / 2
    let Perm = setat(Perm, 2 * i + 1, 2 * i, -1.0)
    let Perm = setat(Perm, 2 * i, 2 * i + 1, 1.0)
    let i = i + 1
end

# --- CosM = все единицы, SinM = нули ---
let CosM = zeros(W, D)
let t = 0
while t < W
    let j = 0
    while j < D
        let CosM = setat(CosM, t, j, 1.0)
        let j = j + 1
    end
    let t = t + 1
end
let SinM = zeros(W, D)

save(CosM, strcat(strcat(out_dir, "/"), "rope_cos.nrw"))
save(SinM, strcat(strcat(out_dir, "/"), "rope_sin.nrw"))
save(Perm, strcat(strcat(out_dir, "/"), "rope_perm.nrw"))
print "ROPE_ID OK: ", out_dir, " W=", W, " D=", D, " (cos=1, sin=0 — identity)"