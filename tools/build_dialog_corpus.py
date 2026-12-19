#!/usr/bin/env python3
"""Смешать ручной диалоговый корпус с языковым/книжным буфером.

Usage:
    python3 tools/build_dialog_corpus.py [--dialog FILE ...] [--buffer FILE]
                                         [--buffer-chars N] [--out FILE]

`--dialog` можно указать несколько раз: корпуса складываются в порядке
аргументов (например, диалог + математика/алгоритмы).

Формат диалога — «голые» реплики по одной на строку:
    Привет! Как дела?
    Привет! Всё хорошо, спасибо. А у тебя?

    Как тебя зовут?
    Меня зовут Нейро.

Это ровно то, что видит generate.nr: промпт = реплика пользователя,
продолжение = ответ ассистента, новая строка заканчивает ответ.
Префиксы «Вопрос:/Ответ:» и «Пользователь:/Нейро:» из исходника снимаются.
"""
from __future__ import annotations

import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Символы, отсутствующие в словаре PD-линии (V=215); заменяем на простые
# аналоги, чтобы не расширять словарь при дообучении.
REPLACE = {
    "\u00ab": '"', "\u00bb": '"', "\u2014": "-", "\u2013": "-",
    "\u2007": " ", "\u201c": '"', "\u201d": '"', "\u201e": '"',
    "\u2026": "...",
}

PREFIXES = ("Вопрос:", "Ответ:", "Пользователь:", "Нейро:")


def bare_dialog(raw: str) -> str:
    """Снять комментарии и префиксы реплик, оставить пары реплика/ответ."""
    out = []
    for line in raw.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        for p in PREFIXES:
            if line.startswith(p):
                line = line[len(p):].strip()
                break
        if line:
            out.append(line)
    return "\n".join(out) + "\n"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dialog", action="append", default=None,
                    help="диалоговый корпус; можно указать несколько раз "
                         "(по умолчанию models/neiromantik/dialog.ru.txt)")
    ap.add_argument("--buffer", default="kokan/data.books.txt")
    ap.add_argument("--buffer-chars", type=int, default=120000)
    ap.add_argument("--lang", default="models/neiromantik/data.txt")
    ap.add_argument("--lang-chars", type=int, default=30000)
    ap.add_argument("--dialog-repeat", type=int, default=1,
                    help="сколько раз повторить диалоги (увеличивает их вес в смеси)")
    ap.add_argument("--align", type=int, default=0,
                    help="выровнять каждую пару на границу окна этого размера "
                         "(чтобы промпт всегда начинал контекст, как на инференсе)")
    ap.add_argument("--out", default="kokan/dialog_train.txt")
    args = ap.parse_args()

    dialogs = args.dialog if args.dialog is not None else ["models/neiromantik/dialog.ru.txt"]
    parts = []
    for path in dialogs:
        raw = (ROOT / path).read_text(encoding="utf-8", errors="ignore")
        for src, dst in REPLACE.items():
            raw = raw.replace(src, dst)
        parts.append(bare_dialog(raw))
    dialog = "".join(parts)
    if args.dialog_repeat > 1:
        dialog = ("\n\n".join([dialog] * args.dialog_repeat))
    if args.align > 0:
        lines = [line for line in dialog.splitlines() if line.strip()]
        if len(lines) % 2:
            raise SystemExit("--align: нечётное число реплик, проверьте corpus")
        blocks = []
        for i in range(0, len(lines), 2):
            prompt, answer = lines[i], lines[i + 1]
            core = prompt + "\n" + answer + "\n"
            if len(core) > args.align:
                raise SystemExit(f"--align: пара слишком длинная: {prompt[:40]!r}")
            blocks.append(core + " " * (args.align - len(core)))
        dialog = "".join(blocks)

    chunks = []
    for path, limit in (
        (args.buffer, args.buffer_chars),
        (args.lang, args.lang_chars),
    ):
        if limit <= 0:
            continue
        p = ROOT / path
        if p.exists():
            chunks.append(p.read_text(encoding="utf-8", errors="ignore")[:limit])
    chunks.append(dialog)

    if args.align > 0:
        # Выравнивание ломается любым сдвигом: диалог идёт первым и без strip().
        # Буфер/язык добавляем строго целыми блоками по 128 символов после него.
        tail = ""
        for chunk in chunks[:-1]:
            for src, dst in REPLACE.items():
                chunk = chunk.replace(src, dst)
            take = (len(chunk) // args.align) * args.align
            tail += chunk[:take]
        text = dialog + tail + "\n"
    else:
        parts = []
        for chunk in chunks:
            for src, dst in REPLACE.items():
                chunk = chunk.replace(src, dst)
            if chunk.strip():
                parts.append(chunk.strip())
        text = "\n\n".join(parts) + "\n"

    out = ROOT / args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(text, encoding="utf-8")
    print(
        f"dialog_corpus: out={args.out} chars={len(text)} "
        f"buffer={sum(len(c) for c in chunks[:-1])} dialog={len(dialog)}"
    )


if __name__ == "__main__":
    main()
