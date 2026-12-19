# v0.7 f32: проверка autograd-совместимости gpumatmul.
# gpumatmul пишет тот же tape-узел op=1, что и matmul, поэтому backward
# должен вернуть те же градиенты по обоим операндам. Демон — f32-режим.
# Usage: NEIRO_GPU_PORT=19779 ./ni tools/gpu_gradcheck.nr
# Печатает "GPUGRAD OK <maxdiff>" при успехе.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let m = zeros(1, 1)
        print at(m, 1, 1)
    end
end

func mclone(m)
    let r = rows(m)
    let c = cols(m)
    let out = zeros(r, c)
    let i = 0
    while i < r
        let j = 0
        while j < c
            let out = setat(out, i, j, at(m, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    return out
end

func maxdiff(a, b)
    let best = 0
    let i = 0
    while i < rows(a)
        let j = 0
        while j < cols(a)
            let d = at(a, i, j) - at(b, i, j)
            if d < 0
                let d = -d
            end
            if d > best
                let best = d
            end
            let j = j + 1
        end
        let i = i + 1
    end
    return best
end

let R = 7
let K = 5
let C = 6
let x = zeros(R, K)
let w = zeros(K, C)
let i = 0
while i < R
    let j = 0
    while j < K
        let x = setat(x, i, j, (i + 2 * j + 1) / 11)
        let j = j + 1
    end
    let i = i + 1
end
let i = 0
while i < K
    let j = 0
    while j < C
        let w = setat(w, i, j, (3 * i + j + 2) / 13)
        let j = j + 1
    end
    let i = i + 1
end

# analytic: GPU-forward + штатный backward по ленте
tape_start()
let y = gpumatmul(x, w)
let loss = sum(sum(mulm(y, y), 0), 1)
tape_stop()
backward(loss, ones(1, 1))
let gx_gpu = mclone(grad_of(x))
let gw_gpu = mclone(grad_of(w))

# эталон: CPU matmul + тот же backward
tape_start()
let yr = matmul(x, w)
let lossr = sum(sum(mulm(yr, yr), 0), 1)
tape_stop()
backward(lossr, ones(1, 1))
let gx_cpu = grad_of(x)
let gw_cpu = grad_of(w)

let dx = maxdiff(gx_gpu, gx_cpu)
let dw = maxdiff(gw_gpu, gw_cpu)
assert(dx < 1e-4, "dx")
assert(dw < 1e-4, "dw")
print "GPUGRAD OK", dx, dw
