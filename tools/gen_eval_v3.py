#!/usr/bin/env python3
"""Генератор честной оценки BPE-v3-чекпоинтов без обучения.

Зачем: `metric.txt` book-feed — это train-loss на последнем куске, а не
held-out метрика. `eval_v3.nr` считает loss/ppl/next-token accuracy тем же
chunked forward-проходом, что и train_v3.nr, но на отдельном NRW1-файле
(например `kokan/book_stream/val_ids.nrw`) и без tape/градиентов.

Usage:
  python3 tools/gen_eval_v3.py             # записать models/neiromantik/eval_v3.nr
  python3 tools/gen_eval_v3.py --check     # проверить актуальность
  ./ni models/neiromantik/eval_v3.nr [model_dir] [ids.nrw] [max_wins] [W]

  max_wins=0 — все окна; W=0 — взять rows(Pp) из чекпоинта (обычно 4096).
"""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / "models/neiromantik/eval_v3.nr"
WEIGHTS = ["We", "Pp"] + [f"Wq_{l}" for l in range(1, 5)] + \
          [f"Wk_{l}" for l in range(1, 5)] + \
          [f"Wv_{l}" for l in range(1, 5)] + \
          [f"Wo_{l}" for l in range(1, 5)] + \
          [f"Wf{l}a" for l in range(1, 5)] + \
          [f"Wf{l}b" for l in range(1, 5)] + ["Wh"]


def script() -> str:
    load_lines = "\n".join(
        f'    let {w} = load(strcat(model_dir, "/{w}.nrw"))' for w in WEIGHTS
    )
    block = "\n".join([
        "    let Q = matmul(E, Wq_{L})",
        "    let K = matmul(E, Wk_{L})",
        "    let Vv = matmul(E, Wv_{L})",
        "    let S = scalem(matmul(Q, transpose(K)), sc)",
        "    let A = softmax(addm(S, Cmask))",
        "    let C = matmul(A, Vv)",
        "    let H = addm(E, matmul(C, Wo_{L}))",
        "    let F = matmul(relu(matmul(H, Wf{L}a)), Wf{L}b)",
        "    let H = addm(H, F)",
    ])
    forward = "\n".join(block.replace("{L}", str(l)) for l in range(1, 5))

    return f'''# models/neiromantik/eval_v3.nr — СГЕНЕРИРОВАНО tools/gen_eval_v3.py.
# Чистая оценка 4-блочной BPE-модели v3: без обучения, без tape.
# Поскольку обучение chunked (рецептивное поле W=rows(Pp)), оценка тоже
# режет ids на неперекрывающиеся окна W и считает next-token loss/acc.
#
# Usage: ni models/neiromantik/eval_v3.nr [model_dir] [ids.nrw] [max_wins] [W]
#   model_dir : каталог с весами (по умолчанию kokan/weights/neiromantik-1.5-book/checkpoint)
#   ids.nrw   : NRW1-столбец BPE-id с OFFSET=4096 (по умолчанию book_stream/val_ids.nrw)
#   max_wins  : 0 = все окна
#   W         : 0 = rows(Pp) из чекпоинта

func pos_slice(Pp, W)
    let D = cols(Pp)
    let Pc = zeros(W, D)
    let i = 0
    while i < W
        let j = 0
        while j < D
            let Pc = setat(Pc, i, j, at(Pp, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    return Pc
end

func cmask(W)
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

let model_dir = "kokan/weights/neiromantik-1.5-book/checkpoint"
let ids_path = "kokan/book_stream/val_ids.nrw"
let max_wins = 0
let cfg_W = 0
if argc() >= 1
    let model_dir = arg(0)
end
if argc() >= 2
    let ids_path = arg(1)
end
if argc() >= 3
    let max_wins = tonum(arg(2))
end
if argc() >= 4
    let cfg_W = tonum(arg(3))
end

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
{load_lines}
let V = rows(We)
let D = cols(We)
let Dff = cols(Wf1a)

let W = rows(Pp)
if cfg_W > 0
    if cfg_W < W
        let W = cfg_W
    end
end
let Pc = pos_slice(Pp, W)
let ids = load(ids_path)
let ntext = rows(ids)
if ntext <= W
    print "EVAL V3 FAIL: ids=", ntext, " <= W=", W
    exit(1)
end
let sc = 1 / sqrt(D)
let Cmask = cmask(W)
let win_total = 0
let wstart = 0
while wstart + W < ntext
    let win_total = win_total + 1
    let wstart = wstart + W
end
let wins = win_total
if max_wins > 0
    if max_wins < wins
        let wins = max_wins
    end
end

let loss_sum = 0
let correct = 0
let total = 0
let oov = 0
let wi = 0
while wi < wins
    gc()
    let start = wi * W
    let X = zeros(W, V)
    let Y = zeros(W, V)
    let ti = 0
    while ti < W
        let vc = at(ids, start + ti, 0) - 4096
        let nc = at(ids, start + ti + 1, 0) - 4096
        if (vc < 0) + (vc >= V) == 2
            let vc = 0
            let oov = oov + 1
        end
        if (nc < 0) + (nc >= V) == 2
            let nc = 0
            let oov = oov + 1
        end
        let X = setat(X, ti, vc, 1)
        let Y = setat(Y, ti, nc, 1)
        let ti = ti + 1
    end
    let E = addm(matmul(X, We), Pc)
{forward}
    let Z = matmul(H, Wh)
    let Pr = softmax(Z)
    let closs = crossentropy(Pr, Y)
    let loss_sum = loss_sum + at(closs, 0, 0)
    let ti = 0
    while ti < W
        if argmaxrow(Pr, ti) == argmaxrow(Y, ti)
            let correct = correct + 1
        end
        let ti = ti + 1
    end
    let total = total + W
    let wi = wi + 1
end
let loss = loss_sum / wins
let acc = correct / total
print "EVAL V3 model=", model_dir, " ids=", ids_path, " val_loss=", loss, " ppl=", exp(loss), " acc=", acc, " wins=", wins, " tokens=", total, " W=", W, " V=", V, " D=", D, " oov=", oov
'''


def main() -> int:
    text = script()
    if "--check" in sys.argv:
        if not TARGET.exists() or TARGET.read_text(encoding="utf-8") != text:
            print(f"EVAL V3 CHECK FAIL: {TARGET.relative_to(ROOT)} устарел; "
                  f"запустите python3 tools/gen_eval_v3.py")
            return 1
        print(f"EVAL V3 CHECK OK ({len(WEIGHTS)} matrices)")
        return 0
    TARGET.write_text(text, encoding="utf-8")
    print(f"generated {TARGET.relative_to(ROOT)} ({len(WEIGHTS)} matrices)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
