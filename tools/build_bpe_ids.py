#!/usr/bin/env python3
"""Encode UTF-8 text into NRW1 BPE-id matrix (n x 1) with OFFSET=4096."""
from __future__ import annotations
import argparse, array, struct
from pathlib import Path
from build_bpe_merges import encode_bpe

BPE_OFFSET = 4096

def load_merges(path: Path):
    return [tuple(map(int, line.split())) for line in path.read_text(encoding='ascii').splitlines() if line.strip()]

def write_nrw1(path: Path, values):
    path.parent.mkdir(parents=True, exist_ok=True)
    data = array.array('d', [float(v) for v in values])
    with path.open('wb') as f:
        f.write(b'NRW1')
        f.write(struct.pack('<QQ', len(values), 1))
        data.tofile(f)

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('text')
    ap.add_argument('out')
    ap.add_argument('--merges', default='kokan/ru_v02/ids/merges.txt')
    ap.add_argument('--offset', type=int, default=BPE_OFFSET)
    args = ap.parse_args()
    merges = load_merges(Path(args.merges))
    text = Path(args.text).read_text(encoding='utf-8', errors='replace')
    ids = [args.offset + t for t in encode_bpe(text.encode('utf-8'), merges)]
    write_nrw1(Path(args.out), ids)
    print(f'BPE_IDS out={args.out} tokens={len(ids)} merges={args.merges}')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
