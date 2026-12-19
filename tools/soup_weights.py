#!/usr/bin/env python3
"""Offline-усреднение весов нескольких BPE-чекпоинтов (model soup).

Использование:
  python3 tools/soup_weights.py [--with-opt] OUT_DIR CHECKPOINT1 CHECKPOINT2 ...

По умолчанию усредняются только веса (`*.nrw` без префикса `V`);
`--with-opt` добавляет optimizer-state (`V*`/`S*`) — нужен для шардированного
обучения `train_v3s.nr`, чтобы итоговая модель могла продолжить с весов
и накопленных моментов. `--alpha X` (только для двух чекпоинтов) даёт
взвешенную интерполяцию `X*first + (1-X)*second` — тот же приём, которым
каноническая `neiromantik-1` совместила epoch 250 и 275.
Формат NRW1: magic(4) | rows:u64 | cols:u64 | data:f64.
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path


def read_nrw(path: Path) -> tuple[int, int, list[float]]:
    d = path.read_bytes()
    if d[:4] != b"NRW1" or len(d) < 20:
        raise SystemExit(f"soup: плохой NRW1: {path}")
    rows = struct.unpack("<Q", d[4:12])[0]
    cols = struct.unpack("<Q", d[12:20])[0]
    n = rows * cols
    if len(d) != 20 + 8 * n:
        raise SystemExit(f"soup: размер NRW1 не совпадает: {path}")
    vals = struct.unpack(f"<{n}d", d[20:])
    return rows, cols, list(vals)


def write_nrw(path: Path, rows: int, cols: int, vals: list[float]) -> None:
    data = b"NRW1" + struct.pack("<QQ", rows, cols) + struct.pack(f"<{len(vals)}d", *vals)
    path.write_bytes(data)


def main() -> int:
    if len(sys.argv) < 4:
        print("usage: soup_weights.py OUT_DIR CKPT1 CKPT2 ...", file=sys.stderr)
        return 2
    with_opt = "--with-opt" in sys.argv
    alpha = 0.0
    skip = set()
    if "--alpha" in sys.argv:
        i = sys.argv.index("--alpha")
        if i + 1 >= len(sys.argv):
            raise SystemExit("soup: --alpha требует число")
        alpha = float(sys.argv[i + 1])
        if not 0.0 < alpha < 1.0:
            raise SystemExit("soup: --alpha должен быть в (0, 1)")
        skip.update((i, i + 1))
    args = [a for j, a in enumerate(sys.argv[1:], start=1)
            if a != "--with-opt" and j not in skip]
    if len(args) < 3:
        print("usage: soup_weights.py [--with-opt] [--alpha X] OUT_DIR CKPT1 CKPT2 ...",
              file=sys.stderr)
        return 2
    out = Path(args[0])
    srcs = [Path(p) for p in args[1:]]
    if alpha > 0.0 and len(srcs) != 2:
        raise SystemExit("soup: --alpha работает только с двумя чекпоинтами")
    out.mkdir(parents=True, exist_ok=True)

    names = sorted(
        p.name for p in srcs[0].glob("*.nrw")
        if with_opt or not p.name.startswith("V")
    )
    if not names:
        raise SystemExit(f"soup: нет весов в {srcs[0]}")
    for name in names:
        mats = []
        for src in srcs:
            p = src / name
            if not p.exists():
                raise SystemExit(f"soup: нет {name} в {src}")
            mats.append(read_nrw(p))
        shape = mats[0][:2]
        if any(m[:2] != shape for m in mats[1:]):
            raise SystemExit(f"soup: несовпадение формы {name}: {[m[:2] for m in mats]}")
        n = shape[0] * shape[1]
        if alpha > 0.0:
            w0, w1 = alpha, 1.0 - alpha
            avg = [w0 * mats[0][2][i] + w1 * mats[1][2][i] for i in range(n)]
            method = f"interp-{alpha:.2f}"
        else:
            avg = [sum(m[2][i] for m in mats) / len(mats) for i in range(n)]
            method = "parallel-shard-average" if with_opt else "model-soup"
        write_nrw(out / name, shape[0], shape[1], avg)
        print(f"SOUP {name} shape={shape[0]}x{shape[1]} sources={len(srcs)} method={method}")

    vocab = srcs[0] / "vocab.txt"
    if vocab.exists():
        (out / "vocab.txt").write_bytes(vocab.read_bytes())
    meta = "name=neiromantik-1\narch=4block-ffn\ntok=bpe-ids\n"
    meta += "method=" + method + "\n"
    meta += "sources=" + ",".join(str(s) for s in srcs) + "\n"
    (out / "meta.txt").write_text(meta, encoding="utf-8")
    metrics = []
    for src in srcs:
        p = src / "metric.txt"
        if p.exists():
            try:
                metrics.append(float(p.read_text(encoding="utf-8").strip()))
            except ValueError:
                pass
    if len(metrics) == len(srcs):
        if alpha > 0.0:
            mval = alpha * metrics[0] + (1.0 - alpha) * metrics[1]
        else:
            mval = sum(metrics) / len(metrics)
        (out / "metric.txt").write_text(f"{mval:.6f}\n", encoding="utf-8")
        print(f"SOUP METRIC {mval:.6f}")
    print(f"SOUP DONE {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
