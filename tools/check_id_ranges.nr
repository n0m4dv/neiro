# tools/check_id_ranges.nr — E-core: min/max id в ids.nrw vs ids_val.nrw.
# Гипотеза: если id-пространство ids_val != ids.nrw -> val-пайплайн (cmap)
# даёт garbage targets -> «катастрофы» book-val = артефакт, не модель.
let f1 = load("kokan/ru_v02/unified_j1c_v1/ids.nrw")
let f2 = load("kokan/ru_v02/unified_j1c_v1/ids_val.nrw")
let i = 0
let max1 = 0
let min1 = 999999999
while i < rows(f1)
    let v = at(f1, i, 0)
    if v > max1
        let max1 = v
    end
    if v < min1
        let min1 = v
    end
    let i = i + 1
end
let i = 0
let max2 = 0
let min2 = 999999999
while i < rows(f2)
    let v = at(f2, i, 0)
    if v > max2
        let max2 = v
    end
    if v < min2
        let min2 = v
    end
    let i = i + 1
end
print "ids.nrw:   n=", rows(f1), " min=", min1, " max=", max1
print "ids_val.nrw: n=", rows(f2), " min=", min2, " max=", max2
if max2 > max1
    print "VERDICT: MISMATCH — ids_val содержит id вне диапазона ids.nrw"
end
if max2 <= max1
    print "VERDICT: id-пространства совместимы (max_val <= max_train)"
end