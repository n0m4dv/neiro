#!/usr/bin/env python3
"""Build format-compatible memory-QA corpus (Q\nA lines) for future safe training.

No weights changed. Uses dialog-core-like plain QA format to avoid cue-format
conflict seen in longctx experiments.
"""
from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

FACTS = [
    ("Какой код доступа к сейфу?", "Код доступа к сейфу равен 7429."),
    ("В каком городе родилась Анна?", "Анна родилась в Риге."),
    ("Как зовут питомца Анны?", "Питомца Анны зовут Барсик."),
    ("Какой пароль от ноутбука?", "Пароль от ноутбука равен river-77."),
    ("Какой любимый цвет у Анны?", "Любимый цвет Анны зелёный."),
    ("Как зовут брата Анны?", "Брата Анны зовут Олег."),
    ("В какой школе учится Марк?", "Марк учится в школе номер 12."),
    ("Какой номер у комнаты Марка?", "Номер комнаты Марка 305."),
    ("Как зовут учителя Марка?", "Учителя Марка зовут Павел Иванович."),
    ("Какой язык учит Марк?", "Марк учит английский язык."),
    ("Как называется проект?", "Проект называется Нейро."),
    ("Какая версия проекта?", "Версия проекта 0.7.0.5."),
    ("На каком устройстве работает Нейро?", "Нейро работает на маленьком компьютере."),
    ("Как зовут модель?", "Модель зовут Нейро."),
    ("Сколько слоёв у модели?", "У модели четыре слоя."),
]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out-dir", default="kokan/ru_v02/memory_qa_dialog")
    ap.add_argument("--repeats", type=int, default=8, help="repeats per fact in train")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--replay", default="kokan/dialog_core_only.txt")
    ap.add_argument("--replay-lines", type=int, default=400)
    args = ap.parse_args()

    rnd = random.Random(args.seed)
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)

    # train: memory QA repeated + replay
    mem_lines = []
    for q, a in FACTS:
        for _ in range(args.repeats):
            mem_lines.append(q)
            mem_lines.append(a)
    rnd.shuffle(mem_lines)  # but keeps line list shuffled badly; better shuffle pairs
    # rebuild as pairs
    pairs = [(q, a) for q, a in FACTS for _ in range(args.repeats)]
    rnd.shuffle(pairs)
    mem_lines = []
    for q, a in pairs:
        mem_lines.extend([q, a])

    replay = []
    if Path(args.replay).exists():
        replay = [l.rstrip("\n") for l in Path(args.replay).read_text(encoding="utf-8", errors="replace").splitlines() if l.strip()]
    replay = replay[: args.replay_lines]

    train = mem_lines + replay
    # small val: one copy of each fact
    val = []
    for q, a in FACTS:
        val.extend([q, a])

    (out / "train.txt").write_text("\n".join(train) + "\n", encoding="utf-8")
    (out / "val.txt").write_text("\n".join(val) + "\n", encoding="utf-8")
    meta = {
        "facts": len(FACTS),
        "repeats": args.repeats,
        "train_pairs_memory": len(pairs),
        "replay_lines": len(replay),
        "train_lines": len(train),
        "val_lines": len(val),
        "format": "plain Q\\nA lines, dialog-core compatible",
        "note": "No weights changed. Candidate for tiny safe fine-tune experiment only with core-gate check.",
    }
    (out / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(meta, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
