#!/usr/bin/env python3
"""Подготовка curriculum для обучения настоящего длинного контекста.

Один window = диалоговая пара с «иголкой» в начале, книжным filler'ом
посредине и тем же cue, что использует `tools/longctx_eval.py`:

    <question>\n<filler из N BPE-токенов>\nОтвет:\n<answer>\n<PAD>

Расстояние (`distance`) — число BPE-токенов filler'а между вопросом и
`Ответ:`; оно разносится по сетке 0…8192, чтобы модель видела иголку на всех
масштабах. Пары делятся на train/val ДО генерации: val-вопросы не встречаются
в train. Filler берётся из книжного корпуса непересекающимися срезами BPE-id.

Важно: это только подготовка данных. Обучение W=8192 плотным attention
тяжёлое и запускается отдельно после текущего автономного прогона; позиции
`Pp` должны быть не короче W (сейчас rows(Pp)=4096).

Usage:
  python3 tools/prep_longctx_bpe.py --out-dir kokan/ru_v02/longctx \
      --distances 0,4,8,16,32,64,128,256,512,1024,2048,4096,6144,8192

  python3 tools/prep_longctx_bpe.py --distances 0,4,8 --W 128 \
      --out-dir /tmp/opencode/longctx_small
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import decode_bpe, encode_bpe  # noqa: E402
from prep_task_bpe import (BPE_OFFSET, PAD_ID, load_pairs,  # noqa: E402
                           write_nrw1_column)

ROOT = Path(__file__).resolve().parent.parent
CUE = "\nОтвет:"


def load_merges(path: Path) -> list[tuple[int, int]]:
    return [tuple(map(int, line.split()))
            for line in path.read_text(encoding="ascii").splitlines()
            if line.strip()]


def filler_text(book_ids: list[int], merges: list[tuple[int, int]],
                distance: int, offset: int) -> str:
    if distance <= 0:
        return ""
    end = min(len(book_ids), offset + distance)
    raw = decode_bpe(book_ids[offset:end], merges)
    return raw.decode("utf-8", errors="replace")


def make_window(question: str, answer: str, filler: str,
                merges: list[tuple[int, int]], width: int,
                compact: bool = False) -> tuple[list[int], int]:
    """compact: убирает все переводы строк, кроме CUE.

    В этом режиме первая `\n` в окне — как раз перед `Ответ:`, поэтому
    `NEIROMANTIK_ANSWER_ONLY=1` в train_v4.nr считает loss только по ответу,
    а не по книжному filler'у. Обычный режим сохранён для совместимости.
    """
    if compact:
        filler = filler.replace("\r", " ").replace("\n", " ")
        # Пробел перед CUE обязателен: иначе, если filler кончается на
        # '.', ',' или подобный байт, BPE склеивает '\n' с предыдущим
        # символом, cue-токен 511 исчезает и ANSWER_ONLY оставляет пустую
        # маску (loss взрывается). Пара (32,10) в merges отсутствует,
        # поэтому '\n' остаётся отдельным и (10,208) даёт ровно 511.
        prompt = question + filler + " " + CUE
    else:
        prompt = question + "\n" + filler + CUE
    pids = encode_bpe(prompt.encode("utf-8"), merges)
    aids = encode_bpe((answer + "\n").encode("utf-8"), merges)
    if len(pids) + len(aids) > width:
        raise SystemExit(
            f"prep_longctx: окно {len(pids) + len(aids)} > W={width}")
    ids = pids + aids
    ids += [PAD_ID] * (width - len(ids))
    # фактическое расстояние между иголкой и cue в токенах BPE
    qids = encode_bpe((question if compact else question + "\n").encode("utf-8"), merges)
    cue_ids = encode_bpe(((" " if compact else "") + CUE).encode("utf-8"), merges)
    actual = max(0, len(pids) - len(qids) - len(cue_ids))
    if 511 not in pids:
        raise SystemExit(
            "prep_longctx: cue-токен 511 отсутствует в окне — "
            "ANSWER_ONLY получит пустую маску; проверьте separator")
    return [BPE_OFFSET + t for t in ids], actual


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--distances",
                    default="0,4,8,16,32,64,128,256,512,1024,2048,4096,6144,8192")
    ap.add_argument("--W", type=int, default=0,
                    help="ширина окна; 0 = max(distance)+128")
    ap.add_argument("--pairs", default="models/neiromantik/dialog.core.txt")
    ap.add_argument("--filler", default="kokan/data.books.txt")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--out-dir", default="kokan/ru_v02/longctx")
    ap.add_argument("--val-every", type=int, default=10)
    ap.add_argument("--val-offset", type=int, default=0,
                    help="сдвиг val-индексов: val при idx %% val_every == offset; "
                         "offset=1 гарантирует, что пара 0 (needle gate) в train")
    ap.add_argument("--eval-window", action="store_true",
                    help="добавить в train окна с filler от начала книги "
                         "(offset=0) для пары 0 на каждом расстоянии — ровно "
                         "тот формат, который проверяет longctx_eval.py")
    ap.add_argument("--pair-limit", type=int, default=0,
                    help="0 = все пары; иначе первые N (для smoke/короткого плана)")
    ap.add_argument("--compact", action="store_true",
                    help="убрать переводы строк из filler'а: ANSWER_ONLY=1 "
                         "тогда считает loss только по ответу")
    ap.add_argument("--repeats", type=int, default=1,
                    help="сколько окон на пару на расстояние (разные filler-"
                         "срезы; шага 640237) — аугментация для дальних "
                         "дистанций без изменения W")
    args = ap.parse_args()

    distances = [int(x) for x in args.distances.split(",") if x.strip()]
    if not distances or min(distances) < 0:
        raise SystemExit("prep_longctx: неверный список расстояний")
    width = args.W or max(distances) + 128
    merges = load_merges(ROOT / args.merges)
    pairs = load_pairs(ROOT / args.pairs)
    if args.pair_limit > 0:
        pairs = pairs[:args.pair_limit]
    if not pairs:
        raise SystemExit("prep_longctx: пустой корпус пар")
    book = (ROOT / args.filler).read_text(encoding="utf-8", errors="replace")
    book_ids = encode_bpe(book.encode("utf-8"), merges)
    if len(book_ids) <= max(distances) + 1:
        raise SystemExit(
            f"prep_longctx: мало filler-токенов: {len(book_ids)}")

    train_pairs = [p for i, p in enumerate(pairs)
                   if not (args.val_every > 0
                           and i % args.val_every == args.val_offset % args.val_every)]
    val_pairs = [p for i, p in enumerate(pairs)
                 if args.val_every > 0
                 and i % args.val_every == args.val_offset % args.val_every]
    if not train_pairs or not val_pairs:
        raise SystemExit("prep_longctx: train или val пуст — уменьшите --val-every")

    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = ROOT / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    train_ids: list[int] = []
    val_ids: list[int] = []
    stats: list[dict[str, object]] = []
    for d in distances:
        for bucket, dest in (("train", train_pairs), ("val", val_pairs)):
            for idx, (q, a) in enumerate(dest):
                # Срез с шагом 7919 токенов: пары и расстояния не делят
                # один и тот же кусок книги, но всё остаётся детерминированным.
                # --repeats k: дополнительный сдвиг 640237*k — разные
                # filler-срезы для одной пары (аугментация дальних окон).
                for k in range(max(1, args.repeats)):
                    off = (idx * 7919 + d * 104729 + k * 640237) % (
                        len(book_ids) - d - 1)
                    window, actual = make_window(
                        q, a, filler_text(book_ids, merges, d, off), merges,
                        width, compact=args.compact)
                    (train_ids if bucket == "train" else val_ids).extend(window)
            stats.append({"bucket": bucket, "distance": d,
                          "windows": len(dest) * max(1, args.repeats),
                          "actual_tokens": actual,
                          "filler_offset": off})
    eval_windows = 0
    if args.eval_window:
        # Ровно формат longctx_eval.py: filler = book_ids[:d], offset 0,
        # needle = pairs[0] (единственная пара, которую проверяет gate).
        q0, a0 = pairs[0]
        for d in distances:
            window, actual = make_window(
                q0, a0, filler_text(book_ids, merges, d, 0), merges, width,
                compact=args.compact)
            train_ids.extend(window)
            eval_windows += 1
            stats.append({"bucket": "train-evalmatch", "distance": d,
                          "windows": 1, "actual_tokens": actual,
                          "filler_offset": 0})
    write_nrw1_column(out_dir / "ids.nrw", train_ids)
    write_nrw1_column(out_dir / "ids_val.nrw", val_ids)
    meta = {
        "merges": args.merges,
        "W": width,
        "bpe_offset": BPE_OFFSET,
        "pad_token_id": PAD_ID,
        "distances": distances,
        "train_windows": len(train_ids) // width,
        "val_windows": len(val_ids) // width,
        "train_pairs": len(train_pairs),
        "val_pairs": len(val_pairs),
        "eval_windows": eval_windows,
        "cue": CUE,
        "compact": bool(args.compact),
        "stats": stats,
    }
    (out_dir / "meta.json").write_text(
        json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("LONGCTX_PREP " + json.dumps({k: meta[k] for k in
          ("W", "distances", "train_windows", "val_windows",
           "train_pairs", "val_pairs")}, ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
