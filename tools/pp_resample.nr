# pp_resample.nr — PI-ресемплинг позиционных эмбеддингов Pp (этап 02 §2.3).
#
# Линейная position interpolation (arXiv:2306.15595) строк learned-таблицы Pp:
#   s_j = j·old/new (равномерное PI-сжатие), k = floor(s_j),
#   frac = s_j - k, k1 = min(k+1, old-1),
#   Pp_new[j] = (1-frac)·Pp[k] + frac·Pp[k1].
# Для ×8 (4096→32768, степень двойки) каждая 8-я строкаnew попадает точно
# в старую строку (frac=0); хвост (k1 клип) — Acceptable.
# опыт J2 (×2.1) — cubic spline; plan/01 для Babata ×8 фиксирует linear PI,
# достаточность проверяет PI-зонд (§2.3), провал → fallback YaRN/NTK.
#
# Usage: ./ni tools/pp_resample.nr <src.nrw> <dst.nrw> <new_rows>
# Babata: src=kokan/runs/unified_j1e_v1/best/Pp.nrw (4096×256),
#         dst=kokan/runs/babata_w32768_v1/Pp.nrw, new_rows=32768.
# Верификация: readback (форма) + spot-check (j=0 точно, j=8 точно при ×8,
# середина = среднее, хвост конечен, все значения конечны).

let src_path = arg(0)
let dst_path = arg(1)
let new_rows = tonum(arg(2))

let Pp = load(src_path)
let old_rows = rows(Pp)
let D = cols(Pp)

print "PP_RESAMPLE:", old_rows, "x", D, "->", new_rows, "x", D

let Ppn = zeros(new_rows, D)
let j = 0
while j < new_rows
    let s = j * old_rows / new_rows
    let k = floor(s)
    let frac = s - k
    let k1 = k + 1
    if k1 > old_rows - 1
        let k1 = old_rows - 1
    end
    let d = 0
    while d < D
        let a = at(Pp, k, d)
        let b = at(Pp, k1, d)
        let Ppn = setat(Ppn, j, d, a + (b - a) * frac)
        let d = d + 1
    end
    let j = j + 1
end

save(Ppn, dst_path)

# --- верификация readback ---
let Chk = load(dst_path)
if rows(Chk) != new_rows
    print "PP_RESAMPLE FAIL: rows", rows(Chk), "!=", new_rows
    exit(1)
end
if cols(Chk) != D
    print "PP_RESAMPLE FAIL: cols", cols(Chk), "!=", D
    exit(1)
end

# spot-check 1: j=0 -> Pp[0] точно (s=0, frac=0)
let d = 0
while d < D
    let dv = abs(at(Chk, 0, d) - at(Pp, 0, d))
    if dv > 1e-12
        print "PP_RESAMPLE FAIL: j=0 col", d, "diff", dv
        exit(1)
    end
    let d = d + 1
end

# spot-check 2: j = new/old (s=1) -> Pp[1] точно (если new кратно old)
if new_rows % old_rows == 0
    let j1 = new_rows / old_rows
    let d = 0
    while d < D
        let dv = abs(at(Chk, j1, d) - at(Pp, 1, d))
        if dv > 1e-12
            print "PP_RESAMPLE FAIL: j=", j1, "col", d, "diff", dv
            exit(1)
        end
        let d = d + 1
    end
end

# spot-check 3: середина первого интервала (s=0.5) -> (Pp[0]+Pp[1])/2
let jm = new_rows / old_rows / 2
if jm * 2 == new_rows / old_rows
    let d = 0
    while d < D
        let expect = (at(Pp, 0, d) + at(Pp, 1, d)) / 2
        let dv = abs(at(Chk, jm, d) - expect)
        if dv > 1e-12
            print "PP_RESAMPLE FAIL: midpoint col", d, "diff", dv
            exit(1)
        end
        let d = d + 1
    end
end

# spot-check 4: хвост конечен и != NaN (x-x == 0 для конечных)
let d = 0
while d < D
    let hv = at(Chk, new_rows - 1, d)
    if hv - hv != 0
        print "PP_RESAMPLE FAIL: tail col", d, "not finite"
        exit(1)
    end
    let d = d + 1
end

# полная проверка конечности (выборка строк: ~100 строк через шаг)
let step = new_rows / 100
if step < 1
    let step = 1
end
let j = 0
while j < new_rows
    let d = 0
    let bad = 0
    while d < D
        let v = at(Chk, j, d)
        if v - v != 0
            let bad = 1
        end
        let d = d + 1
    end
    if bad != 0
        print "PP_RESAMPLE FAIL: row", j, "has NaN/inf"
        exit(1)
    end
    let j = j + step
end

print "PP_RESAMPLE OK:", old_rows, "->", new_rows, "x", D, "->", dst_path