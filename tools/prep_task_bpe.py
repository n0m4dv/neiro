#!/usr/bin/env python3
"""Подготовка task-корпусов для neiromantik-1 (BPE, короткие выровненные окна).

Берёт готовые BPE-merges линии v0.2-ru, кодирует пары «промпт/ответ» из
core-корпусов предыдущей канонической линии и раскладывает их по окнам
длиной W: одна пара на окно, хвост добивается специальным id 2301,
который не встречается в парах и исключается из loss/аккуратности.
Это эквивалент build_dialog_corpus.py --align 128, но в BPE-токенах.

Промпт начинается с позиции 0 окна — ровно так же, как generate_v2.nr
подаёт его в модель. После ответа ставится перевод строки: generate с
stop_nl=1 останавливается на ней.

Каждая 10-я пара детерминированно уходит в val (ids_val.nrw), остальные —
в train (ids.nrw). Оба файла — NRW1-столбцы со значениями 4096+token_id.

Usage:
  python3 tools/prep_task_bpe.py --spec "dialog.core.txt:4,mathanalysis.short.txt:8" \
      --out-dir kokan/ru_v02/tasks_dlg --W 128

  python3 tools/prep_task_bpe.py --all-subjects --with-dialog-replay \
      --out-dir kokan/ru_v02/tasks_all --W 128

  # с лёгким языковым replay, чтобы не потерять книжный LM-навык:
  python3 tools/prep_task_bpe.py --all-subjects --with-dialog-replay \
      --lm-replay 300 --lm-replay-ids kokan/ru_v02/ids/ids.nrw \
      --out-dir kokan/ru_v02/tasks_all15 --W 128

  # чередовать replay с задачами, а не складывать сплошным блоком в конце:
  python3 tools/prep_task_bpe.py --spec 'dialog.core.txt:4' \
      --lm-replay 300 --lm-interleave --out-dir kokan/ru_v02/tasks_il --W 128
"""

from __future__ import annotations

import argparse
import array
import json
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import encode_bpe  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
BPE_OFFSET = 4096
# id 2301 не используется ни в одной задачной паре (V=2304). Специальный
# паддинг нужен, чтобы trainer не считал ~2/3 окна (пробелы) как «лёгкие»
# правильные предсказания и не размывал loss по ним.
PAD_ID = 2301
# Разделитель «вопрос → ответ» для NEIROMANTIK_ANSWER_ONLY=1 в train_v4.nr.
NL_ID = 10

# Все предметные ядра, которыми учили v0.11 (кроме langcode — он tool-only).
SUBJECTS = [
    "dialog.core.txt", "dialog_advanced.core.txt",
    "mathanalysis.short.txt", "mathanalysis.core.txt",
    "mathalgo.core.txt", "physics.core.txt", "logic.core.txt",
    "soc.core.txt", "mech.core.txt", "gt.core.txt", "prog.core.txt",
    "oratory.core.txt", "enru.core.txt",
]
FOCUS = ["dialog.core.txt", "mathanalysis.short.txt", "mathanalysis.core.txt"]


def write_nrw1_column(path: Path, values: list[int]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = array.array("d", values)
    if data.itemsize != 8:
        raise SystemExit("prep_task_bpe: нужен f64 размером 8 байт")
    with path.open("wb") as f:
        f.write(b"NRW1")
        f.write(struct.pack("<QQ", len(values), 1))
        data.tofile(f)


def read_nrw1_column(path: Path) -> list[int]:
    d = path.read_bytes()
    if d[:4] != b"NRW1" or len(d) < 20:
        raise SystemExit(f"prep_task_bpe: плохой NRW1: {path}")
    rows, cols = struct.unpack("<QQ", d[4:20])
    if cols != 1 or len(d) != 20 + 8 * rows:
        raise SystemExit(f"prep_task_bpe: ожидался столбец NRW1: {path}")
    return list(struct.unpack(f"<{rows}d", d[20:]))


def load_pairs(path: Path) -> list[tuple[str, str]]:
    lines = [
        line.strip()
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]
    if len(lines) % 2:
        raise SystemExit(f"prep_task_bpe: нечётное число строк в {path}")
    return list(zip(lines[::2], lines[1::2]))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", default="",
                    help="список file:repeat через запятую")
    ap.add_argument("--all-subjects", action="store_true")
    ap.add_argument("--with-dialog-replay", action="store_true")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--out-dir", default="kokan/ru_v02/tasks_dlg")
    ap.add_argument("--W", type=int, default=128)
    ap.add_argument("--val-every", type=int, default=10)
    ap.add_argument("--lm-replay", type=int, default=0,
                    help="сколько языковых окон W добавить в train, чтобы "
                         "task-imprint не стёр языковые знания")
    ap.add_argument("--lm-replay-ids", default="kokan/ru_v02/ids/ids.nrw",
                    help="NRW1-столбец BPE-id (уже с BPE_OFFSET) для replay")
    ap.add_argument("--lm-interleave", action="store_true",
                    help="равномерно перемешать LM-окна с задачными, "
                         "а не добавлять их одним блоком в конец")
    ap.add_argument("--lm-replay-val", type=int, default=0,
                    help="сколько LM-окон добавить в val: без них best выбирается "
                         "только по задачному val_loss и забывает язык")
    args = ap.parse_args()
    if args.lm_interleave and args.lm_replay <= 0:
        raise SystemExit("prep_task_bpe: --lm-interleave требует --lm-replay > 0")
    if args.lm_replay_val < 0:
        raise SystemExit("prep_task_bpe: --lm-replay-val не может быть отрицательным")

    if args.all_subjects:
        names = list(SUBJECTS)
        if args.with_dialog_replay:
            names = ["dialog.core.txt", "dialog_advanced.core.txt"] + names
        spec = [(n, 4 if n.startswith("dialog") else 2) for n in names]
    elif args.spec:
        spec = []
        for item in args.spec.split(","):
            name, rep = item.rsplit(":", 1)
            spec.append((name.strip(), int(rep)))
    else:
        spec = [(n, 4 if n.startswith("dialog") else 8) for n in FOCUS]

    merges_path = ROOT / args.merges
    merges = [
        tuple(map(int, line.split()))
        for line in merges_path.read_text(encoding="ascii").splitlines()
        if line.strip()
    ]
    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = ROOT / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    train_ids: list[int] = []
    val_ids: list[int] = []
    stats = []
    for name, repeat in spec:
        path = ROOT / "models/neiromantik" / name
        base_pairs = load_pairs(path)
        # Сначала делим уникальные пары, затем дублируем каждую часть.
        # Если делить после repeat, одна пара попадает и в train, и в val —
        # val_loss/val_acc оказываются утечкой, а не честной метрикой.
        train_pairs: list[tuple[str, str]] = []
        val_pairs: list[tuple[str, str]] = []
        for idx, pair in enumerate(base_pairs):
            if args.val_every > 0 and idx % args.val_every == 0:
                val_pairs.append(pair)
            else:
                train_pairs.append(pair)
        ntrain = nval = 0
        longest = 0
        for dest, bucket in ((train_pairs, "train"), (val_pairs, "val")):
            for idx, (q, a) in enumerate(dest * repeat):
                # Кодируем промпт и ответ ОТДЕЛЬНО. Если кодировать всю строку
                # q+"\n"+a+"\n" целиком, BPE склеит '\n' с первым байтом
                # ответа, а generate_v2.nr видит prompts+"\n" без ответа —
                # контекст инференса перестаёт совпадать с обучением.
                qids = encode_bpe((q + "\n").encode("utf-8"), merges)
                # BPE иногда склеивает '\n' с последним символом вопроса
                # (23/118 dialog, 68/214 enru). Без отдельного токена 10
                # NEIROMANTIK_ANSWER_ONLY=1 не включит маску для такого окна
                # и обучение пойдёт по пустой маске. Добавляем 10 явно.
                if not qids or qids[-1] != NL_ID:
                    qids = qids + [NL_ID]
                aids = encode_bpe((a + "\n").encode("utf-8"), merges)
                ids = qids + aids
                longest = max(longest, len(ids))
                if len(ids) > args.W:
                    raise SystemExit(
                        f"prep_task_bpe: {name} {bucket} пара {idx} слишком длинная: "
                        f"{len(ids)} > W={args.W}")
                ids = ids + [PAD_ID] * (args.W - len(ids))
                values = [BPE_OFFSET + tid for tid in ids]
                if bucket == "val":
                    val_ids.extend(values)
                    nval += 1
                else:
                    train_ids.extend(values)
                    ntrain += 1
        stats.append({"file": name, "repeat": repeat, "pairs": len(base_pairs),
                      "train_windows": ntrain, "val_windows": nval,
                      "max_tokens": longest})

    replay_windows = 0
    replay_val_windows = 0
    if args.lm_replay > 0:
        replay_path = Path(args.lm_replay_ids)
        if not replay_path.is_absolute():
            replay_path = ROOT / replay_path
        lm_ids = read_nrw1_column(replay_path)
        need = args.lm_replay * args.W + 1
        if len(lm_ids) <= need:
            raise SystemExit(
                f"prep_task_bpe: мало токенов для replay: {len(lm_ids)} <= {need}")
        # Берём сплошной срез с 10% файла: target последнего токена каждого
        # окна остаётся настоящим следующим токеном корпуса, а не мусором
        # на стыке двух произвольно выбранных окон.
        start = (len(lm_ids) - need) // 10
        # +1 токен — target для последнего окна; nwin=floor(ntext/W) его
        # не считает отдельным окном, но использует как target.
        cut = [int(v) for v in lm_ids[start:start + need]]
        replay_windows = args.lm_replay
        if args.lm_interleave:
            # Окна идут подряд в срезе lm_ids, поэтому последний target
            # j-го LM-окна — первый токен (j+1)-го: реплей остаётся
            # настоящим языковым потоком, просто разнесённым по эпохе.
            n_task = len(train_ids) // args.W
            if n_task <= replay_windows:
                raise SystemExit(
                    "prep_task_bpe: мало задачных окон для интерливинга: "
                    f"{n_task} <= {replay_windows}")
            positions = []
            for j in range(replay_windows):
                pos = ((j + 1) * n_task) // (replay_windows + 1)
                positions.append(min(n_task, max(1, pos)))
            if len(set(positions)) != replay_windows:
                raise SystemExit(
                    "prep_task_bpe: интерливинг дал повторяющиеся позиции")
            # `positions` — уже итоговые номера окон: каждое вставленное
            # окно сдвигает все последующие на 1, поэтому вставляем после
            # задачного окна ins = p - j - 1.
            ins_at: dict[int, int] = {}
            prev = -1
            for j, p in enumerate(positions):
                ins = p - j - 1
                if ins <= prev or ins >= n_task:
                    raise SystemExit(
                        "prep_task_bpe: невозможно равномерно вставить "
                        f"LM-окно {j} (ins={ins}, n_task={n_task})")
                ins_at[ins] = j
                prev = ins
            merged: list[int] = []
            for i in range(n_task):
                merged.extend(train_ids[i * args.W:(i + 1) * args.W])
                if i in ins_at:
                    j = ins_at[i]
                    merged.extend(cut[j * args.W:(j + 1) * args.W])
            train_ids = merged
        else:
            train_ids.extend(cut)
        replay_val_windows = 0
        if args.lm_replay_val > 0:
            vneed = args.lm_replay_val * args.W + 1
            vstart = start + need + 1 + (len(lm_ids) - need) // 3
            if vstart + vneed > len(lm_ids):
                vstart = start + need + 1
            if vstart + vneed > len(lm_ids):
                raise SystemExit(
                    "prep_task_bpe: мало токенов для LM-val replay: "
                    f"{len(lm_ids)} < {vstart + vneed}")
            val_ids.extend(int(v) for v in lm_ids[vstart:vstart + vneed])
            replay_val_windows = args.lm_replay_val
        replay_name = (replay_path.relative_to(ROOT).as_posix()
                       if replay_path.is_relative_to(ROOT)
                       else replay_path.as_posix())
        stats.append({"file": replay_name,
                      "repeat": 1, "pairs": 0,
                      "train_windows": replay_windows, "val_windows": 0,
                      "max_tokens": args.W})
        if replay_val_windows:
            stats.append({"file": f"{replay_name}#val",
                          "repeat": 1, "pairs": 0,
                          "train_windows": 0,
                          "val_windows": replay_val_windows,
                          "max_tokens": args.W})

    write_nrw1_column(out_dir / "ids.nrw", train_ids)
    write_nrw1_column(out_dir / "ids_val.nrw", val_ids)
    meta = {
        "merges": args.merges,
        "W": args.W,
        "bpe_offset": BPE_OFFSET,
        "pad_token_id": PAD_ID,
        "val_every": args.val_every,
        "lm_replay_windows": replay_windows,
        "lm_val_windows": replay_val_windows,
        "lm_replay_interleaved": bool(args.lm_interleave),
        "lm_replay_ids": args.lm_replay_ids if replay_windows else "",
        "train_windows": len(train_ids) // args.W,
        "val_windows": len(val_ids) // args.W,
        "items": stats,
    }
    (out_dir / "meta.json").write_text(
        json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("TASK_PREP " + json.dumps(meta, ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
