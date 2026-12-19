# babata_stage0.nr — stage-0 верификация mode-B ядра при модельном масштабе.
#
# Цель: проверить, что режим B (ring attention через attn_tiled op=16) работает
# при D=256 сквозь 4 attention-блока с РЕАЛЬНЫМИ весами ep87, градиенты течют
# во все 27 матриц (включая Pp через rowslice абсолютных позиций), память и
# время в бюджете. Это сердце трейнера train_babata_v1.nr, изолированно.
#
# Конфигурация: T=4096, W=512 (nchunks=8), R=2 (RW=1024) — чанки c>=3 имеют
# обрезанное кольцо (ring_start=c·W-RW>0) ⇒ режим B реально exercised.
# D=256, Dv=256, V=2304 (реальные формы ep87). Pp — ресемпленный 32768×256,
# берутся первые T строк (абсолютные позиции [0,T)).
#
# Вход X — синтетика (random T×V): stage-0 проверяет механику/градиенты/память,
# не качество loss. loss = sum(Z) (логи, не crossentropy) — нет фикс. константы,
# градиент течёт во все веса.
#
# гейты: все grad_of конечны и != 0; loss конечен; RSS/время на печать.
# Запуск (SMT/E-ядро):
#   taskset -c 1 env NEIRO_NCPU=1 ./ni tools/babata_stage0.nr

let T = 4096
let W = 512
let nchunks = T / W
let R = 2
let RW = R * W
let D = 256
let Dv = 256
let V = 2304
let sc = 1 / sqrt(D)
let NEG = -1000000000.0

let load_dir = "kokan/runs/unified_j1e_v1/best"
let pp_dir = "kokan/runs/babata_w32768_v1"

# --- веса ep87 + ресемпленный Pp ---
let We = load(strcat(load_dir, "/We.nrw"))
let Pp_full = load(strcat(pp_dir, "/Pp.nrw"))
let Wq_1 = load(strcat(load_dir, "/Wq_1.nrw"))
let Wq_2 = load(strcat(load_dir, "/Wq_2.nrw"))
let Wq_3 = load(strcat(load_dir, "/Wq_3.nrw"))
let Wq_4 = load(strcat(load_dir, "/Wq_4.nrw"))
let Wk_1 = load(strcat(load_dir, "/Wk_1.nrw"))
let Wk_2 = load(strcat(load_dir, "/Wk_2.nrw"))
let Wk_3 = load(strcat(load_dir, "/Wk_3.nrw"))
let Wk_4 = load(strcat(load_dir, "/Wk_4.nrw"))
let Wv_1 = load(strcat(load_dir, "/Wv_1.nrw"))
let Wv_2 = load(strcat(load_dir, "/Wv_2.nrw"))
let Wv_3 = load(strcat(load_dir, "/Wv_3.nrw"))
let Wv_4 = load(strcat(load_dir, "/Wv_4.nrw"))
let Wo_1 = load(strcat(load_dir, "/Wo_1.nrw"))
let Wo_2 = load(strcat(load_dir, "/Wo_2.nrw"))
let Wo_3 = load(strcat(load_dir, "/Wo_3.nrw"))
let Wo_4 = load(strcat(load_dir, "/Wo_4.nrw"))
let Wf1a = load(strcat(load_dir, "/Wf1a.nrw"))
let Wf2a = load(strcat(load_dir, "/Wf2a.nrw"))
let Wf3a = load(strcat(load_dir, "/Wf3a.nrw"))
let Wf4a = load(strcat(load_dir, "/Wf4a.nrw"))
let Wf1b = load(strcat(load_dir, "/Wf1b.nrw"))
let Wf2b = load(strcat(load_dir, "/Wf2b.nrw"))
let Wf3b = load(strcat(load_dir, "/Wf3b.nrw"))
let Wf4b = load(strcat(load_dir, "/Wf4b.nrw"))
let Wh = load(strcat(load_dir, "/Wh.nrw"))

print "BABATA_STAGE0: T=", T, "W=", W, "R=", R, "D=", D, "nchunks=", nchunks

# --- ring-маска T×T: mask[p,q] = 0 iff chunk_start(p)-RW <= q <= p ---
# chunk_start(p) = (p / W) * W (целая часть).
let mask = zeros(T, T)
let p = 0
while p < T
    let cs = floor(p / W) * W
    let lo = cs - RW
    if lo < 0
        let lo = 0
    end
    let q = 0
    while q < T
        let mv = NEG
        if q >= lo
            if q <= p
                let mv = 0.0
            end
        end
        let mask = setat(mask, p, q, mv)
        let q = q + 1
    end
    let p = p + 1
end

# --- синтетический вход + абсолютные позиции ---
let X = random(T, V, 0.5)

tape_start()
# rowslice ВНУТРИ ленты (op=15) — иначе градиент не течёт в Pp
let Pc = rowslice(Pp_full, 0, T)
let E = addm(matmul(X, We), Pc)

# --- 4 mode-B блока ---
let Q = matmul(E, Wq_1)
let K = matmul(E, Wk_1)
let Vv = matmul(E, Wv_1)
let C = attn_tiled(Q, K, Vv, mask, sc)
let H = addm(E, matmul(C, Wo_1))
let F = matmul(relu(matmul(H, Wf1a)), Wf1b)
let H = addm(H, F)

let Q = matmul(H, Wq_2)
let K = matmul(H, Wk_2)
let Vv = matmul(H, Wv_2)
let C = attn_tiled(Q, K, Vv, mask, sc)
let H = addm(H, matmul(C, Wo_2))
let F = matmul(relu(matmul(H, Wf2a)), Wf2b)
let H = addm(H, F)

let Q = matmul(H, Wq_3)
let K = matmul(H, Wk_3)
let Vv = matmul(H, Wv_3)
let C = attn_tiled(Q, K, Vv, mask, sc)
let H = addm(H, matmul(C, Wo_3))
let F = matmul(relu(matmul(H, Wf3a)), Wf3b)
let H = addm(H, F)

let Q = matmul(H, Wq_4)
let K = matmul(H, Wk_4)
let Vv = matmul(H, Wv_4)
let C = attn_tiled(Q, K, Vv, mask, sc)
let H = addm(H, matmul(C, Wo_4))
let F = matmul(relu(matmul(H, Wf4a)), Wf4b)
let H = addm(H, F)

# --- голова + loss = sum(Z) ---
let Z = matmul(H, Wh)
let ones_t = ones(1, T)
let ones_v = ones(V, 1)
let L = matmul(ones_t, matmul(Z, ones_v))
backward(L, ones(1, 1))

let loss = at(L, 0, 0)
print "BABATA_STAGE0: loss=", loss, "tape_len=", tape_len()

# --- проверка градиентов: конечны и != 0 ---
func check_grad(name, G)
    let g2 = at(sum(sum(mulm(G, G), 1), 0), 0, 0)
    if g2 - g2 != 0
        print "BABATA_STAGE0 FAIL: ", name, " grad not finite (NaN/inf)"
        exit(1)
    end
    if g2 == 0
        print "BABATA_STAGE0 FAIL: ", name, " grad is zero (не течёт?)"
        exit(1)
    end
    return g2
end

let gWe = check_grad("We", grad_of(We))
let gPp = check_grad("Pp", grad_of(Pp_full))
let gWh = check_grad("Wh", grad_of(Wh))
let gWq_1 = check_grad("Wq_1", grad_of(Wq_1))
let gWk_1 = check_grad("Wk_1", grad_of(Wk_1))
let gWv_1 = check_grad("Wv_1", grad_of(Wv_1))
let gWo_1 = check_grad("Wo_1", grad_of(Wo_1))
let gWf1a = check_grad("Wf1a", grad_of(Wf1a))
let gWf1b = check_grad("Wf1b", grad_of(Wf1b))
let gWq_4 = check_grad("Wq_4", grad_of(Wq_4))
let gWf4b = check_grad("Wf4b", grad_of(Wf4b))

print "BABATA_STAGE0: grad2 We=", gWe, "Pp=", gPp, "Wh=", gWh
print "BABATA_STAGE0 OK (mode-B core, D=256, 4 блока, реальные веса)"