# ROPE-17 (17.12, Фаза 0 Babata B12): вариант train_babata_curr17 с rotary
# позиционированием вместо additive Pp. Мотив: абсолютные позиции ep87 ломаются
# СРАЗУ за training range W=2176 (D11: 4k→0.159, 32k→0.005); RoPE = относительные
# позиции by construction, экстраполирование на 32768 без обучения позиций.
# Механика (чистый язык, без новых builtin'ов — всё дифференцируемо через tape):
#   Q_rot = mulm(Q, CosM) + mulm(matmul(Q, Perm), SinM)  (аналогично K)
# константы CosM/SinM (W×D) и Perm (D×D) — tools/rope_prep.nr (Тейлор cos/sin,
# т.к. в языке нет sin/cos builtin'ов; база=10000, D=256, 128 пар).
# Pp НЕ прибавляется к E по умолчанию (позиции только RoPE); env
# NEIROMANTIK_PP_MODE=add добавляет additive Pp к E (фикс C 19.12: separator
# 62.26 identity vs 62.30 поворот-250k — виноват Pp-skip/no-position, не поворот).
# Загрузка Pp/VPp сохранена
# (оптимизатор инертен: grad=0), checkpoint-совместимость не нарушена.
# Цена (задокументировано, B12): Wq/Wk наследуются под additive PE →misalignment,
# отрабатывается внутри объединённого цикла (ретрейн + вливание books на 32k).
#
# CURRICULUM-17 (0.7.0.8, этап 02 §2.4): вариант train_v4_chainfix_rs для
# ступеней T≥16384 — attention-блок заменён на attn_causal_tiled (tape
# op=17, flash-backward): плотный путь (matmul+scalem+addm(Cmask)+softmax+
# matmul) при T=32768 материализовал бы ~160 ГБ и строил Cmask 32768×32768
# (8 ГБ + 536M setat) — мертва. Каузальность j<=i имплицитна в op=17
# (restart-схема = plain causal). Остальные механики — без изменений
# (rowslice(Pp,0,W) restart-позиции, VPp shape-guard нет — Pp уже 32768).
# Замеры op=17: tools/attn_causal_scale.nr (T=16384 D=256 = 0.64 ГБ RSS).
# База: tools/train_v4_chainfix_rs.nr (RS-VARIANT, chainfix-база).
# CHAIN-FIX (2026-12-10): блоки 2-4 читают H (выход предыдущего блока) вместо E.
# База: train_v4_long.nr (оригинальная цепь — баг: блоки 1-3 мёртвые узлы, F1;
# см. doc/f1_dead_blocks_resolution_20261210.md). Warm start: zero-init
# Wo_1..3/Wf1b..3b (ReZero-style) — функция исходно сохраняется.
# Правки применены к ОБОИМ forward-инстансам (train-loop и val-loop).
# models/neiromantik/train_v4.nr — СГЕНЕРИРОВАНО tools/gen_arch_v4.py.
# neiromantik-1: LM-imprint предметных/core-корпусов поверх v0.2-ru.
# W=128 — одна выровненная пара «промпт/ответ» на окно; Pp остаётся
# полной (4096 строк), в forward берутся первые W позиций.
#
# Usage: ni models/neiromantik/train_v4.nr [ids] [ids_val] [epochs]
#        [out_dir] [load_dir] [W] [eta] [momentum]
# Env NEIROMANTIK_LR_EFF=x: eta = x*(1-momentum) — эффективный шаг SGD.
# Env NEIROMANTIK_TRAIN_ONLY=Wh,Wh2: обнулить градиенты остальных весов.
# Env NEIROMANTIK_RESUME=1: продолжить эпохи из load_dir/meta.txt.
# best содержит momentum-буферы best-эпохи (безопасно для resume).
func lab_mm(a, b, gpu)
    if gpu == 1
        return gpumatmul(a, b)
    end
    return matmul(a, b)
end

func cmap_from_vocab(vocab)
    let cps = codepoints(vocab)
    let cmap = zeros(1114112, 1)
    let i = 0
    while i < rows(cps)
        let cmap = setat(cmap, at(cps, i, 0), 0, i)
        let i = i + 1
    end
    return cmap
end

func causal_mask(W)
    let S = zeros(W, W)
    let i = 0
    while i < W
        let j = i + 1
        while j < W
            let S = setat(S, i, j, -1000000000)
            let j = j + 1
        end
        let i = i + 1
    end
    return S
end

# pos_slice (setat-цикл, 295K вызовов/окно, градиент не течёт) заменён на
# встроенный rowslice(Pp, 0, W) — 0.7.0.6, tape op=15, см. шапку.

let ids_path = "kokan/ru_v02/tasks_dlg/ids.nrw"
let val_path = "kokan/ru_v02/tasks_dlg/ids_val.nrw"
let epochs = 20
let out_dir = "kokan/weights/neiromantik-1"
let load_dir = "kokan/weights/neiromantik-v0.2-ru/best"
let cfg_W = 128
let eta0 = 0.02
let momentum = 0.9
if argc() >= 1
    let ids_path = arg(0)
end
if argc() >= 2
    let val_path = arg(1)
end
if argc() >= 3
    let epochs = tonum(arg(2))
end
if argc() >= 4
    let out_dir = arg(3)
end
if argc() >= 5
    let load_dir = arg(4)
end
if argc() >= 6
    let cfg_W = tonum(arg(5))
end
if argc() >= 7
    let eta0 = tonum(arg(6))
end
if argc() >= 8
    let momentum = tonum(arg(7))
end

let seed = 1337
if slen(env("NEIROMANTIK_SEED")) > 0
    let seed = tonum(env("NEIROMANTIK_SEED"))
end
let lab_gpu = 0
if streq(env("NEIROMANTIK_GPU_GEMM"), "1") == 1
    let lab_gpu = 1
end
let clip = 1.0
if slen(env("NEIROMANTIK_CLIP")) > 0
    let clip = tonum(env("NEIROMANTIK_CLIP"))
end
let decay = 1
if slen(env("NEIROMANTIK_DECAY")) > 0
    let decay = tonum(env("NEIROMANTIK_DECAY"))
end
let wd = 0
if slen(env("NEIROMANTIK_WD")) > 0
    let wd = tonum(env("NEIROMANTIK_WD"))
end
# SGD-momentum: V=m*V+eta*g, значит реальный шаг = eta/(1-m).
# NEIROMANTIK_LR_EFF позволяет задавать именно реальный шаг;
# без него поведение старых прогонов не меняется.
let lr_eff = 0
if slen(env("NEIROMANTIK_LR_EFF")) > 0
    let lr_eff = tonum(env("NEIROMANTIK_LR_EFF"))
end
if lr_eff > 0
    let eta0 = lr_eff * (1 - momentum)
end
# Имя подстроки в списке через запятую: пусто = учатся все веса.
let train_only = env("NEIROMANTIK_TRAIN_ONLY")
let lg = 100
if slen(env("NEIROMANTIK_LOG")) > 0
    let lg = tonum(env("NEIROMANTIK_LOG"))
end
let save_every = 0
if slen(env("NEIROMANTIK_SAVE_EVERY")) > 0
    let save_every = tonum(env("NEIROMANTIK_SAVE_EVERY"))
end
# best (по val_loss) или last (последняя эпоха): на маленьких
# task-корпусах val рано уходит в переобучение, а exact-match gates
# меряют знание обучающих пар — иногда нужны веса последней эпохи.
let pick = "best"
if streq(env("NEIROMANTIK_PICK"), "last") == 1
    let pick = "last"
end
seed(seed)

let ids = load(ids_path)
let ids_val = load(val_path)
let ntext = rows(ids)
let nval = rows(ids_val)
let bpe_offset = 4096
# id 2301 не встречается ни в одной task-паре (V=2304): паддинг
# выведен из crossentropy и аккуратности, иначе ~2/3 окна — это
# идеально предсказуемые пробелы и метрика врёт.
let pad_id = 2301
let nl_id = 511   # longctx compact: "\nОтвет:" — один BPE-токен 511
let nl_id2 = 10   # joint replay (фаза 91, option 1): task-пара "\n" после
                  # вопроса (prep_task_bpe NL_ID). Dual-trigger: в compact-
                  # окнах 10 встречается только ПОСЛЕ 511 (хвост ответа) —
                  # маска не меняется; в task-окнах 511 нет вовсе — этот
                  # триггер спасает их от пустой маски. Проверка:
                  # tools/test_dual_trigger_mask.py
let ans_only = 0
if streq(env("NEIROMANTIK_ANSWER_ONLY"), "1") == 1
    let ans_only = 1
end
let V = 0
let ii = 0
while ii < ntext
    let cp = at(ids, ii, 0)
    if cp - bpe_offset + 1 > V
        let V = cp - bpe_offset + 1
    end
    let ii = ii + 1
end
let W = cfg_W
let nwin = floor(ntext / W)
let nvalwin = floor(nval / W)
if matcap() < W * W
    print "V4: FATAL matcap < W*W"
    exit(1)
end
let best = 1000000000
let best_epoch = 0
# Возобновление: epoch=N у промежуточного чекпоинта, best_epoch=N у best.
let start_epoch = 0
if streq(env("NEIROMANTIK_RESUME"), "1") == 1
    let mh = exec(strcat("test -f ", strcat(load_dir, "/meta.txt")))
    if mh == 0
        let mt = read_text(strcat(load_dir, "/meta.txt"))
        let pb = strfind(mt, "\nbest_epoch=")
        if pb >= 0
            let start_epoch = tonum(substr(mt, pb + 13, 16))
        else
            let pe = strfind(mt, "\nepoch=")
            if pe >= 0
                let start_epoch = tonum(substr(mt, pe + 8, 16))
            end
        end
        let pv = strfind(mt, "\nval_loss=")
        if pv >= 0
            let best = tonum(substr(mt, pv + 11, 16))
        end
    end
end
print "V4: ids=", ntext, " val_ids=", nval, " Vmax=", V, " W=", W, " wins=", nwin, " val_wins=", nvalwin, " epochs=", epochs, " eta=", eta0, " mom=", momentum, " eff_lr=", eta0 / (1 - momentum), " lr_eff_env=", lr_eff, " resume=", start_epoch, " load=", load_dir
let We = zeros(1, 1)
let Pp = zeros(1, 1)
let Wq_1 = zeros(1, 1)
let Wq_2 = zeros(1, 1)
let Wq_3 = zeros(1, 1)
let Wq_4 = zeros(1, 1)
let Wk_1 = zeros(1, 1)
let Wk_2 = zeros(1, 1)
let Wk_3 = zeros(1, 1)
let Wk_4 = zeros(1, 1)
let Wv_1 = zeros(1, 1)
let Wv_2 = zeros(1, 1)
let Wv_3 = zeros(1, 1)
let Wv_4 = zeros(1, 1)
let Wo_1 = zeros(1, 1)
let Wo_2 = zeros(1, 1)
let Wo_3 = zeros(1, 1)
let Wo_4 = zeros(1, 1)
let Wf1a = zeros(1, 1)
let Wf2a = zeros(1, 1)
let Wf3a = zeros(1, 1)
let Wf4a = zeros(1, 1)
let Wf1b = zeros(1, 1)
let Wf2b = zeros(1, 1)
let Wf3b = zeros(1, 1)
let Wf4b = zeros(1, 1)
let Wh = zeros(1, 1)
let VWe = zeros(1, 1)
let VPp = zeros(1, 1)
let VWq_1 = zeros(1, 1)
let VWq_2 = zeros(1, 1)
let VWq_3 = zeros(1, 1)
let VWq_4 = zeros(1, 1)
let VWk_1 = zeros(1, 1)
let VWk_2 = zeros(1, 1)
let VWk_3 = zeros(1, 1)
let VWk_4 = zeros(1, 1)
let VWv_1 = zeros(1, 1)
let VWv_2 = zeros(1, 1)
let VWv_3 = zeros(1, 1)
let VWv_4 = zeros(1, 1)
let VWo_1 = zeros(1, 1)
let VWo_2 = zeros(1, 1)
let VWo_3 = zeros(1, 1)
let VWo_4 = zeros(1, 1)
let VWf1a = zeros(1, 1)
let VWf2a = zeros(1, 1)
let VWf3a = zeros(1, 1)
let VWf4a = zeros(1, 1)
let VWf1b = zeros(1, 1)
let VWf2b = zeros(1, 1)
let VWf3b = zeros(1, 1)
let VWf4b = zeros(1, 1)
let VWh = zeros(1, 1)
let GWe = zeros(1, 1)
let GPp = zeros(1, 1)
let GWq_1 = zeros(1, 1)
let GWq_2 = zeros(1, 1)
let GWq_3 = zeros(1, 1)
let GWq_4 = zeros(1, 1)
let GWk_1 = zeros(1, 1)
let GWk_2 = zeros(1, 1)
let GWk_3 = zeros(1, 1)
let GWk_4 = zeros(1, 1)
let GWv_1 = zeros(1, 1)
let GWv_2 = zeros(1, 1)
let GWv_3 = zeros(1, 1)
let GWv_4 = zeros(1, 1)
let GWo_1 = zeros(1, 1)
let GWo_2 = zeros(1, 1)
let GWo_3 = zeros(1, 1)
let GWo_4 = zeros(1, 1)
let GWf1a = zeros(1, 1)
let GWf2a = zeros(1, 1)
let GWf3a = zeros(1, 1)
let GWf4a = zeros(1, 1)
let GWf1b = zeros(1, 1)
let GWf2b = zeros(1, 1)
let GWf3b = zeros(1, 1)
let GWf4b = zeros(1, 1)
let GWh = zeros(1, 1)
print "V4: loading ", load_dir
let hm = exec(strcat("test -f ", strcat(load_dir, "/Wh.nrw")))
if hm != 0
    print "V4: FATAL нет весов в ", load_dir
    exit(1)
end
let We = load(strcat(load_dir, "/We.nrw"))
let Pp = load(strcat(load_dir, "/Pp.nrw"))
# RoPE-константы (tools/rope_prep.nr): угол-матрицы W×D + перестановка пар D×D
let rope_dir = "kokan/runs/babata_w32768_v1/phase0"
if slen(env("NEIROMANTIK_ROPE_DIR")) > 0
    let rope_dir = env("NEIROMANTIK_ROPE_DIR")
end
# Фикс C (19.12): env NEIROMANTIK_PP_MODE=add -> additive Pp к E (позиция ep87).
# Дефолт skip (семантика B14: позиции только RoPE). Separator-диагностика: виноват
# Pp-skip (identity 62.26 ≈ поворот 62.30), не поворот — additive Pp восстанавливает.
let pp_mode = "skip"
if strfind(env("NEIROMANTIK_PP_MODE"), "add") >= 0
    let pp_mode = "add"
end
let CosM = load(strcat(rope_dir, "/rope_cos.nrw"))
let SinM = load(strcat(rope_dir, "/rope_sin.nrw"))
let Perm = load(strcat(rope_dir, "/rope_perm.nrw"))
if cols(CosM) != cols(We)
    print "ROPE-17: FATAL CosM cols != D модели"
    exit(1)
end
if rows(CosM) < cfg_W
    print "ROPE-17: FATAL строк CosM меньше W"
    exit(1)
end
# срез углов под W один раз (W=cfg_W, линеен); константы — вне tape
let CosW = rowslice(CosM, 0, W)
let SinW = rowslice(SinM, 0, W)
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
let D = cols(We)
let Dff = cols(Wf1a)
let V = rows(We)
# vocab ВСЕГДА покрывает все строки We: на маленьком корпусе
# укороченный vocab.txt ломал generate_v2 в первом же matmul.
let vocab = ""
let vi = 0
while vi < V
    let vocab = strcat(vocab, chr(bpe_offset + vi))
    let vi = vi + 1
end
let VWe = scalem(We, 0)
let VPp = scalem(Pp, 0)
let VWq_1 = scalem(Wq_1, 0)
let VWq_2 = scalem(Wq_2, 0)
let VWq_3 = scalem(Wq_3, 0)
let VWq_4 = scalem(Wq_4, 0)
let VWk_1 = scalem(Wk_1, 0)
let VWk_2 = scalem(Wk_2, 0)
let VWk_3 = scalem(Wk_3, 0)
let VWk_4 = scalem(Wk_4, 0)
let VWv_1 = scalem(Wv_1, 0)
let VWv_2 = scalem(Wv_2, 0)
let VWv_3 = scalem(Wv_3, 0)
let VWv_4 = scalem(Wv_4, 0)
let VWo_1 = scalem(Wo_1, 0)
let VWo_2 = scalem(Wo_2, 0)
let VWo_3 = scalem(Wo_3, 0)
let VWo_4 = scalem(Wo_4, 0)
let VWf1a = scalem(Wf1a, 0)
let VWf2a = scalem(Wf2a, 0)
let VWf3a = scalem(Wf3a, 0)
let VWf4a = scalem(Wf4a, 0)
let VWf1b = scalem(Wf1b, 0)
let VWf2b = scalem(Wf2b, 0)
let VWf3b = scalem(Wf3b, 0)
let VWf4b = scalem(Wf4b, 0)
let VWh = scalem(Wh, 0)
let hv = exec(strcat("test -f ", strcat(load_dir, "/VWe.nrw")))
if hv == 0
    let VWe = load(strcat(load_dir, "/VWe.nrw"))
    let VPp = load(strcat(load_dir, "/VPp.nrw"))
    let VWq_1 = load(strcat(load_dir, "/VWq_1.nrw"))
    let VWq_2 = load(strcat(load_dir, "/VWq_2.nrw"))
    let VWq_3 = load(strcat(load_dir, "/VWq_3.nrw"))
    let VWq_4 = load(strcat(load_dir, "/VWq_4.nrw"))
    let VWk_1 = load(strcat(load_dir, "/VWk_1.nrw"))
    let VWk_2 = load(strcat(load_dir, "/VWk_2.nrw"))
    let VWk_3 = load(strcat(load_dir, "/VWk_3.nrw"))
    let VWk_4 = load(strcat(load_dir, "/VWk_4.nrw"))
    let VWv_1 = load(strcat(load_dir, "/VWv_1.nrw"))
    let VWv_2 = load(strcat(load_dir, "/VWv_2.nrw"))
    let VWv_3 = load(strcat(load_dir, "/VWv_3.nrw"))
    let VWv_4 = load(strcat(load_dir, "/VWv_4.nrw"))
    let VWo_1 = load(strcat(load_dir, "/VWo_1.nrw"))
    let VWo_2 = load(strcat(load_dir, "/VWo_2.nrw"))
    let VWo_3 = load(strcat(load_dir, "/VWo_3.nrw"))
    let VWo_4 = load(strcat(load_dir, "/VWo_4.nrw"))
    let VWf1a = load(strcat(load_dir, "/VWf1a.nrw"))
    let VWf2a = load(strcat(load_dir, "/VWf2a.nrw"))
    let VWf3a = load(strcat(load_dir, "/VWf3a.nrw"))
    let VWf4a = load(strcat(load_dir, "/VWf4a.nrw"))
    let VWf1b = load(strcat(load_dir, "/VWf1b.nrw"))
    let VWf2b = load(strcat(load_dir, "/VWf2b.nrw"))
    let VWf3b = load(strcat(load_dir, "/VWf3b.nrw"))
    let VWf4b = load(strcat(load_dir, "/VWf4b.nrw"))
    let VWh = load(strcat(load_dir, "/VWh.nrw"))
end
let GWe = scalem(We, 0)
let GPp = scalem(Pp, 0)
let GWq_1 = scalem(Wq_1, 0)
let GWq_2 = scalem(Wq_2, 0)
let GWq_3 = scalem(Wq_3, 0)
let GWq_4 = scalem(Wq_4, 0)
let GWk_1 = scalem(Wk_1, 0)
let GWk_2 = scalem(Wk_2, 0)
let GWk_3 = scalem(Wk_3, 0)
let GWk_4 = scalem(Wk_4, 0)
let GWv_1 = scalem(Wv_1, 0)
let GWv_2 = scalem(Wv_2, 0)
let GWv_3 = scalem(Wv_3, 0)
let GWv_4 = scalem(Wv_4, 0)
let GWo_1 = scalem(Wo_1, 0)
let GWo_2 = scalem(Wo_2, 0)
let GWo_3 = scalem(Wo_3, 0)
let GWo_4 = scalem(Wo_4, 0)
let GWf1a = scalem(Wf1a, 0)
let GWf2a = scalem(Wf2a, 0)
let GWf3a = scalem(Wf3a, 0)
let GWf4a = scalem(Wf4a, 0)
let GWf1b = scalem(Wf1b, 0)
let GWf2b = scalem(Wf2b, 0)
let GWf3b = scalem(Wf3b, 0)
let GWf4b = scalem(Wf4b, 0)
let GWh = scalem(Wh, 0)
if rows(Pp) < W
    print "V4: FATAL Pp строк меньше W"
    exit(1)
end
# Cmask НЕ строится: op=17 каузален имплицитно (плотная маска T×B при
# T=32768 = 8 ГБ + 536M setat-вызовов — мертва)
let cmap = cmap_from_vocab(vocab)
let sc = 1 / sqrt(D)
let t0 = time()
exec(strcat("mkdir -p ", out_dir))
let bWe = We
let bPp = Pp
let bWq_1 = Wq_1
let bWq_2 = Wq_2
let bWq_3 = Wq_3
let bWq_4 = Wq_4
let bWk_1 = Wk_1
let bWk_2 = Wk_2
let bWk_3 = Wk_3
let bWk_4 = Wk_4
let bWv_1 = Wv_1
let bWv_2 = Wv_2
let bWv_3 = Wv_3
let bWv_4 = Wv_4
let bWo_1 = Wo_1
let bWo_2 = Wo_2
let bWo_3 = Wo_3
let bWo_4 = Wo_4
let bWf1a = Wf1a
let bWf2a = Wf2a
let bWf3a = Wf3a
let bWf4a = Wf4a
let bWf1b = Wf1b
let bWf2b = Wf2b
let bWf3b = Wf3b
let bWf4b = Wf4b
let bWh = Wh
let bVWe = VWe
let bVPp = VPp
let bVWq_1 = VWq_1
let bVWq_2 = VWq_2
let bVWq_3 = VWq_3
let bVWq_4 = VWq_4
let bVWk_1 = VWk_1
let bVWk_2 = VWk_2
let bVWk_3 = VWk_3
let bVWk_4 = VWk_4
let bVWv_1 = VWv_1
let bVWv_2 = VWv_2
let bVWv_3 = VWv_3
let bVWv_4 = VWv_4
let bVWo_1 = VWo_1
let bVWo_2 = VWo_2
let bVWo_3 = VWo_3
let bVWo_4 = VWo_4
let bVWf1a = VWf1a
let bVWf2a = VWf2a
let bVWf3a = VWf3a
let bVWf4a = VWf4a
let bVWf1b = VWf1b
let bVWf2b = VWf2b
let bVWf3b = VWf3b
let bVWf4b = VWf4b
let bVWh = VWh

let t = start_epoch
while t < epochs
    let eta = eta0 * pow(decay, t)
    let wi = 0
    let loss_sum = 0
    let correct_sum = 0
    let total_sum = 0
    while wi < nwin
        let st = wi * W
        tape_start()
        gc()
        let X = zeros(W, V)
        let Y = zeros(W, V)
        let M = zeros(W, 1)
        let seen_nl = 0
        let ti = 0
        while ti < W
            let vc = at(cmap, at(ids, st + ti, 0), 0)
            let X = setat(X, ti, vc, 1)
            let nx = st + ti + 1
            if nx >= ntext
                let nx = ntext - 1
            end
            let rawn = at(ids, nx, 0) - bpe_offset
            let trig = 0
            if rawn == nl_id
                let trig = 1
            end
            if rawn == nl_id2
                let trig = 1
            end
            if trig == 1
                if seen_nl == 0
                    let seen_nl = 1
                end
            end
            if rawn != pad_id
                let nc = at(cmap, at(ids, nx, 0), 0)
                let Y = setat(Y, ti, nc, 1)
                if ans_only == 0
                    let M = setat(M, ti, 0, 1)
                end
                if ans_only == 1
                    if seen_nl == 1
                        let M = setat(M, ti, 0, 1)
                    end
                end
            end
            let ti = ti + 1
        end
        let E = lab_mm(X, We, lab_gpu)
        if strfind(pp_mode, "add") >= 0
            let Pc = rowslice(Pp, 0, W)
            let E = addm(E, Pc)
        end
        let Q = lab_mm(E, Wq_1, lab_gpu)
        let K = lab_mm(E, Wk_1, lab_gpu)
        let Vv = lab_mm(E, Wv_1, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(E, lab_mm(C, Wo_1, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu)), Wf1b, lab_gpu)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq_2, lab_gpu)
        let K = lab_mm(H, Wk_2, lab_gpu)
        let Vv = lab_mm(H, Wv_2, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(H, lab_mm(C, Wo_2, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu)), Wf2b, lab_gpu)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq_3, lab_gpu)
        let K = lab_mm(H, Wk_3, lab_gpu)
        let Vv = lab_mm(H, Wv_3, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(H, lab_mm(C, Wo_3, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf3a, lab_gpu)), Wf3b, lab_gpu)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq_4, lab_gpu)
        let K = lab_mm(H, Wk_4, lab_gpu)
        let Vv = lab_mm(H, Wv_4, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(H, lab_mm(C, Wo_4, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf4a, lab_gpu)), Wf4b, lab_gpu)
        let H = addm(H, F)
        let Z = lab_mm(H, Wh, lab_gpu)
        let Pr = softmax(Z)
        # Underflow-защита (17.12 B14): при p=0 ln_d даёт c_mbig=-1e9
        # (asm/ni.asm L253) → loss раздувается на k·1e9/m. Замерено: win3
        # closs=61100 (2 позиции p=0 / nmask=32764), win4 closs=17.7M
        # (7 позиций / nmask=394 — окно почти весь pad); прогресс-лог печатал
        # loss_sum/wi (накопленное среднее) → «эскалация» 20404→4.4M→3.5M —
        # артефакт, веса ЗДОРОВЫ (val_loss=56 после тех же апдейтов).
        # Кламп p снизу: max(p,eps)=eps+relu(p-eps) — штраф на underflow-
        # позиции ограничен (~69), градиент там нулевой (relu гасит), на
        # нормальных позициях CE-градиент стандартный. Аналог ag_mce_dp
        # max(p,1e-30) (doc/ru_v02.md §«Численная защита», инцидент 1/p=Inf).
        let eps_mce = mat(1, 1, 1e-30)
        let Pr_c = addm(relu(subm(Pr, eps_mce)), eps_mce)
        let closs = masked_crossentropy(Pr_c, Y, M)
        backward(closs, ones(1, 1))
        let loss_sum = loss_sum + at(closs, 0, 0)
        let GWe = grad_of(We)
        let GPp = grad_of(Pp)
        let GWq_1 = grad_of(Wq_1)
        let GWq_2 = grad_of(Wq_2)
        let GWq_3 = grad_of(Wq_3)
        let GWq_4 = grad_of(Wq_4)
        let GWk_1 = grad_of(Wk_1)
        let GWk_2 = grad_of(Wk_2)
        let GWk_3 = grad_of(Wk_3)
        let GWk_4 = grad_of(Wk_4)
        let GWv_1 = grad_of(Wv_1)
        let GWv_2 = grad_of(Wv_2)
        let GWv_3 = grad_of(Wv_3)
        let GWv_4 = grad_of(Wv_4)
        let GWo_1 = grad_of(Wo_1)
        let GWo_2 = grad_of(Wo_2)
        let GWo_3 = grad_of(Wo_3)
        let GWo_4 = grad_of(Wo_4)
        let GWf1a = grad_of(Wf1a)
        let GWf2a = grad_of(Wf2a)
        let GWf3a = grad_of(Wf3a)
        let GWf4a = grad_of(Wf4a)
        let GWf1b = grad_of(Wf1b)
        let GWf2b = grad_of(Wf2b)
        let GWf3b = grad_of(Wf3b)
        let GWf4b = grad_of(Wf4b)
        let GWh = grad_of(Wh)
        if slen(train_only) > 0
            if strfind(train_only, "We") < 0
                let GWe = scalem(GWe, 0)
            end
            if strfind(train_only, "Pp") < 0
                let GPp = scalem(GPp, 0)
            end
            if strfind(train_only, "Wq_1") < 0
                let GWq_1 = scalem(GWq_1, 0)
            end
            if strfind(train_only, "Wq_2") < 0
                let GWq_2 = scalem(GWq_2, 0)
            end
            if strfind(train_only, "Wq_3") < 0
                let GWq_3 = scalem(GWq_3, 0)
            end
            if strfind(train_only, "Wq_4") < 0
                let GWq_4 = scalem(GWq_4, 0)
            end
            if strfind(train_only, "Wk_1") < 0
                let GWk_1 = scalem(GWk_1, 0)
            end
            if strfind(train_only, "Wk_2") < 0
                let GWk_2 = scalem(GWk_2, 0)
            end
            if strfind(train_only, "Wk_3") < 0
                let GWk_3 = scalem(GWk_3, 0)
            end
            if strfind(train_only, "Wk_4") < 0
                let GWk_4 = scalem(GWk_4, 0)
            end
            if strfind(train_only, "Wv_1") < 0
                let GWv_1 = scalem(GWv_1, 0)
            end
            if strfind(train_only, "Wv_2") < 0
                let GWv_2 = scalem(GWv_2, 0)
            end
            if strfind(train_only, "Wv_3") < 0
                let GWv_3 = scalem(GWv_3, 0)
            end
            if strfind(train_only, "Wv_4") < 0
                let GWv_4 = scalem(GWv_4, 0)
            end
            if strfind(train_only, "Wo_1") < 0
                let GWo_1 = scalem(GWo_1, 0)
            end
            if strfind(train_only, "Wo_2") < 0
                let GWo_2 = scalem(GWo_2, 0)
            end
            if strfind(train_only, "Wo_3") < 0
                let GWo_3 = scalem(GWo_3, 0)
            end
            if strfind(train_only, "Wo_4") < 0
                let GWo_4 = scalem(GWo_4, 0)
            end
            if strfind(train_only, "Wf1a") < 0
                let GWf1a = scalem(GWf1a, 0)
            end
            if strfind(train_only, "Wf2a") < 0
                let GWf2a = scalem(GWf2a, 0)
            end
            if strfind(train_only, "Wf3a") < 0
                let GWf3a = scalem(GWf3a, 0)
            end
            if strfind(train_only, "Wf4a") < 0
                let GWf4a = scalem(GWf4a, 0)
            end
            if strfind(train_only, "Wf1b") < 0
                let GWf1b = scalem(GWf1b, 0)
            end
            if strfind(train_only, "Wf2b") < 0
                let GWf2b = scalem(GWf2b, 0)
            end
            if strfind(train_only, "Wf3b") < 0
                let GWf3b = scalem(GWf3b, 0)
            end
            if strfind(train_only, "Wf4b") < 0
                let GWf4b = scalem(GWf4b, 0)
            end
            if strfind(train_only, "Wh") < 0
                let GWh = scalem(GWh, 0)
            end
        end
        let ti = 0
        while ti < W
            let pred = argmaxrow(Pr, ti)
            let nx = st + ti + 1
            if nx >= ntext
                let nx = ntext - 1
            end
            let rawn = at(ids, nx, 0) - bpe_offset
            if rawn != pad_id
                let want = at(cmap, at(ids, nx, 0), 0)
                if pred == want
                    let correct_sum = correct_sum + 1
                end
                let total_sum = total_sum + 1
            end
            let ti = ti + 1
        end
        let g2 = 0
        let g2 = g2 + at(sum(sum(mulm(GWe, GWe), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GPp, GPp), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWq_1, GWq_1), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWq_2, GWq_2), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWq_3, GWq_3), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWq_4, GWq_4), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWk_1, GWk_1), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWk_2, GWk_2), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWk_3, GWk_3), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWk_4, GWk_4), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWv_1, GWv_1), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWv_2, GWv_2), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWv_3, GWv_3), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWv_4, GWv_4), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWo_1, GWo_1), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWo_2, GWo_2), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWo_3, GWo_3), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWo_4, GWo_4), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf1a, GWf1a), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf2a, GWf2a), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf3a, GWf3a), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf4a, GWf4a), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf1b, GWf1b), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf2b, GWf2b), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf3b, GWf3b), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWf4b, GWf4b), 1), 0), 0, 0)
        let g2 = g2 + at(sum(sum(mulm(GWh, GWh), 1), 0), 0, 0)
        let gn = sqrt(g2)
        let gscale = 1
        if gn > clip
            let gscale = clip / gn
        end
        let VWe = addm(scalem(VWe, momentum), scalem(GWe, eta * gscale))
        let We = subm(We, VWe)
        let VPp = addm(scalem(VPp, momentum), scalem(GPp, eta * gscale))
        let Pp = subm(Pp, VPp)
        let VWq_1 = addm(scalem(VWq_1, momentum), scalem(GWq_1, eta * gscale))
        let Wq_1 = subm(Wq_1, VWq_1)
        let VWq_2 = addm(scalem(VWq_2, momentum), scalem(GWq_2, eta * gscale))
        let Wq_2 = subm(Wq_2, VWq_2)
        let VWq_3 = addm(scalem(VWq_3, momentum), scalem(GWq_3, eta * gscale))
        let Wq_3 = subm(Wq_3, VWq_3)
        let VWq_4 = addm(scalem(VWq_4, momentum), scalem(GWq_4, eta * gscale))
        let Wq_4 = subm(Wq_4, VWq_4)
        let VWk_1 = addm(scalem(VWk_1, momentum), scalem(GWk_1, eta * gscale))
        let Wk_1 = subm(Wk_1, VWk_1)
        let VWk_2 = addm(scalem(VWk_2, momentum), scalem(GWk_2, eta * gscale))
        let Wk_2 = subm(Wk_2, VWk_2)
        let VWk_3 = addm(scalem(VWk_3, momentum), scalem(GWk_3, eta * gscale))
        let Wk_3 = subm(Wk_3, VWk_3)
        let VWk_4 = addm(scalem(VWk_4, momentum), scalem(GWk_4, eta * gscale))
        let Wk_4 = subm(Wk_4, VWk_4)
        let VWv_1 = addm(scalem(VWv_1, momentum), scalem(GWv_1, eta * gscale))
        let Wv_1 = subm(Wv_1, VWv_1)
        let VWv_2 = addm(scalem(VWv_2, momentum), scalem(GWv_2, eta * gscale))
        let Wv_2 = subm(Wv_2, VWv_2)
        let VWv_3 = addm(scalem(VWv_3, momentum), scalem(GWv_3, eta * gscale))
        let Wv_3 = subm(Wv_3, VWv_3)
        let VWv_4 = addm(scalem(VWv_4, momentum), scalem(GWv_4, eta * gscale))
        let Wv_4 = subm(Wv_4, VWv_4)
        let VWo_1 = addm(scalem(VWo_1, momentum), scalem(GWo_1, eta * gscale))
        let Wo_1 = subm(Wo_1, VWo_1)
        let VWo_2 = addm(scalem(VWo_2, momentum), scalem(GWo_2, eta * gscale))
        let Wo_2 = subm(Wo_2, VWo_2)
        let VWo_3 = addm(scalem(VWo_3, momentum), scalem(GWo_3, eta * gscale))
        let Wo_3 = subm(Wo_3, VWo_3)
        let VWo_4 = addm(scalem(VWo_4, momentum), scalem(GWo_4, eta * gscale))
        let Wo_4 = subm(Wo_4, VWo_4)
        let VWf1a = addm(scalem(VWf1a, momentum), scalem(GWf1a, eta * gscale))
        let Wf1a = subm(Wf1a, VWf1a)
        let VWf2a = addm(scalem(VWf2a, momentum), scalem(GWf2a, eta * gscale))
        let Wf2a = subm(Wf2a, VWf2a)
        let VWf3a = addm(scalem(VWf3a, momentum), scalem(GWf3a, eta * gscale))
        let Wf3a = subm(Wf3a, VWf3a)
        let VWf4a = addm(scalem(VWf4a, momentum), scalem(GWf4a, eta * gscale))
        let Wf4a = subm(Wf4a, VWf4a)
        let VWf1b = addm(scalem(VWf1b, momentum), scalem(GWf1b, eta * gscale))
        let Wf1b = subm(Wf1b, VWf1b)
        let VWf2b = addm(scalem(VWf2b, momentum), scalem(GWf2b, eta * gscale))
        let Wf2b = subm(Wf2b, VWf2b)
        let VWf3b = addm(scalem(VWf3b, momentum), scalem(GWf3b, eta * gscale))
        let Wf3b = subm(Wf3b, VWf3b)
        let VWf4b = addm(scalem(VWf4b, momentum), scalem(GWf4b, eta * gscale))
        let Wf4b = subm(Wf4b, VWf4b)
        let VWh = addm(scalem(VWh, momentum), scalem(GWh, eta * gscale))
        let Wh = subm(Wh, VWh)
        let wi = wi + 1
        if wi % lg == 0
            # win_loss — лосс ТЕКУЩЕГО окна (честная метрика); avg —
            # накопленное среднее (раньше печатался только avg — «эскалация»
            # 17.12 была его артефактом поверх underflow-штрафов).
            print "V4 progress epoch=", t, " win=", wi, "/", nwin, " win_loss=", at(closs, 0, 0), " avg=", loss_sum / wi, " elapsed=", time() - t0
        end
    end
    tape_stop()
    let v_loss_sum = 0
    let v_correct_sum = 0
    let v_total_sum = 0
    let vwi = 0
    while vwi < nvalwin
        let st = vwi * W
        gc()
        let X = zeros(W, V)
        let Y = zeros(W, V)
        let M = zeros(W, 1)
        let ti = 0
        while ti < W
            let vc = at(cmap, at(ids_val, st + ti, 0), 0)
            let X = setat(X, ti, vc, 1)
            let nx = st + ti + 1
            if nx >= nval
                let nx = nval - 1
            end
            let rawn = at(ids_val, nx, 0) - bpe_offset
            if rawn != pad_id
                let nc = at(cmap, at(ids_val, nx, 0), 0)
                let Y = setat(Y, ti, nc, 1)
                let M = setat(M, ti, 0, 1)
            end
            let ti = ti + 1
        end
        let E = lab_mm(X, We, lab_gpu)
        if strfind(pp_mode, "add") >= 0
            let Pc = rowslice(Pp, 0, W)
            let E = addm(E, Pc)
        end
        let Q = lab_mm(E, Wq_1, lab_gpu)
        let K = lab_mm(E, Wk_1, lab_gpu)
        let Vv = lab_mm(E, Wv_1, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(E, lab_mm(C, Wo_1, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf1a, lab_gpu)), Wf1b, lab_gpu)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq_2, lab_gpu)
        let K = lab_mm(H, Wk_2, lab_gpu)
        let Vv = lab_mm(H, Wv_2, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(H, lab_mm(C, Wo_2, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf2a, lab_gpu)), Wf2b, lab_gpu)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq_3, lab_gpu)
        let K = lab_mm(H, Wk_3, lab_gpu)
        let Vv = lab_mm(H, Wv_3, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(H, lab_mm(C, Wo_3, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf3a, lab_gpu)), Wf3b, lab_gpu)
        let H = addm(H, F)
        let Q = lab_mm(H, Wq_4, lab_gpu)
        let K = lab_mm(H, Wk_4, lab_gpu)
        let Vv = lab_mm(H, Wv_4, lab_gpu)
        let Qr = addm(mulm(Q, CosW), mulm(lab_mm(Q, Perm, lab_gpu), SinW))
        let Kr = addm(mulm(K, CosW), mulm(lab_mm(K, Perm, lab_gpu), SinW))
        let C = attn_causal_tiled(Qr, Kr, Vv, sc)
        let H = addm(H, lab_mm(C, Wo_4, lab_gpu))
        let F = lab_mm(relu(lab_mm(H, Wf4a, lab_gpu)), Wf4b, lab_gpu)
        let H = addm(H, F)
        let Z = lab_mm(H, Wh, lab_gpu)
        let Pr = softmax(Z)
        # Underflow-защита val-лосса — та же, что в train-пути (см. выше).
        let eps_mce = mat(1, 1, 1e-30)
        let Pr_c = addm(relu(subm(Pr, eps_mce)), eps_mce)
        let closs = masked_crossentropy(Pr_c, Y, M)
        let v_loss_sum = v_loss_sum + at(closs, 0, 0)
        let ti = 0
        while ti < W
            let pred = argmaxrow(Pr, ti)
            let nx = st + ti + 1
            if nx >= nval
                let nx = nval - 1
            end
            let rawn = at(ids_val, nx, 0) - bpe_offset
            if rawn != pad_id
                let want = at(cmap, at(ids_val, nx, 0), 0)
                if pred == want
                    let v_correct_sum = v_correct_sum + 1
                end
                let v_total_sum = v_total_sum + 1
            end
            let ti = ti + 1
        end
        let vwi = vwi + 1
    end
    let loss_v = loss_sum / nwin
    let acc = correct_sum / total_sum
    let val_loss = v_loss_sum / nvalwin
    let val_acc = v_correct_sum / v_total_sum
    print "V4 epoch=", t + 1, " loss=", loss_v, " val_loss=", val_loss, " acc=", acc, " val_acc=", val_acc, " ppl=", exp(val_loss), " elapsed=", time() - t0
    if save_every > 0
        if floor((t + 1) / save_every) * save_every == t + 1
            let cdir = strcat(out_dir, strcat("/epoch_", itos(t + 1)))
            exec(strcat("mkdir -p ", cdir))
            let tmp = strcat(cdir, "/We.nrw.tmp")
            save(We, tmp)
            let dst = strcat(cdir, "/We.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Pp.nrw.tmp")
            save(Pp, tmp)
            let dst = strcat(cdir, "/Pp.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wq_1.nrw.tmp")
            save(Wq_1, tmp)
            let dst = strcat(cdir, "/Wq_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wq_2.nrw.tmp")
            save(Wq_2, tmp)
            let dst = strcat(cdir, "/Wq_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wq_3.nrw.tmp")
            save(Wq_3, tmp)
            let dst = strcat(cdir, "/Wq_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wq_4.nrw.tmp")
            save(Wq_4, tmp)
            let dst = strcat(cdir, "/Wq_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wk_1.nrw.tmp")
            save(Wk_1, tmp)
            let dst = strcat(cdir, "/Wk_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wk_2.nrw.tmp")
            save(Wk_2, tmp)
            let dst = strcat(cdir, "/Wk_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wk_3.nrw.tmp")
            save(Wk_3, tmp)
            let dst = strcat(cdir, "/Wk_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wk_4.nrw.tmp")
            save(Wk_4, tmp)
            let dst = strcat(cdir, "/Wk_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wv_1.nrw.tmp")
            save(Wv_1, tmp)
            let dst = strcat(cdir, "/Wv_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wv_2.nrw.tmp")
            save(Wv_2, tmp)
            let dst = strcat(cdir, "/Wv_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wv_3.nrw.tmp")
            save(Wv_3, tmp)
            let dst = strcat(cdir, "/Wv_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wv_4.nrw.tmp")
            save(Wv_4, tmp)
            let dst = strcat(cdir, "/Wv_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wo_1.nrw.tmp")
            save(Wo_1, tmp)
            let dst = strcat(cdir, "/Wo_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wo_2.nrw.tmp")
            save(Wo_2, tmp)
            let dst = strcat(cdir, "/Wo_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wo_3.nrw.tmp")
            save(Wo_3, tmp)
            let dst = strcat(cdir, "/Wo_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wo_4.nrw.tmp")
            save(Wo_4, tmp)
            let dst = strcat(cdir, "/Wo_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf1a.nrw.tmp")
            save(Wf1a, tmp)
            let dst = strcat(cdir, "/Wf1a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf2a.nrw.tmp")
            save(Wf2a, tmp)
            let dst = strcat(cdir, "/Wf2a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf3a.nrw.tmp")
            save(Wf3a, tmp)
            let dst = strcat(cdir, "/Wf3a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf4a.nrw.tmp")
            save(Wf4a, tmp)
            let dst = strcat(cdir, "/Wf4a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf1b.nrw.tmp")
            save(Wf1b, tmp)
            let dst = strcat(cdir, "/Wf1b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf2b.nrw.tmp")
            save(Wf2b, tmp)
            let dst = strcat(cdir, "/Wf2b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf3b.nrw.tmp")
            save(Wf3b, tmp)
            let dst = strcat(cdir, "/Wf3b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wf4b.nrw.tmp")
            save(Wf4b, tmp)
            let dst = strcat(cdir, "/Wf4b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/Wh.nrw.tmp")
            save(Wh, tmp)
            let dst = strcat(cdir, "/Wh.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWe.nrw.tmp")
            save(VWe, tmp)
            let dst = strcat(cdir, "/VWe.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VPp.nrw.tmp")
            save(VPp, tmp)
            let dst = strcat(cdir, "/VPp.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWq_1.nrw.tmp")
            save(VWq_1, tmp)
            let dst = strcat(cdir, "/VWq_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWq_2.nrw.tmp")
            save(VWq_2, tmp)
            let dst = strcat(cdir, "/VWq_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWq_3.nrw.tmp")
            save(VWq_3, tmp)
            let dst = strcat(cdir, "/VWq_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWq_4.nrw.tmp")
            save(VWq_4, tmp)
            let dst = strcat(cdir, "/VWq_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWk_1.nrw.tmp")
            save(VWk_1, tmp)
            let dst = strcat(cdir, "/VWk_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWk_2.nrw.tmp")
            save(VWk_2, tmp)
            let dst = strcat(cdir, "/VWk_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWk_3.nrw.tmp")
            save(VWk_3, tmp)
            let dst = strcat(cdir, "/VWk_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWk_4.nrw.tmp")
            save(VWk_4, tmp)
            let dst = strcat(cdir, "/VWk_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWv_1.nrw.tmp")
            save(VWv_1, tmp)
            let dst = strcat(cdir, "/VWv_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWv_2.nrw.tmp")
            save(VWv_2, tmp)
            let dst = strcat(cdir, "/VWv_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWv_3.nrw.tmp")
            save(VWv_3, tmp)
            let dst = strcat(cdir, "/VWv_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWv_4.nrw.tmp")
            save(VWv_4, tmp)
            let dst = strcat(cdir, "/VWv_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWo_1.nrw.tmp")
            save(VWo_1, tmp)
            let dst = strcat(cdir, "/VWo_1.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWo_2.nrw.tmp")
            save(VWo_2, tmp)
            let dst = strcat(cdir, "/VWo_2.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWo_3.nrw.tmp")
            save(VWo_3, tmp)
            let dst = strcat(cdir, "/VWo_3.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWo_4.nrw.tmp")
            save(VWo_4, tmp)
            let dst = strcat(cdir, "/VWo_4.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf1a.nrw.tmp")
            save(VWf1a, tmp)
            let dst = strcat(cdir, "/VWf1a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf2a.nrw.tmp")
            save(VWf2a, tmp)
            let dst = strcat(cdir, "/VWf2a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf3a.nrw.tmp")
            save(VWf3a, tmp)
            let dst = strcat(cdir, "/VWf3a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf4a.nrw.tmp")
            save(VWf4a, tmp)
            let dst = strcat(cdir, "/VWf4a.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf1b.nrw.tmp")
            save(VWf1b, tmp)
            let dst = strcat(cdir, "/VWf1b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf2b.nrw.tmp")
            save(VWf2b, tmp)
            let dst = strcat(cdir, "/VWf2b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf3b.nrw.tmp")
            save(VWf3b, tmp)
            let dst = strcat(cdir, "/VWf3b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWf4b.nrw.tmp")
            save(VWf4b, tmp)
            let dst = strcat(cdir, "/VWf4b.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let tmp = strcat(cdir, "/VWh.nrw.tmp")
            save(VWh, tmp)
            let dst = strcat(cdir, "/VWh.nrw")
            exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
            let vt = strcat(cdir, "/vocab.txt.tmp")
            write_text(vt, vocab)
            let vd = strcat(cdir, "/vocab.txt")
            exec(strcat("mv ", strcat(strcat(vt, " "), vd)))
            let mt = strcat(cdir, "/meta.txt.tmp")
            let cmeta = "name=neiromantik-1\narch=4block-ffn\ntok=bpe-ids\n"
            let cmeta = strcat(cmeta, "epoch=")
            let cmeta = strcat(cmeta, itos(t + 1))
            let cmeta = strcat(cmeta, "\n")
            write_text(mt, cmeta)
            let md = strcat(cdir, "/meta.txt")
            exec(strcat("mv ", strcat(strcat(mt, " "), md)))
            print "V4 checkpoint -> ", cdir
        end
    end
    if val_loss < best
        let best = val_loss
        let best_epoch = t + 1
        let bWe = We
        let bPp = Pp
        let bWq_1 = Wq_1
        let bWq_2 = Wq_2
        let bWq_3 = Wq_3
        let bWq_4 = Wq_4
        let bWk_1 = Wk_1
        let bWk_2 = Wk_2
        let bWk_3 = Wk_3
        let bWk_4 = Wk_4
        let bWv_1 = Wv_1
        let bWv_2 = Wv_2
        let bWv_3 = Wv_3
        let bWv_4 = Wv_4
        let bWo_1 = Wo_1
        let bWo_2 = Wo_2
        let bWo_3 = Wo_3
        let bWo_4 = Wo_4
        let bWf1a = Wf1a
        let bWf2a = Wf2a
        let bWf3a = Wf3a
        let bWf4a = Wf4a
        let bWf1b = Wf1b
        let bWf2b = Wf2b
        let bWf3b = Wf3b
        let bWf4b = Wf4b
        let bWh = Wh
        let bVWe = VWe
        let bVPp = VPp
        let bVWq_1 = VWq_1
        let bVWq_2 = VWq_2
        let bVWq_3 = VWq_3
        let bVWq_4 = VWq_4
        let bVWk_1 = VWk_1
        let bVWk_2 = VWk_2
        let bVWk_3 = VWk_3
        let bVWk_4 = VWk_4
        let bVWv_1 = VWv_1
        let bVWv_2 = VWv_2
        let bVWv_3 = VWv_3
        let bVWv_4 = VWv_4
        let bVWo_1 = VWo_1
        let bVWo_2 = VWo_2
        let bVWo_3 = VWo_3
        let bVWo_4 = VWo_4
        let bVWf1a = VWf1a
        let bVWf2a = VWf2a
        let bVWf3a = VWf3a
        let bVWf4a = VWf4a
        let bVWf1b = VWf1b
        let bVWf2b = VWf2b
        let bVWf3b = VWf3b
        let bVWf4b = VWf4b
        let bVWh = VWh
        let bdir = strcat(out_dir, "/best")
        exec(strcat("mkdir -p ", bdir))
        let btmp = strcat(bdir, "/We.nrw.tmp")
        save(bWe, btmp)
        let bdst = strcat(bdir, "/We.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Pp.nrw.tmp")
        save(bPp, btmp)
        let bdst = strcat(bdir, "/Pp.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wq_1.nrw.tmp")
        save(bWq_1, btmp)
        let bdst = strcat(bdir, "/Wq_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wq_2.nrw.tmp")
        save(bWq_2, btmp)
        let bdst = strcat(bdir, "/Wq_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wq_3.nrw.tmp")
        save(bWq_3, btmp)
        let bdst = strcat(bdir, "/Wq_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wq_4.nrw.tmp")
        save(bWq_4, btmp)
        let bdst = strcat(bdir, "/Wq_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wk_1.nrw.tmp")
        save(bWk_1, btmp)
        let bdst = strcat(bdir, "/Wk_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wk_2.nrw.tmp")
        save(bWk_2, btmp)
        let bdst = strcat(bdir, "/Wk_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wk_3.nrw.tmp")
        save(bWk_3, btmp)
        let bdst = strcat(bdir, "/Wk_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wk_4.nrw.tmp")
        save(bWk_4, btmp)
        let bdst = strcat(bdir, "/Wk_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wv_1.nrw.tmp")
        save(bWv_1, btmp)
        let bdst = strcat(bdir, "/Wv_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wv_2.nrw.tmp")
        save(bWv_2, btmp)
        let bdst = strcat(bdir, "/Wv_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wv_3.nrw.tmp")
        save(bWv_3, btmp)
        let bdst = strcat(bdir, "/Wv_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wv_4.nrw.tmp")
        save(bWv_4, btmp)
        let bdst = strcat(bdir, "/Wv_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wo_1.nrw.tmp")
        save(bWo_1, btmp)
        let bdst = strcat(bdir, "/Wo_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wo_2.nrw.tmp")
        save(bWo_2, btmp)
        let bdst = strcat(bdir, "/Wo_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wo_3.nrw.tmp")
        save(bWo_3, btmp)
        let bdst = strcat(bdir, "/Wo_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wo_4.nrw.tmp")
        save(bWo_4, btmp)
        let bdst = strcat(bdir, "/Wo_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf1a.nrw.tmp")
        save(bWf1a, btmp)
        let bdst = strcat(bdir, "/Wf1a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf2a.nrw.tmp")
        save(bWf2a, btmp)
        let bdst = strcat(bdir, "/Wf2a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf3a.nrw.tmp")
        save(bWf3a, btmp)
        let bdst = strcat(bdir, "/Wf3a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf4a.nrw.tmp")
        save(bWf4a, btmp)
        let bdst = strcat(bdir, "/Wf4a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf1b.nrw.tmp")
        save(bWf1b, btmp)
        let bdst = strcat(bdir, "/Wf1b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf2b.nrw.tmp")
        save(bWf2b, btmp)
        let bdst = strcat(bdir, "/Wf2b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf3b.nrw.tmp")
        save(bWf3b, btmp)
        let bdst = strcat(bdir, "/Wf3b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wf4b.nrw.tmp")
        save(bWf4b, btmp)
        let bdst = strcat(bdir, "/Wf4b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/Wh.nrw.tmp")
        save(bWh, btmp)
        let bdst = strcat(bdir, "/Wh.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWe.nrw.tmp")
        save(bVWe, btmp)
        let bdst = strcat(bdir, "/VWe.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VPp.nrw.tmp")
        save(bVPp, btmp)
        let bdst = strcat(bdir, "/VPp.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWq_1.nrw.tmp")
        save(bVWq_1, btmp)
        let bdst = strcat(bdir, "/VWq_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWq_2.nrw.tmp")
        save(bVWq_2, btmp)
        let bdst = strcat(bdir, "/VWq_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWq_3.nrw.tmp")
        save(bVWq_3, btmp)
        let bdst = strcat(bdir, "/VWq_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWq_4.nrw.tmp")
        save(bVWq_4, btmp)
        let bdst = strcat(bdir, "/VWq_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWk_1.nrw.tmp")
        save(bVWk_1, btmp)
        let bdst = strcat(bdir, "/VWk_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWk_2.nrw.tmp")
        save(bVWk_2, btmp)
        let bdst = strcat(bdir, "/VWk_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWk_3.nrw.tmp")
        save(bVWk_3, btmp)
        let bdst = strcat(bdir, "/VWk_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWk_4.nrw.tmp")
        save(bVWk_4, btmp)
        let bdst = strcat(bdir, "/VWk_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWv_1.nrw.tmp")
        save(bVWv_1, btmp)
        let bdst = strcat(bdir, "/VWv_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWv_2.nrw.tmp")
        save(bVWv_2, btmp)
        let bdst = strcat(bdir, "/VWv_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWv_3.nrw.tmp")
        save(bVWv_3, btmp)
        let bdst = strcat(bdir, "/VWv_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWv_4.nrw.tmp")
        save(bVWv_4, btmp)
        let bdst = strcat(bdir, "/VWv_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWo_1.nrw.tmp")
        save(bVWo_1, btmp)
        let bdst = strcat(bdir, "/VWo_1.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWo_2.nrw.tmp")
        save(bVWo_2, btmp)
        let bdst = strcat(bdir, "/VWo_2.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWo_3.nrw.tmp")
        save(bVWo_3, btmp)
        let bdst = strcat(bdir, "/VWo_3.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWo_4.nrw.tmp")
        save(bVWo_4, btmp)
        let bdst = strcat(bdir, "/VWo_4.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf1a.nrw.tmp")
        save(bVWf1a, btmp)
        let bdst = strcat(bdir, "/VWf1a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf2a.nrw.tmp")
        save(bVWf2a, btmp)
        let bdst = strcat(bdir, "/VWf2a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf3a.nrw.tmp")
        save(bVWf3a, btmp)
        let bdst = strcat(bdir, "/VWf3a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf4a.nrw.tmp")
        save(bVWf4a, btmp)
        let bdst = strcat(bdir, "/VWf4a.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf1b.nrw.tmp")
        save(bVWf1b, btmp)
        let bdst = strcat(bdir, "/VWf1b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf2b.nrw.tmp")
        save(bVWf2b, btmp)
        let bdst = strcat(bdir, "/VWf2b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf3b.nrw.tmp")
        save(bVWf3b, btmp)
        let bdst = strcat(bdir, "/VWf3b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWf4b.nrw.tmp")
        save(bVWf4b, btmp)
        let bdst = strcat(bdir, "/VWf4b.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let btmp = strcat(bdir, "/VWh.nrw.tmp")
        save(bVWh, btmp)
        let bdst = strcat(bdir, "/VWh.nrw")
        exec(strcat("mv ", strcat(strcat(btmp, " "), bdst)))
        let bmeta = "name=neiromantik-1\narch=4block-ffn\ntok=bpe-ids\n"
        let bmeta = strcat(bmeta, "\nbest_epoch=")
        let bmeta = strcat(bmeta, itos(t + 1))
        let bmeta = strcat(bmeta, "\nepoch=")
        let bmeta = strcat(bmeta, itos(t + 1))
        let bmeta = strcat(bmeta, "\nval_loss=")
        let bmeta = strcat(bmeta, tostr(val_loss))
        let bmeta = strcat(bmeta, "\npick=best\n")
        let bvt = strcat(bdir, "/vocab.txt.tmp")
        write_text(bvt, vocab)
        let bvd = strcat(bdir, "/vocab.txt")
        exec(strcat("mv ", strcat(strcat(bvt, " "), bvd)))
        let bmt = strcat(bdir, "/meta.txt.tmp")
        write_text(bmt, bmeta)
        let bmd = strcat(bdir, "/meta.txt")
        exec(strcat("mv ", strcat(strcat(bmt, " "), bmd)))
        print "V4 best -> ", bdir, " epoch=", t + 1, " val_loss=", val_loss
    end
    let t = t + 1
end

if streq(pick, "last") == 1
    let best = val_loss
    let best_epoch = epochs
    let bWe = We
    let bPp = Pp
    let bWq_1 = Wq_1
    let bWq_2 = Wq_2
    let bWq_3 = Wq_3
    let bWq_4 = Wq_4
    let bWk_1 = Wk_1
    let bWk_2 = Wk_2
    let bWk_3 = Wk_3
    let bWk_4 = Wk_4
    let bWv_1 = Wv_1
    let bWv_2 = Wv_2
    let bWv_3 = Wv_3
    let bWv_4 = Wv_4
    let bWo_1 = Wo_1
    let bWo_2 = Wo_2
    let bWo_3 = Wo_3
    let bWo_4 = Wo_4
    let bWf1a = Wf1a
    let bWf2a = Wf2a
    let bWf3a = Wf3a
    let bWf4a = Wf4a
    let bWf1b = Wf1b
    let bWf2b = Wf2b
    let bWf3b = Wf3b
    let bWf4b = Wf4b
    let bWh = Wh
    let bVWe = VWe
    let bVPp = VPp
    let bVWq_1 = VWq_1
    let bVWq_2 = VWq_2
    let bVWq_3 = VWq_3
    let bVWq_4 = VWq_4
    let bVWk_1 = VWk_1
    let bVWk_2 = VWk_2
    let bVWk_3 = VWk_3
    let bVWk_4 = VWk_4
    let bVWv_1 = VWv_1
    let bVWv_2 = VWv_2
    let bVWv_3 = VWv_3
    let bVWv_4 = VWv_4
    let bVWo_1 = VWo_1
    let bVWo_2 = VWo_2
    let bVWo_3 = VWo_3
    let bVWo_4 = VWo_4
    let bVWf1a = VWf1a
    let bVWf2a = VWf2a
    let bVWf3a = VWf3a
    let bVWf4a = VWf4a
    let bVWf1b = VWf1b
    let bVWf2b = VWf2b
    let bVWf3b = VWf3b
    let bVWf4b = VWf4b
    let bVWh = VWh
end
print "RESULT v4 loss=", loss_v, " val_loss=", best, " ppl=", exp(best), " epoch=", best_epoch, " elapsed=", time() - t0, " wins=", nwin, " val_wins=", nvalwin
let bdir = strcat(out_dir, "/best")
exec(strcat("mkdir -p ", bdir))
let tmp = strcat(bdir, "/We.nrw.tmp")
save(bWe, tmp)
let dst = strcat(bdir, "/We.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Pp.nrw.tmp")
save(bPp, tmp)
let dst = strcat(bdir, "/Pp.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wq_1.nrw.tmp")
save(bWq_1, tmp)
let dst = strcat(bdir, "/Wq_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wq_2.nrw.tmp")
save(bWq_2, tmp)
let dst = strcat(bdir, "/Wq_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wq_3.nrw.tmp")
save(bWq_3, tmp)
let dst = strcat(bdir, "/Wq_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wq_4.nrw.tmp")
save(bWq_4, tmp)
let dst = strcat(bdir, "/Wq_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wk_1.nrw.tmp")
save(bWk_1, tmp)
let dst = strcat(bdir, "/Wk_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wk_2.nrw.tmp")
save(bWk_2, tmp)
let dst = strcat(bdir, "/Wk_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wk_3.nrw.tmp")
save(bWk_3, tmp)
let dst = strcat(bdir, "/Wk_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wk_4.nrw.tmp")
save(bWk_4, tmp)
let dst = strcat(bdir, "/Wk_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wv_1.nrw.tmp")
save(bWv_1, tmp)
let dst = strcat(bdir, "/Wv_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wv_2.nrw.tmp")
save(bWv_2, tmp)
let dst = strcat(bdir, "/Wv_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wv_3.nrw.tmp")
save(bWv_3, tmp)
let dst = strcat(bdir, "/Wv_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wv_4.nrw.tmp")
save(bWv_4, tmp)
let dst = strcat(bdir, "/Wv_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wo_1.nrw.tmp")
save(bWo_1, tmp)
let dst = strcat(bdir, "/Wo_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wo_2.nrw.tmp")
save(bWo_2, tmp)
let dst = strcat(bdir, "/Wo_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wo_3.nrw.tmp")
save(bWo_3, tmp)
let dst = strcat(bdir, "/Wo_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wo_4.nrw.tmp")
save(bWo_4, tmp)
let dst = strcat(bdir, "/Wo_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf1a.nrw.tmp")
save(bWf1a, tmp)
let dst = strcat(bdir, "/Wf1a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf2a.nrw.tmp")
save(bWf2a, tmp)
let dst = strcat(bdir, "/Wf2a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf3a.nrw.tmp")
save(bWf3a, tmp)
let dst = strcat(bdir, "/Wf3a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf4a.nrw.tmp")
save(bWf4a, tmp)
let dst = strcat(bdir, "/Wf4a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf1b.nrw.tmp")
save(bWf1b, tmp)
let dst = strcat(bdir, "/Wf1b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf2b.nrw.tmp")
save(bWf2b, tmp)
let dst = strcat(bdir, "/Wf2b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf3b.nrw.tmp")
save(bWf3b, tmp)
let dst = strcat(bdir, "/Wf3b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wf4b.nrw.tmp")
save(bWf4b, tmp)
let dst = strcat(bdir, "/Wf4b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/Wh.nrw.tmp")
save(bWh, tmp)
let dst = strcat(bdir, "/Wh.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWe.nrw.tmp")
save(bVWe, tmp)
let dst = strcat(bdir, "/VWe.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VPp.nrw.tmp")
save(bVPp, tmp)
let dst = strcat(bdir, "/VPp.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWq_1.nrw.tmp")
save(bVWq_1, tmp)
let dst = strcat(bdir, "/VWq_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWq_2.nrw.tmp")
save(bVWq_2, tmp)
let dst = strcat(bdir, "/VWq_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWq_3.nrw.tmp")
save(bVWq_3, tmp)
let dst = strcat(bdir, "/VWq_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWq_4.nrw.tmp")
save(bVWq_4, tmp)
let dst = strcat(bdir, "/VWq_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWk_1.nrw.tmp")
save(bVWk_1, tmp)
let dst = strcat(bdir, "/VWk_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWk_2.nrw.tmp")
save(bVWk_2, tmp)
let dst = strcat(bdir, "/VWk_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWk_3.nrw.tmp")
save(bVWk_3, tmp)
let dst = strcat(bdir, "/VWk_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWk_4.nrw.tmp")
save(bVWk_4, tmp)
let dst = strcat(bdir, "/VWk_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWv_1.nrw.tmp")
save(bVWv_1, tmp)
let dst = strcat(bdir, "/VWv_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWv_2.nrw.tmp")
save(bVWv_2, tmp)
let dst = strcat(bdir, "/VWv_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWv_3.nrw.tmp")
save(bVWv_3, tmp)
let dst = strcat(bdir, "/VWv_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWv_4.nrw.tmp")
save(bVWv_4, tmp)
let dst = strcat(bdir, "/VWv_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWo_1.nrw.tmp")
save(bVWo_1, tmp)
let dst = strcat(bdir, "/VWo_1.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWo_2.nrw.tmp")
save(bVWo_2, tmp)
let dst = strcat(bdir, "/VWo_2.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWo_3.nrw.tmp")
save(bVWo_3, tmp)
let dst = strcat(bdir, "/VWo_3.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWo_4.nrw.tmp")
save(bVWo_4, tmp)
let dst = strcat(bdir, "/VWo_4.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf1a.nrw.tmp")
save(bVWf1a, tmp)
let dst = strcat(bdir, "/VWf1a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf2a.nrw.tmp")
save(bVWf2a, tmp)
let dst = strcat(bdir, "/VWf2a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf3a.nrw.tmp")
save(bVWf3a, tmp)
let dst = strcat(bdir, "/VWf3a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf4a.nrw.tmp")
save(bVWf4a, tmp)
let dst = strcat(bdir, "/VWf4a.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf1b.nrw.tmp")
save(bVWf1b, tmp)
let dst = strcat(bdir, "/VWf1b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf2b.nrw.tmp")
save(bVWf2b, tmp)
let dst = strcat(bdir, "/VWf2b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf3b.nrw.tmp")
save(bVWf3b, tmp)
let dst = strcat(bdir, "/VWf3b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWf4b.nrw.tmp")
save(bVWf4b, tmp)
let dst = strcat(bdir, "/VWf4b.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let tmp = strcat(bdir, "/VWh.nrw.tmp")
save(bVWh, tmp)
let dst = strcat(bdir, "/VWh.nrw")
exec(strcat("mv ", strcat(strcat(tmp, " "), dst)))
let meta = "name=neiromantik-1\narch=4block-ffn\ntok=bpe-ids\nbased_on=neiromantik-v0.2-ru\n"
let meta = strcat(meta, "\nW=")
let meta = strcat(meta, itos(W))
let meta = strcat(meta, "\nT_gen=")
let meta = strcat(meta, itos(rows(bPp)))
let meta = strcat(meta, "\nV=")
let meta = strcat(meta, itos(V))
let meta = strcat(meta, "\nD=")
let meta = strcat(meta, itos(D))
let meta = strcat(meta, "\nDff=")
let meta = strcat(meta, itos(Dff))
let meta = strcat(meta, "\nepochs=")
let meta = strcat(meta, itos(epochs))
let meta = strcat(meta, "\nbest_epoch=")
let meta = strcat(meta, itos(best_epoch))
let meta = strcat(meta, "\npick=")
let meta = strcat(meta, pick)
let meta = strcat(meta, "\nval_loss=")
let meta = strcat(meta, tostr(best))
let meta = strcat(meta, "\nppl=")
let meta = strcat(meta, tostr(exp(best)))
let meta = strcat(meta, "\neta=")
let meta = strcat(meta, tostr(eta0))
let meta = strcat(meta, "\neff_lr=")
let meta = strcat(meta, tostr(eta0 / (1 - momentum)))
let meta = strcat(meta, "\nlr_eff_env=")
let meta = strcat(meta, tostr(lr_eff))
let meta = strcat(meta, "\ntrain_only=")
let meta = strcat(meta, train_only)
let meta = strcat(meta, "\nresume=")
let meta = strcat(meta, itos(start_epoch))
let meta = strcat(meta, "\nmomentum=")
let meta = strcat(meta, tostr(momentum))
let meta = strcat(meta, "\ndecay=")
let meta = strcat(meta, tostr(decay))
let meta = strcat(meta, "\nseed=")
let meta = strcat(meta, itos(seed))
let meta = strcat(meta, "\ntrain_windows=")
let meta = strcat(meta, itos(nwin))
let meta = strcat(meta, "\nval_windows=")
let meta = strcat(meta, itos(nvalwin))
let meta = strcat(meta, "\nids=")
let meta = strcat(meta, ids_path)
let meta = strcat(meta, "\nload_dir=")
let meta = strcat(meta, load_dir)
let meta = strcat(meta, "\n")
let vt = strcat(bdir, "/vocab.txt.tmp")
write_text(vt, vocab)
let vd = strcat(bdir, "/vocab.txt")
exec(strcat("mv ", strcat(strcat(vt, " "), vd)))
let mt = strcat(bdir, "/meta.txt.tmp")
write_text(mt, meta)
let md = strcat(bdir, "/meta.txt")
exec(strcat("mv ", strcat(strcat(mt, " "), md)))
print "V4 saved -> ", bdir
