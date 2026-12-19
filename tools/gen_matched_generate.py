#!/usr/bin/env python3
"""Сгенерировать tools/generate_v2_matched.nr из модели генерации v2.

Причина: `tools/prep_task_bpe.py` кодирует пару как `encode(q + "\\n")` и,
если BPE склеил перевод строки с последним символом вопроса, добавляет
отдельный токен 10. Это нужно маске `NEIROMANTIK_ANSWER_ONLY=1`. Обычный
`generate_v2.nr` кодирует только `q + "\\n"` и такой токен не добавляет,
поэтому для 23/118 dialog и 68/214 enru инференс видел другой контекст.

Matched-вариант добавляет токен 10 после BPE-кодирования промпта, если
последний токен не 10. Он ничего не меняет в ядре `ni`, весах и homework
`generate_v2.nr`; это отдельный файл для честного сравнения «обучение =
инференс». С 2026-11-30 он используется каноническими gates по умолчанию
(`tools/eval_nano1.sh`); старый протокол можно вернуть через
`NANO1_LM_GEN=models/neiromantik/generate_v2.nr`.

Usage: python3 tools/gen_matched_generate.py
       python3 tools/gen_matched_generate.py \
           --src models/neiromantik/generate_kv_chainfix.nr \
           --dst tools/generate_kv_chainfix_matched.nr

С 2026-12-11 параметризован: та же matched-праввка применяется к
generate_kv_chainfix.nr (H-цепь, рантайм chainfix-весов) — канонический
генератор для core-гейтов chainfix-линии. Дефолты не изменились.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

OLD = """let pids = bpe_encode_bytes(pbytes, pairs)
let n0 = rows(pids)
"""

NEW = """let pids = bpe_encode_bytes(pbytes, pairs)
# Training corpus appends raw NL id 10 when BPE merged the final newline
# into the previous token. Repeat that here so inference context matches
# training exactly. Canonical generate_v2.nr is not modified.
if rows(pids) > 0
    if at(pids, rows(pids) - 1, 0) != 10
        let pids2 = zeros(rows(pids) + 1, 1)
        let kk = 0
        while kk < rows(pids)
            let pids2 = setat(pids2, kk, 0, at(pids, kk, 0))
            let kk = kk + 1
        end
        let pids2 = setat(pids2, rows(pids), 0, 10)
        let pids = pids2
    end
end
let n0 = rows(pids)
"""


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--src", default="models/neiromantik/generate_v2.nr",
                    help="исходный генератор (блок pids должен встречаться ровно 1 раз)")
    ap.add_argument("--dst", default="tools/generate_v2_matched.nr",
                    help="куда записать matched-вариант")
    args = ap.parse_args()
    src = ROOT / args.src
    dst = ROOT / args.dst
    text = src.read_text(encoding="utf-8")
    if text.count(OLD) != 1:
        raise SystemExit("matched: блок pids найден не один раз")
    # Атомарная замена: вотчеры и verifier могут читать файл одновременно.
    tmp = dst.with_suffix(dst.suffix + ".tmp")
    tmp.write_text(text.replace(OLD, NEW), encoding="utf-8")
    os.replace(tmp, dst)
    print(f"MATCHED_GENERATE {dst.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
