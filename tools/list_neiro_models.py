#!/usr/bin/env python3
"""Список моделей для веб-чата (/api/models).

Раньше скрипт рекурсивно собирал ВСЁ, где есть vocab.txt: 140 записей,
включая ckpt_*, smoke, corrupt/leaky, candidate-свипы и x13/x7-эксперименты.
Это не «выбор моделей», а свалка артефактов. Теперь по умолчанию показываем
только осмысленные/model-line каталоги; полный список доступен с
NEIRO_MODELS_ALL=1 (для диагностики).

POST /api/select по-прежнему принимает ЛЮБОЙ путь с vocab.txt — фильтр
касается только выпадающего списка в чате.
"""

from __future__ import annotations

import json
import os

# Каноническая модель: совпадает с /api/current и MODEL_SRC в Makefile.
CANONICAL = "kokan/weights/neiromantik-1/best"

# Явно отобранные модели. Всё остальное — история экспериментов, которая не
# должна мешать выбору в чате.
VISIBLE = [
    CANONICAL,
    "kokan/weights/neiromantik-v0.11/best",  # legacy tool-линия
    "kokan/weights/neiromantik-max/best",      # unified-линия, есть lineage.txt
    "kokan/weights/neiromantik/best",          # исходная линия
    "kokan/weights/neiromantik-v0.2/best",     # используется в make test
]


def read_meta(path: str) -> dict[str, str]:
    meta: dict[str, str] = {}
    try:
        with open(os.path.join(path, "meta.txt"), "r", errors="ignore") as f:
            raw = f.read()
        raw = raw.replace("\\n", "\n")
        for line in raw.splitlines():
            line = line.strip()
            if not line or "=" not in line:
                continue
            k, v = line.split("=", 1)
            meta[k.strip()] = v.strip()
    except Exception:
        pass
    return meta


def record(d: str) -> dict[str, str]:
    meta = read_meta(d)
    shape = ""
    if meta.get("T") and meta.get("D") and meta.get("Dff"):
        shape = f"T={meta['T']} D={meta['D']} Dff={meta['Dff']}"
    base = os.path.basename(d)
    name = "model" if base in ("best", "model") else base
    if base == "best":
        name = os.path.basename(os.path.dirname(d)) + "/best"
    return {
        "path": d,
        "name": name,
        "epoch": meta.get("epoch_run", ""),
        "val_loss": meta.get("val_loss", ""),
        "v": meta.get("V", ""),
        "shape": shape,
        "recommended": d == CANONICAL,
    }


def all_with_vocab() -> list[str]:
    found: set[str] = set()
    for root in ("kokan/weights", "kokan/model"):
        if not os.path.isdir(root):
            continue
        for dirpath, _dirs, files in os.walk(root):
            if "vocab.txt" in files:
                found.add(os.path.normpath(dirpath))
    return sorted(found)


def main() -> None:
    if os.environ.get("NEIRO_MODELS_ALL") == "1":
        paths = all_with_vocab()
    else:
        paths = [d for d in VISIBLE if os.path.isfile(os.path.join(d, "vocab.txt"))]
    models = [record(d) for d in paths]
    suggested = CANONICAL if any(m["path"] == CANONICAL for m in models) else ""
    if not suggested and models:
        suggested = models[0]["path"]
    print(json.dumps({"models": models, "suggested": suggested}, ensure_ascii=False))


if __name__ == "__main__":
    main()
