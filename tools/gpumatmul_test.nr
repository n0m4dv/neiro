# v0.7 long-context: smoke-тест builtin'а gpumatmul(a,b) через CUDA-демон.
# Требует: make gpu-daemon gpu-client и запущенный gpu_matmul_daemon
# (порт по умолчанию 19777, переопределение — NEIRO_GPU_PORT).
# Вывод: "GPUMATMUL OK <sse>" при успехе.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let m = zeros(1, 1)
        print at(m, 1, 1)
    end
end

let a = scalem(ones(64, 64), 0.5)
let b = scalem(ones(64, 64), 0.25)
let c = gpumatmul(a, b)
let ref = matmul(a, b)

assert(rows(c) == 64, "rows")
assert(cols(c) == 64, "cols")
let d = subm(c, ref)
let sse = at(sum(sum(mulm(d, d), 0), 1), 0, 0)
assert(sse < 1e-20, "sse")
print "GPUMATMUL OK", sse
