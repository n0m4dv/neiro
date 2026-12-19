# attn_causal_scale.nr — замер памяти/времени op=17 attn_causal_tiled на
# больших T (этап 02 §2.4 v2): синтетический forward+backward, D=256 (боевая
# размерность Babata). Цель: доказать, что flash-пересчёт backward держит
# память O(ATTN_TILE·B) + плотные градиенты, а не O(T·B) (v1 dense).
#
# Запуск (SMT core 1, P-пул не трогать):
#   taskset -c 1 env NEIRO_NCPU=1 ./ni tools/attn_causal_scale.nr 16384
# RSS/время — внешне (python3 resource.getrusage(RUSAGE_CHILDREN)).

let T = 16384          # замер-цель; другие T — правкой константы
let D = 256
let sc = 0.0625         # 1/sqrt(256)

print "SCALE: T=", T, " D=", D

let q = random(T, D, 0.3)
let k = random(T, D, 0.3)
let v = random(T, D, 0.3)

tape_start()
let C = attn_causal_tiled(q, k, v, sc)
let ones_v = ones(D, 1)
let ones_t = ones(1, T)
let L = matmul(ones_t, matmul(C, ones_v))
backward(L, ones(1, 1))
let gq = grad_of(q)
let gk = grad_of(k)
let gv = grad_of(v)

# градиенты должны быть ненулевые (backward реально отработал)
let s = 0.0
let i = 0
while i < 64
    let s = s + abs(at(gq, i, 0)) + abs(at(gk, i, 0)) + abs(at(gv, i, 0))
    let i = i + 1
end
if s <= 0.0
    print "SCALE FAIL: градиенты нулевые"
    exit(1)
end

print "SCALE OK: T=", T, " grad_sum_probe=", s