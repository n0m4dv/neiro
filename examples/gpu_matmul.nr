# gpu_matmul.nr — F4.3: честный замер «CPU vs GPU-helper через exec».
# CPU: matmul(A,B), A=B=0.5, M×M, f64, медиана reps после 2 прогревов.
# Helper: exec(gpu_matmul A.nrw B.nrw C.nrw) — end-to-end, включая запуск
# процесса, CUDA init, H2D/D2H, файловый io. Сверка результата с CPU по
# SSE (нативные mulm/sum, без интерпретируемых циклов).
# Критерий F4.3: helper быстрее CPU-f64 на M=512 >= 1.5x С передачами.
# Usage: ni examples/gpu_matmul.nr [M] [reps] [helper_path]
# Профиль подписывается: ./ni печатает cpuinfo; запускать под taskset.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func median(times, n)
    # сортировка вставками по матрице n×1 (n мал)
    let i = 1
    while i < n
        let key = at(times, i, 0)
        let j = i - 1
        while j >= 0
            if at(times, j, 0) > key
                setat(times, j + 1, 0, at(times, j, 0))
                let j = j - 1
            else
                break
            end
        end
        setat(times, j + 1, 0, key)
        let i = i + 1
    end
    return at(times, floor(n / 2), 0)
end

let M = 512
let reps = 5
let helper = "tochka_sborki/gpu_matmul"
if argc() >= 1
    let M = tonum(arg(0))
end
if argc() >= 2
    let reps = tonum(arg(1))
    if reps < 1
        let reps = 1
    end
end
if argc() >= 3
    let helper = arg(2)
end

print "cpuinfo:", cpuinfo()
print "GPUHELPER M=", M, " reps=", reps

let A = scalem(ones(M, M), 0.5)
let B = scalem(ones(M, M), 0.5)
let pa = "/tmp/neiro_gpuhm_A.nrw"
let pb = "/tmp/neiro_gpuhm_B.nrw"
let pc = "/tmp/neiro_gpuhm_C.nrw"
save(A, pa)
save(B, pb)

# --- CPU: 2 прогрева + reps замеров, медиана ---
let w = 0
while w < 2
    let Cw = matmul(A, B)
    let w = w + 1
end
let ct = zeros(reps, 1)
let i = 0
while i < reps
    let t0 = time()
    let Ccpu = matmul(A, B)
    let t1 = time()
    setat(ct, i, 0, t1 - t0)
    let i = i + 1
end
let cpu_s = median(ct, reps)
let cpu_ms = cpu_s * 1000

# --- helper: 1 прогрев (он же проверка запуска) + reps замеров ---
let cmd = strcat(helper, " ")
let cmd = strcat(cmd, pa)
let cmd = strcat(cmd, " ")
let cmd = strcat(cmd, pb)
let cmd = strcat(cmd, " ")
let cmd = strcat(cmd, pc)
let rc = exec(cmd)
assert(rc == 0, "gpu_matmul helper rc=0 (прогрев)")
let ht = zeros(reps, 1)
let i = 0
while i < reps
    let t0 = time()
    let rc2 = exec(cmd)
    let t1 = time()
    assert(rc2 == 0, "gpu_matmul helper rc=0")
    setat(ht, i, 0, t1 - t0)
    let i = i + 1
end
let helper_s = median(ht, reps)
let helper_ms = helper_s * 1000

# --- сверка: SSE разницы нативными операциями ---
let Cgpu = load(pc)
let d = subm(Ccpu, Cgpu)
let sse = at(sum(sum(mulm(d, d), 0), 1), 0, 0)
assert(sse < 1e-16, "GPU результат совпадает с CPU (SSE < 1e-16)")

let cpu_gflops = (2 * M * M * M) / (cpu_s * 1e9)
let ratio = cpu_s / helper_s
let verdict = "FAIL (<1.5x)"
if ratio >= 1.5
    let verdict = "PASS (>=1.5x)"
end
print "GPUHELPER cpu_ms=", cpu_ms, " helper_ms=", helper_ms, " ratio=", ratio, " cpu_gflops=", cpu_gflops, " sse=", sse
print "GPUHELPER criterion M=", M, " >=1.5x with transfers: ", verdict
exit(0)