# reinit_wqwk.nr — реинициализация проекций Wq/Wk под RoPE-swap (B14, 19.12).
#
# Зачем: diag32k/diag4k (19.12) — ep87 warm-start + RoPE-swap ломает book-val
# ВЕЗДЕ (68.7 @32k / 62.3 @4k против ep87 ~6.5): additive Pp инертен, повёрнутые
# Wq/Wk уничтожают геометрию attention; тренинг не лечит (0.94 ната / 103 шага).
# Проба фикса: свежие Wq_1..4/Wk_1..4 (равномерные [-k,k], по-матрично
# k = RMS(ориг)·√3 → RMS uniform = k/√3, масштаб сигнала сохраняется), остальное
# (Pp/We/Wh/FFN/Wo/Wv) — копия из исходного блока БЕЗ изменений.
#
# Usage: ./ni tools/reinit_wqwk.nr <out_dir> <in_blk_dir>
# В out_dir: все *.nrw (РЕАЛЬНЫЕ файлы) + meta.txt. Детерминизм: seed(1337).
# v2 (19.12): неизменяемые файлы копируются cp -L, НЕ load/save — защита от
#   OOM-инцидента (ni total-vm 33GB, SIGKILL на Wf2a при load_blk-копировании);
#   Wq/Wk малы (256×256), их load/random/save безопасен.
# Заметки языка: strcat — ровно 2 арг (вложенно); save() не mkdir-ит; func/return есть.
# Языковая политика: .nr — канон init random(r,c,k) (spec.md, gradcheck.nr).
# Архитектурное допущение: 4block-ffn (Pp, We, Wh, Wf1a..Wf4b, W[kovq v]_1.._4).

func copyf(in_dir, out_dir, name)
    let sp = strcat(in_dir, "/")
    let src = strcat(sp, name)
    let dp = strcat(out_dir, "/")
    let dst = strcat(dp, name)
    let c1 = strcat("cp -L ", src)
    let c2 = strcat(c1, " ")
    let cmd = strcat(c2, dst)
    return exec(cmd)
end

let out_dir = arg(0)
let in_dir = arg(1)
if argc() < 2
    print "REINIT FATAL: need out_dir in_blk_dir"
    exit(1)
end
exec(strcat("mkdir -p ", out_dir))

# 1) Копия без изменений: Pp, We, Wh, FFN-блоки 1-4, Wo_1..4, Wv_1..4 (cp -L)
copyf(in_dir, out_dir, "Pp.nrw")
copyf(in_dir, out_dir, "We.nrw")
copyf(in_dir, out_dir, "Wh.nrw")
let b = 1
while b <= 4
    let fb = strcat("Wf", itos(b))
    copyf(in_dir, out_dir, strcat(fb, "a.nrw"))
    copyf(in_dir, out_dir, strcat(fb, "b.nrw"))
    let b = b + 1
end
let j = 1
while j <= 4
    let ob = strcat("Wo_", itos(j))
    copyf(in_dir, out_dir, strcat(ob, ".nrw"))
    let vb = strcat("Wv_", itos(j))
    copyf(in_dir, out_dir, strcat(vb, ".nrw"))
    let j = j + 1
end

# 2) Свежие Wq/Wk: k = RMS(ориг)·√3 (масштаб сигнала под trained-нормы)
let sqrt3 = 1.7320508075688772
let i = 1
while i <= 4
    let qf = strcat(strcat("Wq_", itos(i)), ".nrw")
    let moq = load(strcat(strcat(in_dir, "/"), qf))
    let rmsq = sqrt(mean(mulm(moq, moq)))
    let mnq = random(rows(moq), cols(moq), rmsq * sqrt3)
    save(mnq, strcat(strcat(out_dir, "/"), qf))
    print "REINIT Wq_", i, ": rms_orig=", rmsq, " k=", rmsq * sqrt3
    let i = i + 1
end
let i = 1
while i <= 4
    let kf = strcat(strcat("Wk_", itos(i)), ".nrw")
    let mok = load(strcat(strcat(in_dir, "/"), kf))
    let rmsk = sqrt(mean(mulm(mok, mok)))
    let mnk = random(rows(mok), cols(mok), rmsk * sqrt3)
    save(mnk, strcat(strcat(out_dir, "/"), kf))
    print "REINIT Wk_", i, ": rms_orig=", rmsk, " k=", rmsk * sqrt3
    let i = i + 1
end

# 3) meta.txt (информационный; трейнер читает его только при RESUME=1)
let m1 = "reinit=1\nbased_on="
let m2 = strcat(m1, in_dir)
let m3 = strcat(m2, "\nreinit_files=Wq_1..4,Wk_1..4\ninit=uniform,k=rms_orig*sqrt3,seed=1337\nunchanged=cp_L\ndate=2026-12-19\n")
write_text(strcat(strcat(out_dir, "/"), "meta.txt"), m3)
print "REINIT OK: ", out_dir, " — свежие Wq_1..4/Wk_1..4, остальное скопировано (cp -L)"