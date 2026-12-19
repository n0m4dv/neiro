# v0.7 f32: проверка, что gpumatmul через f32-демон даёт корректный GEMM
# на небинарных числах (0.1/0.3), а не только на точных 0.5*0.25.
# Требует демон с режимом f32: ./tochka_sborki/gpu_matmul_daemon 19779 f32

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let m = zeros(1, 1)
        print at(m, 1, 1)
    end
end

let n = 48
let a = scalem(ones(n, n), 0.1)
let b = scalem(ones(n, n), 0.3)
let c = gpumatmul(a, b)
let ref = matmul(a, b)

assert(rows(c) == n, "rows")
assert(cols(c) == n, "cols")
let d = subm(c, ref)
let sse = at(sum(sum(mulm(d, d), 0), 1), 0, 0)
# f32-вход даёт ошибку порядка 1e-7 на элемент; 1e-8 по SSE с запасом.
assert(sse < 1e-8, "sse")
print "GPUMATMUL F32 OK", sse
