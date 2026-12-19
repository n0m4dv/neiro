#!/usr/bin/env python3
"""Поток «мама читает и спрашивает»: чтение → вопрос → ответ → продолжение.

Реализует описанную пользователем последовательность:
    прочитал кусок → перескажи / почему / как иначе → ответ → продолжить чтение

Всё извлекается из текста **детерминированно**: ответ — подстрока того же
прочитанного куска (или первое предложение следующего), без выдуманных меток.
Val-пары выделяются целыми кусками и не попадают в train.

Важный технический момент. В ядре `ANSWER_ONLY=1` маска включается, когда
следующий токен == nl_id (10). BPE склеивает `\\nОтвет:` в токен 511, поэтому
просто записать `\\n` в строку недостаточно — маска остаётся пустой
(ровно так мы получили val_loss≈1.9e6 в longctx2). Здесь разделитель
вставляется **явным токеном** BPE_OFFSET+10, ядро и версия не меняются.

Usage:
  python3 tools/prep_mom_stream.py --source kokan/data.books.txt \
      --out-dir kokan/mom_stream --W 640
  python3 tools/prep_mom_stream.py --status --out-dir kokan/mom_stream
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from build_bpe_merges import encode_bpe  # noqa: E402
from prep_task_bpe import BPE_OFFSET, PAD_ID, write_nrw1_column  # noqa: E402

NL_TOK = 10
CUE = "Ответ:"
CAUSE_RE = re.compile(r"(?:потому что|так как|поэтому|из-за того,? что|ведь|оттого что)", re.I)
MODAL_RE = re.compile(r"(?:мог(?:ла|ли)? бы|можно было|если бы|мог бы)", re.I)
SENT_RE = re.compile(r"(?<=[.!?…])\s+")


def resolve(path: str) -> Path:
    p = Path(path)
    return p if p.is_absolute() else ROOT / path


def load_merges(path: Path) -> list[tuple[int, int]]:
    return [tuple(map(int, line.split()))
            for line in path.read_text(encoding="ascii").splitlines()
            if line.strip()]


def one_line(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


def passages(source: Path, target_chars: int = 900) -> list[str]:
    raw = source.read_text(encoding="utf-8", errors="replace")
    paras = [one_line(p) for p in re.split(r"\n\s*\n", raw)]
    paras = [p for p in paras if len(p) >= 60]
    out: list[str] = []
    cur = ""
    for p in paras:
        if cur and len(cur) + len(p) + 1 > target_chars:
            out.append(cur)
            cur = p
        else:
            cur = (cur + " " + p).strip()
    if cur:
        out.append(cur)
    return out


def sentence(text: str, limit: int = 170) -> str:
    first = SENT_RE.split(text, maxsplit=1)[0].strip()
    if len(first) > limit:
        cut = first[:limit].rsplit(" ", 1)[0]
        first = cut + "…"
    return first


def make_questions(text: str, nxt: str) -> list[tuple[str, str, str]]:
    """(вопрос, ответ, тип) — только извлечение из текста."""
    out: list[tuple[str, str, str]] = []
    if text:
        out.append(("Перескажи, что прочитал.", sentence(text), "retell"))
        m = CAUSE_RE.search(text)
        if m:
            tail = text[m.start():]
            end = SENT_RE.split(tail, maxsplit=1)[0]
            if len(end) >= 12:
                out.append(("Почему герой поступил именно так?",
                            one_line(end)[:190], "why"))
        if MODAL_RE.search(text):
            s = SENT_RE.split(text, maxsplit=1)[0]
            if len(s) >= 12:
                out.append(("Как герой мог поступить иначе?",
                            one_line(s)[:190], "else"))
    if nxt:
        out.append(("Что будет дальше?", sentence(nxt), "continue"))
    return out


def build_window(passage: str, question: str, answer: str, nxt: str,
                 merges: list[tuple[int, int]], width: int
                 ) -> tuple[list[int], int] | None:
    pids = encode_bpe(one_line(passage).encode("utf-8"), merges)
    qids = encode_bpe((" " + one_line(question)).encode("utf-8"), merges)
    aids = encode_bpe(one_line(answer).encode("utf-8"), merges) + [NL_TOK]
    cids = encode_bpe(CUE.encode("utf-8"), merges)
    base = len(pids) + len(qids) + 1 + len(cids) + len(aids)
    if base >= width:
        return None
    room = width - base
    cont = encode_bpe(one_line(nxt).encode("utf-8"), merges)[:room]
    # чтобы маска точно начиналась на cue: до явного NL не должно быть токена 10
    if NL_TOK in pids or NL_TOK in qids or NL_TOK in aids[:-1]:
        return None
    ids = pids + qids + [NL_TOK] + cids + aids + cont
    ids += [PAD_ID] * (width - len(ids))
    answer_start = len(pids) + len(qids) + 1 + len(cids)
    return [BPE_OFFSET + t for t in ids], answer_start


def mask_positions(ids: list[int]) -> int:
    """Симуляция ANSWER_ONLY=1 из train_v4.nr: число позиций с маской 1.

    Ядро смотрит на СЛЕДУЮЩИЙ токен: увидев nl_id, включает маску с этой
    позиции и до конца не-pad текста (то есть ответ + продолжение чтения).
    """
    seen = False
    masked = 0
    for i in range(len(ids) - 1):
        nxt = ids[i + 1]
        if nxt == NL_TOK:
            seen = True
        if seen and nxt != PAD_ID:
            masked += 1
    return masked


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--source", default="kokan/data.books.txt")
    ap.add_argument("--out-dir", default="kokan/mom_stream")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--W", type=int, default=640)
    ap.add_argument("--val-every", type=int, default=10)
    ap.add_argument("--limit-passages", type=int, default=0)
    ap.add_argument("--target-chars", type=int, default=900,
                    help="целевой размер куска (абзацы склеиваются целиком)")
    ap.add_argument("--status", action="store_true")
    args = ap.parse_args()

    out = resolve(args.out_dir)
    if args.status:
        meta = json.loads((out / "meta.json").read_text(encoding="utf-8")) \
            if (out / "meta.json").is_file() else {"phase": "absent"}
        print(json.dumps(meta, ensure_ascii=False))
        return 0

    merges = load_merges(resolve(args.merges))
    paras = passages(resolve(args.source), args.target_chars)
    if args.limit_passages > 0:
        paras = paras[:args.limit_passages]
    if len(paras) < 2:
        raise SystemExit("MOM STREAM FAIL: мало абзацев/кусков")
    out.mkdir(parents=True, exist_ok=True)

    train: list[int] = []
    val: list[int] = []
    pairs: list[dict] = []
    kinds: dict[str, int] = {}
    for idx in range(len(paras) - 1):
        bucket = val if args.val_every > 0 and idx % args.val_every == 0 else train
        for question, answer, kind in make_questions(paras[idx], paras[idx + 1]):
            built = build_window(paras[idx], question, answer, paras[idx + 1],
                                 merges, args.W)
            if built is None:
                continue
            ids, answer_start = built
            masked = mask_positions([v - BPE_OFFSET for v in ids[:args.W]])
            if masked < len(answer) // 8:
                continue
            bucket.extend(ids)
            kinds[kind] = kinds.get(kind, 0) + 1
            pairs.append({"passage": idx, "kind": kind, "question": question,
                          "answer": answer, "bucket": "val" if bucket is val else "train"})

    write_nrw1_column(out / "ids.nrw", train)
    write_nrw1_column(out / "ids_val.nrw", val)
    with (out / "pairs_val.tsv").open("w", encoding="utf-8") as fh:
        for p in pairs:
            if p["bucket"] == "val":
                fh.write("\t".join((p["kind"], p["question"], p["answer"])) + "\n")
    meta = {
        "phase": "ready", "source": args.source, "merges": args.merges,
        "W": args.W, "bpe_offset": BPE_OFFSET, "pad_token_id": PAD_ID,
        "nl_token": NL_TOK, "cue": CUE, "val_every": args.val_every,
        "passages": len(paras), "train_windows": len(train) // args.W,
        "val_windows": len(val) // args.W, "kinds": kinds,
        "rule": "chapter/paragraph -> retell/why/else -> answer -> next passage",
    }
    (out / "meta.json").write_text(
        json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("MOM STREAM " + json.dumps(meta, ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
