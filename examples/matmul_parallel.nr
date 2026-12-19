# neiro v0.5 R1: matmul на N эффективно доступных ядер (clone, общая память)

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func assert_mat_near(a, b, eps, name)
    assert(rows(a) == rows(b), name)
    assert(cols(a) == cols(b), name)
    let r = rows(a)
    let c = cols(a)
    let i = 0
    let mx = 0
    while i < r
        let j = 0
        while j < c
            let d = at(a, i, j) - at(b, i, j)
            if d < 0
                let d = -d
            end
            if d > mx
                let mx = d
            end
            let j = j + 1
        end
        let i = i + 1
    end
    assert(mx <= eps, name)
end

func ref_mm(a, b)
    let m = rows(a)
    let k = cols(a)
    let n = cols(b)
    let c = zeros(m, n)
    let i = 0
    while i < m
        let j = 0
        while j < n
            let acc = 0
            let q = 0
            while q < k
                let acc = acc + at(a, i, q) * at(b, q, j)
                let q = q + 1
            end
            setat(c, i, j, acc)
            let j = j + 1
        end
        let i = i + 1
    end
    return c
end

func check(m, prefix, name)
    let a = random(m, m, 0.5)
    let b = random(m, m, 0.5)
    let c = matmul(a, b)
    if m <= 128
        let ref = ref_mm(a, b)
        assert_mat_near(c, ref, 1e-9, strcat("parallel vs scalar: ", name))
    end
    let path = strcat(prefix, name)
    assert(save(c, path) == 1, strcat("save: ", name))
    print "M=", m, " ncpu=", ncpu()
end

#CANONICAL_LOCATION: матрицы этого примера хранятся в
#  examples/matmul_parallel_matrices/  (README там же: состав, sha256,
#  воспроизведение). Дефолтный префикс ниже ведёт именно туда; make test
#  переопределяет его временным mktemp-каталогом (изоляция побитового теста).
seed(42)
let prefix = arg(0)
if streq(prefix, "")
    # нет аргумента-префикса → канонические позиции матриц (детерминировано,
    # seed 42): ручной запуск обновляет официальные снапшоты на месте, не засоря
    # корень проекта и не уводя их в /tmp
    let prefix = "examples/matmul_parallel_matrices/"
end
check(97, prefix, "mp_97.nrw")
check(128, prefix, "mp_128.nrw")
check(255, prefix, "mp_255.nrw")
check(512, prefix, "mp_512.nrw")
check(1023, prefix, "mp_1023.nrw")
print "matmul_parallel: ok"
