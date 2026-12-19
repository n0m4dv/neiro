# neiro v0.4 G2: reverse-mode autograd
# Каждое правило ленты сверяется с численным градиентом gradm (1e-6).

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func assert_near(a, b, eps, name)
    let d = a - b
    if d < 0
        let d = -d
    end
    assert(d <= eps, name)
end

func assert_mat_near(a, b, eps, name)
    let r = rows(a)
    let c = cols(a)
    let i = 0
    while i < r
        let j = 0
        while j < c
            assert_near(at(a, i, j), at(b, i, j), eps, name)
            let j = j + 1
        end
        let i = i + 1
    end
end

# --- прямые проходы: матрица результата ---
func f_mm(m)
    let k = mat(3, 2, 0.5, -1.0, 2.0, 0.25, -0.75, 1.5)
    return matmul(m, k)
end

func f_add(m)
    let k = mat(2, 3, 1.0, -2.0, 3.0, 0.5, -1.5, 2.5)
    return addm(m, k)
end

func f_sub(m)
    let k = mat(2, 3, 1.0, -2.0, 3.0, 0.5, -1.5, 2.5)
    return subm(m, k)
end

func f_mul(m)
    let k = mat(2, 3, 1.0, -2.0, 3.0, 0.5, -1.5, 2.5)
    return mulm(m, k)
end

func f_scale(m)
    return scalem(m, -1.7)
end

func f_tanh(m)
    return tanhm(m)
end

func f_trans(m)
    return transpose(m)
end

func f_colsum(m)
    return colsum(m)
end

func f_rowsum(m)
    return rowsum(m)
end

func f_sum0(m)
    return sum(m, 0)
end

func f_sum1(m)
    return sum(m, 1)
end

func f_soft(m)
    return softmax(m)
end

func f_addrow(m)
    return addm(m, mat(1, 3, 1.0, -2.0, 3.0))
end

func f_subrow(m)
    return subm(m, mat(1, 3, 1.0, -2.0, 3.0))
end

func f_mulrow(m)
    return mulm(m, mat(1, 3, 1.0, -2.0, 3.0))
end

func f_addcol(m)
    return addm(mat(2, 1, 1.5, -2.5), m)
end

func f_mulcol(m)
    return mulm(mat(2, 1, 1.5, -2.5), m)
end

func f_ce(m)
    let yy = mat(2, 3, 1, 0, 0, 0, 1, 0)
    return crossentropy(softmax(m), yy)
end

func f_rs(m)
    return rowslice(m, 1, 2)
end

# --- скалярные версии для gradm ---
func s_mm(m)
    return mean(f_mm(m))
end
func s_mm4(m)
    return mean(matmul(matmul(m, m), matmul(m, m)))
end
func s_add(m)
    return mean(f_add(m))
end
func s_sub(m)
    return mean(f_sub(m))
end
func s_mul(m)
    return mean(f_mul(m))
end
func s_scale(m)
    return mean(f_scale(m))
end
func s_tanh(m)
    return mean(f_tanh(m))
end
func s_trans(m)
    return mean(f_trans(m))
end
func s_colsum(m)
    return mean(f_colsum(m))
end
func s_rowsum(m)
    return mean(f_rowsum(m))
end
func s_sum0(m)
    return mean(f_sum0(m))
end
func s_sum1(m)
    return mean(f_sum1(m))
end
func s_soft(m)
    return mean(f_soft(m))
end
func s_addrow(m)
    return mean(f_addrow(m))
end
func s_subrow(m)
    return mean(f_subrow(m))
end
func s_mulrow(m)
    return mean(f_mulrow(m))
end
func s_addcol(m)
    return mean(f_addcol(m))
end
func s_mulcol(m)
    return mean(f_mulcol(m))
end
func s_ce(m)
    return at(f_ce(m), 0, 0)
end
func s_rs(m)
    return mean(f_rs(m))
end
func s_rs_full(m)
    return mean(rowslice(m, 0, 2))
end

# loss = mean(out): обратный проход от out/n, сверка grad_of и gradm
func check(out, m, fname, name)
    let n = rows(out) * cols(out)
    let loss = scalem(out, 1 / n)
    backward(loss, ones(rows(loss), cols(loss)))
    let ga = grad_of(m)
    let gn = gradm(fname, m)
    assert_mat_near(ga, gn, 1e-6, name)
end

let m = mat(2, 3, 0.5, -1.0, 2.0, 0.25, -0.75, 1.5)

tape_start()
let o1 = f_mm(m)
check(o1, m, "s_mm", "autograd: matmul")

tape_start()
let o2 = f_add(m)
check(o2, m, "s_add", "autograd: addm")

tape_start()
let o3 = f_sub(m)
check(o3, m, "s_sub", "autograd: subm")

tape_start()
let o4 = f_mul(m)
check(o4, m, "s_mul", "autograd: mulm")

tape_start()
let o5 = f_scale(m)
check(o5, m, "s_scale", "autograd: scalem")

tape_start()
let o6 = f_tanh(m)
check(o6, m, "s_tanh", "autograd: tanhm")

tape_start()
let o7 = f_trans(m)
check(o7, m, "s_trans", "autograd: transpose")

tape_start()
let o8 = f_colsum(m)
check(o8, m, "s_colsum", "autograd: colsum")

tape_start()
let o9 = f_rowsum(m)
check(o9, m, "s_rowsum", "autograd: rowsum")

tape_start()
let o10 = f_sum0(m)
check(o10, m, "s_sum0", "autograd: sum axis 0")

tape_start()
let o11 = f_sum1(m)
check(o11, m, "s_sum1", "autograd: sum axis 1")

tape_start()
let o12 = f_soft(m)
check(o12, m, "s_soft", "autograd: softmax")

tape_start()
let o13 = f_addrow(m)
check(o13, m, "s_addrow", "autograd: broadcast add row")

tape_start()
let o14 = f_subrow(m)
check(o14, m, "s_subrow", "autograd: broadcast sub row")

tape_start()
let o15 = f_mulrow(m)
check(o15, m, "s_mulrow", "autograd: broadcast mul row")

tape_start()
let o16 = f_addcol(m)
check(o16, m, "s_addcol", "autograd: broadcast add col")

tape_start()
let o17 = f_mulcol(m)
check(o17, m, "s_mulcol", "autograd: broadcast mul col")

# softmax + crossentropy: loss 1x1, сверка с численным градиентом
tape_start()
let o18 = f_ce(m)
backward(o18, ones(1, 1))
assert_mat_near(grad_of(m), gradm("s_ce", m), 1e-6, "autograd: softmax+crossentropy")

# rowslice (0.7.0.6): срез строк — градиент только в срезанные строки
let m_rs = mat(4, 3, 0.5, -1.0, 2.0, 0.25, -0.75, 1.5, 1.0, -2.0, 3.0, 0.5)
tape_start()
let o19 = f_rs(m_rs)
check(o19, m_rs, "s_rs", "autograd: rowslice")
assert(rows(o19) == 2, "autograd: rowslice rows")
assert(cols(o19) == 3, "autograd: rowslice cols")

tape_start()
let o20 = rowslice(m, 0, 2)
check(o20, m, "s_rs_full", "autograd: rowslice full")

# forward-значения среза == значения исходных строк
let A_rs = mat(3, 2, 1, 2, 3, 4, 5, 6)
let S_rs = rowslice(A_rs, 1, 2)
assert(rows(S_rs) == 2, "autograd: rowslice fwd rows")
assert(at(S_rs, 0, 0) == 3, "autograd: rowslice fwd v00")
assert(at(S_rs, 0, 1) == 4, "autograd: rowslice fwd v01")
assert(at(S_rs, 1, 0) == 5, "autograd: rowslice fwd v10")
assert(at(S_rs, 1, 1) == 6, "autograd: rowslice fwd v11")
let E_rs = rowslice(A_rs, 3, 0)
assert(rows(E_rs) == 0, "autograd: rowslice n=0")

# gc не должен освобождать живые матрицы ленты и градиентов:
# промежуточная c_gc перезаписана и остаётся только в узлах ленты.
let a_gc = random(4, 4, 0.5)
tape_start()
let c_gc = matmul(a_gc, a_gc)
let b_gc = matmul(c_gc, c_gc)
let c_gc = zeros(4, 4)
gc()
let n_gc = rows(b_gc) * cols(b_gc)
let loss_gc = scalem(b_gc, 1 / n_gc)
backward(loss_gc, ones(rows(loss_gc), cols(loss_gc)))
gc()
assert_mat_near(grad_of(a_gc), gradm("s_mm4", a_gc), 1e-6, "autograd: gc tape roots")

# grad_of без записи — нули нужной формы
tape_start()
let z = grad_of(m)
assert(rows(z) == 2, "autograd: grad_of rows")
assert(cols(z) == 3, "autograd: grad_of cols")

# R3.2: backward не пишет в ленту и восстанавливает tape_on вокруг обратного хода.
let a_re = random(3, 3, 0.5)
tape_start()
let out_re = matmul(a_re, a_re)
let before_re = tape_len()
backward(out_re, ones(3, 3))
let after_re = tape_len()
assert(before_re == after_re, "autograd: backward не растит ленту")
let out2_re = matmul(out_re, out_re)
assert(tape_len() == after_re + 1, "autograd: запись ленты включена после backward")
backward(out2_re, ones(3, 3))
assert(rows(grad_of(a_re)) == 3, "autograd: второй backward после reentry")
tape_stop()

# R3.3: вложенные sum/colsum не портят argc внешнего builtin (cb_argc).
let A_sum = mat(2, 3, 1, 2, 3, 4, 5, 6)
let s_nest = addm(sum(colsum(A_sum), 0), ones(2, 3))
assert(rows(s_nest) == 2, "autograd: nested sum rows")
assert(cols(s_nest) == 3, "autograd: nested sum cols")
assert(at(s_nest, 0, 0) == 6, "autograd: nested sum v00")
assert(at(s_nest, 1, 2) == 10, "autograd: nested sum v12")
let s_tan = sum(tanhm(A_sum), 1)
assert(rows(s_tan) == 2, "autograd: sum(tanhm) rows")
assert(cols(s_tan) == 1, "autograd: sum(tanhm) cols")

print "autograd: ok"
