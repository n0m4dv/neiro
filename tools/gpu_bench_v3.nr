# Замер gpumatmul (opt-in CUDA-демон) на реальных формах train_v3:
#   attention-logits: Q[W,D] x Kt[D,W], W=4096, D=256
#   attention-output: P[W,W] x V[W,D]
# Требует запущенного gpu_matmul_daemon (порт через NEIRO_GPU_PORT).
# Usage: NEIRO_GPU_PORT=19781 NEIRO_NCPU=1 ./ni tools/gpu_bench_v3.nr

func bench_cpu(a, b)
    let t0 = time()
    let c = matmul(a, b)
    return time() - t0
end

func bench_gpu(a, b)
    let t0 = time()
    let c = gpumatmul(a, b)
    return time() - t0
end

let warm_a = scalem(ones(256, 256), 0.1)
let warm_c = gpumatmul(warm_a, warm_a)
print "GPUBENCH warmup ok"

let q = scalem(ones(4096, 256), 0.01)
let kt = scalem(ones(256, 4096), 0.01)
let tc1 = bench_cpu(q, kt)
let tg1 = bench_gpu(q, kt)
print "GPUBENCH shape=logits M=4096 K=256 N=4096 cpu_s=", tc1, " gpu_s=", tg1, " speedup=", tc1 / tg1

let p = scalem(ones(4096, 4096), 0.001)
let v = scalem(ones(4096, 256), 0.01)
let tc2 = bench_cpu(p, v)
let tg2 = bench_gpu(p, v)
print "GPUBENCH shape=context M=4096 K=4096 N=256 cpu_s=", tc2, " gpu_s=", tg2, " speedup=", tc2 / tg2
