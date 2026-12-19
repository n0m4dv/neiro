#!/usr/bin/env python3
"""Быстрый byte-level BPE merge-тренер, совместимый с bpe_train.nr/bpe_codec.nr.

Отличие от models/neiromantik/bpe_train.nr — только скорость: частоты пар
хранятся в словаре, кандидаты — в куче, вхождения — в списках позиций.
Семантика та же:
  * ID 0..255 — байты, ID 256+k — результат k-го merge;
  * на каждом шаге берётся пара с максимальной частотой на текущей
    сегментации ( tie-break: меньший a, затем меньший b, как argmax по
    строкам V×V в neiro );
  * merge применяется к несмежным вхождениям слева направо.

Usage:
  python3 tools/build_bpe_merges.py [corpus] [sample_chars] [K] [out] [--start N]

По умолчанию срез как в bpe_train.nr: половина из начала + половина
из середины corpus. --start N вместо этого задаёт начало непрерывного
среза длиной sample_chars (удобно для train/val-split).
"""

from __future__ import annotations

import argparse
import heapq
import sys
import time
from pathlib import Path


def make_sample(text: str, sample_chars: int, start: int | None) -> bytes:
    if start is None:
        half = sample_chars // 2
        mid = len(text) // 2
        chunk = text[:half] + text[mid:mid + half]
    else:
        chunk = text[start:start + sample_chars]
    return chunk.encode("utf-8")


class LinkedTokens:
    """Токены + двусвязный список + счётчики пар + куча кандидатов."""

    def __init__(self, data: bytes):
        n = len(data)
        self.tok = list(data)
        self.prev = list(range(-1, n - 1)) + [n - 1]
        self.nxt = list(range(1, n + 1))
        self.nxt[n - 1] = n  # sentinel
        self.prev.append(n - 1)
        self.end = n
        self.counts: dict[tuple[int, int], int] = {}
        self.where: dict[tuple[int, int], set[int]] = {}
        self.heap: list[tuple[int, int, int]] = []
        for p in range(n - 1):
            self._inc((data[p], data[p + 1]), p)

    def _inc(self, pair: tuple[int, int], pos: int):
        c = self.counts.get(pair, 0) + 1
        self.counts[pair] = c
        s = self.where.setdefault(pair, set())
        s.add(pos)
        heapq.heappush(self.heap, (-c, pair[0], pair[1]))

    def _dec(self, pair: tuple[int, int], pos: int):
        c = self.counts.get(pair, 0)
        if c <= 0:
            return
        self.counts[pair] = c - 1
        s = self.where.get(pair)
        if s is not None:
            s.discard(pos)
            if not s:
                del self.where[pair]
        # устаревшие записи в куче отфильтруются при извлечении
        heapq.heappush(self.heap, (-(c - 1), pair[0], pair[1]))

    def best(self) -> tuple[tuple[int, int], int] | None:
        while self.heap:
            negc, a, b = heapq.heappop(self.heap)
            pair = (a, b)
            c = self.counts.get(pair, 0)
            if c > 0 and -negc == c:
                return pair, c
            if c > 0:
                # актуальное значение уже есть в куче от _dec
                heapq.heappush(self.heap, (-c, a, b))
        return None

    def merge(self, pair: tuple[int, int], newid: int) -> int:
        a, b = pair
        positions = sorted(self.where.get(pair, ()))
        applied = 0
        for p in positions:
            q = self.nxt[p]
            if q == self.end or self.tok[p] != a or self.tok[q] != b:
                continue
            l = self.prev[p]
            r = self.nxt[q]
            # снимаем старые пары (l,a), (a,b), (b,r)
            if l != -1:
                self._dec((self.tok[l], a), l)
            self._dec(pair, p)
            if r != self.end:
                self._dec((b, self.tok[r]), q)
            # склеиваем p и q
            self.tok[p] = newid
            self.nxt[p] = r
            if r != self.end:
                self.prev[r] = p
            self.tok[q] = -1
            self.prev[q] = -1
            self.nxt[q] = -1
            # добавляем новые пары (l,newid), (newid,r)
            if l != -1:
                self._inc((self.tok[l], newid), l)
            if r != self.end:
                self._inc((newid, self.tok[r]), p)
            applied += 1
        self.where.pop(pair, None)
        return applied


def build(data: bytes, K: int, log_every: int = 128) -> tuple[list[tuple[int, int]], int]:
    lt = LinkedTokens(data)
    n0 = len(lt.tok)
    merges: list[tuple[int, int]] = []
    t0 = time.time()
    for k in range(K):
        best = lt.best()
        if best is None:
            print(f"BPE_BUILD no pairs left at k={k + 1}", flush=True)
            break
        pair, freq = best
        newid = 256 + k
        applied = lt.merge(pair, newid)
        merges.append(pair)
        if log_every and ((k + 1) % log_every == 0 or k < 3 or k + 1 == K):
            remaining = sum(1 for t in lt.tok if t != -1)
            print(f"BPE_BUILD k={k + 1} pair={pair[0]},{pair[1]} freq={freq} "
                  f"applied={applied} tokens={remaining} "
                  f"bytes_per_token={len(data)/remaining:.6f} "
                  f"elapsed={time.time()-t0:.1f}s", flush=True)
    return merges, n0


def encode_bpe(data: bytes, merges: list[tuple[int, int]]) -> list[int]:
    """Кодирование байтов в BPE ID; эквивалентно K проходам bpe_codec.nr.

    Вместо K линейных проходов держим кучу кандидатов по (rank, position):
    merge с меньшим рангом всегда поглощается раньше, а равные ранги
    идут слева направо — это в точности порядок bpe_codec/bpe_train.
    """
    rank = {pair: k for k, pair in enumerate(merges)}
    inf = len(merges) + 1
    n = len(data)
    tok = list(data)
    prev = list(range(-1, n - 1)) + [n - 1]
    nxt = list(range(1, n + 1))
    nxt[n - 1] = n
    end = n
    heap: list[tuple[int, int]] = []

    def add(p: int):
        q = nxt[p]
        if q != end and tok[p] >= 0 and tok[q] >= 0:
            pair = (tok[p], tok[q])
            heapq.heappush(heap, (rank.get(pair, inf), p))

    for p in range(n - 1):
        add(p)
    while heap:
        r, p = heapq.heappop(heap)
        if r >= inf:
            break
        q = nxt[p]
        if q == end or tok[p] < 0 or tok[q] < 0:
            continue
        if rank.get((tok[p], tok[q]), inf) != r:
            continue
        newid = 256 + r
        l = prev[p]
        right = nxt[q]
        tok[p] = newid
        nxt[p] = right
        if right != end:
            prev[right] = p
        tok[q] = -1
        if l != -1:
            add(l)
        if right != end:
            add(p)
    return [t for t in tok if t >= 0]


def decode_bpe(ids: list[int], merges: list[tuple[int, int]]) -> bytes:
    """Обратное преобразование для проверки roundtrip."""
    out = bytearray()
    for tid in ids:
        if tid < 256:
            out.append(tid)
        else:
            a, b = merges[tid - 256]
            out.extend(decode_bpe([a, b], merges))
    return bytes(out)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("corpus", nargs="?", default="kokan/data.books.next.txt")
    ap.add_argument("sample_chars", nargs="?", type=int, default=200000)
    ap.add_argument("K", nargs="?", type=int, default=512)
    ap.add_argument("out", nargs="?", default="kokan/bpe.merges")
    ap.add_argument("--start", type=int, default=None,
                    help="непрерывный срез:start:start+sample_chars вместо half+half")
    ap.add_argument("--log-every", type=int, default=128)
    args = ap.parse_args()

    root = Path(__file__).resolve().parent.parent
    corpus = Path(args.corpus)
    if not corpus.is_absolute():
        corpus = root / corpus
    out = Path(args.out)
    if not out.is_absolute():
        out = root / out
    text = corpus.read_text(encoding="utf-8", errors="ignore")
    data = make_sample(text, args.sample_chars, args.start)
    try:
        corpus_name = str(corpus.relative_to(root))
    except ValueError:
        corpus_name = str(corpus)
    print(f"BPE_BUILD corpus={corpus_name} sample_bytes={len(data)} "
          f"K={args.K} start={args.start}", flush=True)

    merges, n0 = build(data, args.K, args.log_every)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("".join(f"{a} {b}\n" for a, b in merges), encoding="ascii")
    stats = (f"# build_bpe_merges: corpus={corpus_name} "
             f"sample_bytes={len(data)} K={len(merges)} start={args.start}\n")
    Path(str(out) + ".stats").write_text(stats, encoding="utf-8")
    try:
        out_name = str(out.relative_to(root))
    except ValueError:
        out_name = str(out)
    print(f"BPE_BUILD done merges={len(merges)} out={out_name}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
