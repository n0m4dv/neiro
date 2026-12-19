# neiromantik: информация о модели (прогрессия, параметры, токены)
# Usage: ni models/neiromantik/info.nr [out_dir]

let out_dir = "kokan/weights/neiromantik"
if argc() >= 1
    let out_dir = arg(0)
end

print "== neiromantik info =="
print "weights_dir:", out_dir

let mpath = strcat(out_dir, "/metric.txt")
let has_m = exec(strcat("test -f ", mpath))
if has_m == 0
    print "metric (best val_loss):", read_text(mpath)
else
    print "metric: (нет сохранённой метрики)"
end

let vpath = strcat(out_dir, "/vocab.txt")
let has_v = exec(strcat("test -f ", vpath))
if has_v == 0
    let vocab = read_text(vpath)
    print "vocab (slen):", slen(vocab)
else
    print "vocab: (нет vocab.txt)"
end

let pmeta = strcat(out_dir, "/meta.txt")
let has_meta = exec(strcat("test -f ", pmeta))
if has_meta == 0
    print "-- meta.txt --"
    print read_text(pmeta)
end

let has_we = exec(strcat("test -f ", strcat(out_dir, "/We.nrw")))
if has_we == 0
    let We = load(strcat(out_dir, "/We.nrw"))
    let Pp = load(strcat(out_dir, "/Pp.nrw"))
    let Wh = load(strcat(out_dir, "/Wh.nrw"))
    let V = rows(We)
    let D = cols(We)
    let T = rows(Pp)
    let has_ffn = exec(strcat("test -f ", strcat(out_dir, "/Wf1a.nrw")))
    if has_ffn == 0
        let Wq1 = load(strcat(out_dir, "/Wq1.nrw"))
        let Wk1 = load(strcat(out_dir, "/Wk1.nrw"))
        let Wv1 = load(strcat(out_dir, "/Wv1.nrw"))
        let Wo1 = load(strcat(out_dir, "/Wo1.nrw"))
        let Wf1a = load(strcat(out_dir, "/Wf1a.nrw"))
        let Wf1b = load(strcat(out_dir, "/Wf1b.nrw"))
        let Wq2 = load(strcat(out_dir, "/Wq2.nrw"))
        let Wk2 = load(strcat(out_dir, "/Wk2.nrw"))
        let Wv2 = load(strcat(out_dir, "/Wv2.nrw"))
        let Wo2 = load(strcat(out_dir, "/Wo2.nrw"))
        let Wf2a = load(strcat(out_dir, "/Wf2a.nrw"))
        let Wf2b = load(strcat(out_dir, "/Wf2b.nrw"))
        let Dff = cols(Wf1a)
        let p_we = rows(We) * cols(We)
        let p_pp = rows(Pp) * cols(Pp)
        let p_attn = (rows(Wq1)*cols(Wq1) + rows(Wk1)*cols(Wk1) + rows(Wv1)*cols(Wv1) + rows(Wo1)*cols(Wo1)) * 2
        let p_ffn = (rows(Wf1a)*cols(Wf1a) + rows(Wf1b)*cols(Wf1b)) * 2
        let p_wh = rows(Wh) * cols(Wh)
        let total = p_we + p_pp + p_attn + p_ffn + p_wh
        print "-- architecture --"
        print "type: char-level transformer (2 blocks, 1 head, FFN+ReLU)"
        print "context window T:", T
        print "embed/hidden D:", D
        print "ffn Dff:", Dff
        print "vocab V:", V
        print "-- parameters --"
        print "We (VxD):", p_we
        print "Pp (TxD):", p_pp
        print "attn x2:", p_attn
        print "ffn x2:", p_ffn
        print "Wh (DxV):", p_wh
        print "total params:", total
    else
        let Wq = load(strcat(out_dir, "/Wq.nrw"))
        let Wk = load(strcat(out_dir, "/Wk.nrw"))
        let Wv = load(strcat(out_dir, "/Wv.nrw"))
        let Wo = load(strcat(out_dir, "/Wo.nrw"))
        let p_we = rows(We) * cols(We)
        let p_pp = rows(Pp) * cols(Pp)
        let p_wq = rows(Wq) * cols(Wq)
        let p_wk = rows(Wk) * cols(Wk)
        let p_wv = rows(Wv) * cols(Wv)
        let p_wo = rows(Wo) * cols(Wo)
        let p_wh = rows(Wh) * cols(Wh)
        let total = p_we + p_pp + p_wq + p_wk + p_wv + p_wo + p_wh
        print "-- architecture --"
        print "type: char-level transformer (1 block, 1 head)"
        print "context window T:", T
        print "embed/hidden D:", D
        print "vocab V:", V
        print "total params:", total
    end
else
    print "weights: (нет .nrw, запустите обучение)"
end
