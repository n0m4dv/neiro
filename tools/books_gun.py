#!/usr/bin/env python3
"""Контролируемый книгомёт: очередь чанков корпуса + пакетный прогон.

Идея: корпус режется на предсказуемые части, каждая часть — один заход
`train.nr` (resume из предыдущих весов). Состояние, логи и метрики хранятся
рядом; можно запускать по 1-N чанков в свободное время, ставить на паузу и
продолжать с того же места.

Файлы по умолчанию:
    kokan/books_gun/queue.json       очередь чанков (sha256/размеры)
    kokan/books_gun/state.json       следующий чанк, текущий, ошибки
    kokan/books_gun/chunks/          part-00001.txt, ...
    kokan/books_gun/logs/            лог каждого чанка
    kokan/books_gun/runs.tsv         история прогонов
    kokan/books_gun/PAUSED           флаг паузы (создаёт `pause`)
    kokan/weights/neiromantik-pd/     отдельная линия весов (не трогает max)

Примеры:
    python3 tools/books_gun.py init --chunk-chars 1000000 --shuffle 20261118
    python3 tools/books_gun.py status
    python3 tools/books_gun.py run --chunks 10 --minutes 40 --taskset 0,2,4,6,8,10,12,14
    python3 tools/books_gun.py pause
    python3 tools/books_gun.py resume
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_GUN_DIR = ROOT / "kokan/books_gun"
DEFAULT_CORPUS = ROOT / "kokan/data.books.pd.txt"
DEFAULT_WEIGHTS = ROOT / "kokan/weights/neiromantik-pd"
NI = ROOT / "ni"
TRAIN = ROOT / "models/neiromantik/train.nr"


def now_iso() -> str:
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime())


def now_stamp() -> str:
    return time.strftime("%Y%m%d_%H%M%S", time.localtime())


def rel(path: Path) -> str:
    try:
        return str(path.resolve().relative_to(ROOT))
    except ValueError:
        return str(path)


def human(n: int | float | None) -> str:
    if n is None:
        return "?"
    n = float(n)
    for unit in ("", "K", "M", "G", "T"):
        if abs(n) < 1000 or unit == "T":
            return f"{n:.0f}{unit}" if unit == "" else f"{n:.1f}{unit}"
        n /= 1000
    return f"{n:.1f}T"


def human_time(sec: float | None) -> str:
    if sec is None:
        return "?"
    if sec < 1:
        return "<1с"
    sec = int(sec)
    h, rem = divmod(sec, 3600)
    m, s = divmod(rem, 60)
    if h:
        return f"{h}ч {m:02d}м"
    if m:
        return f"{m}м {s:02d}с"
    return f"{s}с"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_json(path: Path, default=None):
    if not path.is_file():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def write_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def gun_dir(args) -> Path:
    return (args.gun_dir or DEFAULT_GUN_DIR).resolve()


def paths(gun: Path) -> dict[str, Path]:
    return {
        "gun": gun,
        "queue": gun / "queue.json",
        "state": gun / "state.json",
        "chunks": gun / "chunks",
        "logs": gun / "logs",
        "runs": gun / "runs.tsv",
        "pause": gun / "PAUSED",
        "lock": gun / "run.lock",
        "archive": gun / "archive",
    }


def split_text(text: str, target: int) -> list[tuple[int, int, str]]:
    """Порезать текст на куски ~target символов, по возможности по переводу строки."""
    if target < 1000:
        raise SystemExit("books_gun: --chunk-chars должно быть >= 1000")
    n = len(text)
    out: list[tuple[int, int, str]] = []
    start = 0
    while start < n:
        end = min(start + target, n)
        if end < n:
            # Ищем границу абзаца около target, а не самый дальний \n\n
            # в широком окне: иначе чанки систематически выходят в 1.5 раза
            # больше заявленного --chunk-chars.
            cut = -1
            for lo_f, hi_f in ((0.90, 1.10), (0.50, 1.50)):
                lo = max(start + 1, start + int(target * lo_f))
                hi = min(n, start + int(target * hi_f))
                cut = text.find("\n\n", lo, hi)
                if cut > start:
                    break
            if cut <= start:
                lo = max(start + 1, start + target // 2)
                hi = min(n, start + target + target // 2)
                cut = text.find("\n", lo, hi)
            if cut <= start:
                lo = max(start + 1, start + target // 2)
                hi = min(n, start + target + target // 2)
                cut = text.find(" ", lo, hi)
            if cut > start:
                end = cut + 1
        if end <= start:
            end = min(start + target, n)
        chunk = text[start:end]
        if chunk.strip():
            out.append((start, end, chunk))
        start = end
    return out


def first_line(text: str, limit: int = 120) -> str:
    for line in text.splitlines():
        line = line.strip()
        if line:
            return line[:limit]
    return ""


def parse_meta(path: Path) -> dict[str, str]:
    if not path.is_file():
        return {}
    # train.nr пишет meta.txt одной строкой с литеральными "\n" внутри.
    text = path.read_text(encoding="utf-8", errors="replace").replace("\\n", "\n")
    out = {}
    for line in text.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def parse_metrics(lines: list[str]) -> dict:
    m: dict = {}
    for line in lines:
        if line.startswith("RESULT neiromantik"):
            for key in ("loss", "val_loss", "ppl", "acc", "val_acc", "epoch", "time"):
                hit = re.search(rf"\b{key}=\s*([0-9.eE+-]+)", line)
                if hit:
                    m[key] = float(hit.group(1))
        elif line.startswith("BEST neiromantik"):
            for key in ("epoch", "loss", "val_loss", "ppl", "acc", "val_acc"):
                hit = re.search(rf"\b{key}=\s*([0-9.eE+-]+)", line)
                if hit:
                    m["best_" + key] = float(hit.group(1))
    return m


def append_run(runs: Path, row: list) -> None:
    runs.parent.mkdir(parents=True, exist_ok=True)
    if not runs.is_file():
        runs.write_text(
            "ts\tchunk\tstatus\tepochs\tseconds\tval_loss\tppl\tbest_epoch\tchars\tlog\n",
            encoding="utf-8",
        )
    with runs.open("a", encoding="utf-8") as f:
        f.write("\t".join("" if v is None else str(v) for v in row) + "\n")


def read_runs(runs: Path) -> list[dict]:
    if not runs.is_file():
        return []
    lines = runs.read_text(encoding="utf-8", errors="replace").splitlines()
    if not lines:
        return []
    header = lines[0].split("\t")
    out = []
    for line in lines[1:]:
        parts = line.split("\t")
        if len(parts) != len(header):
            continue
        out.append(dict(zip(header, parts)))
    return out


def lock_path(lp: Path):
    lp.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(lp, os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        return None
    os.ftruncate(fd, 0)
    os.write(fd, str(os.getpid()).encode())
    return fd


def unlock_fd(fd) -> None:
    if fd is not None:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def lock_owner(lp: Path) -> str | None:
    if not lp.is_file():
        return None
    fd = os.open(lp, os.O_RDWR)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.lseek(fd, 0, os.SEEK_SET)
            return os.read(fd, 64).decode(errors="replace").strip() or "?"
        fcntl.flock(fd, fcntl.LOCK_UN)
        return None
    finally:
        os.close(fd)


def archive_old(p: dict[str, Path]) -> Path:
    stamp = now_stamp()
    dst = p["archive"] / stamp
    dst.mkdir(parents=True, exist_ok=True)
    for key in ("queue", "state", "runs", "logs", "chunks", "pause"):
        src = p[key]
        if src.exists():
            shutil.move(str(src), str(dst / src.name))
    return dst


def cmd_init(args) -> int:
    p = paths(gun_dir(args))
    corpus = (args.corpus or DEFAULT_CORPUS).resolve()
    if not corpus.is_file():
        raise SystemExit(f"books_gun: нет корпуса {corpus}")

    text = corpus.read_text(encoding="utf-8")
    corpus_sha = sha256_bytes(text.encode("utf-8"))
    chunks = split_text(text, args.chunk_chars)
    if args.shuffle:
        random.Random(args.shuffle).shuffle(chunks)
    if len(chunks) > 99999:
        raise SystemExit("books_gun: слишком много чанков (>99999), увеличьте --chunk-chars")

    if p["queue"].is_file() and not args.force:
        old = read_json(p["queue"], {})
        if (old.get("corpus_sha256") == corpus_sha
                and old.get("chunk_chars") == args.chunk_chars
                and old.get("shuffle") == args.shuffle):
            print(f"books_gun: очередь уже готова ({len(old.get('chunks', []))} чанков), ничего не меняю")
            return 0
        raise SystemExit("books_gun: очередь уже есть с другими параметрами; `reset --yes` или `init --force`")

    if args.dry_run:
        print(f"books_gun: dry-run: {len(chunks)} чанков по ~{args.chunk_chars} симв. из {rel(corpus)}")
        return 0

    if args.force and p["queue"].is_file():
        dst = archive_old(p)
        print(f"books_gun: старые очередь/логи -> {rel(dst)}")

    p["chunks"].mkdir(parents=True, exist_ok=True)
    entries = []
    for i, (start, end, chunk) in enumerate(chunks, 1):
        data = chunk.encode("utf-8")
        name = f"part-{i:05d}.txt"
        path = p["chunks"] / name
        tmp = path.with_suffix(".txt.tmp")
        tmp.write_bytes(data)
        os.replace(tmp, path)
        entries.append({
            "index": i,
            "file": name,
            "source_start": start,
            "source_end": end,
            "chars": len(chunk),
            "bytes": len(data),
            "sha256": sha256_bytes(data),
            "first_line": first_line(chunk),
        })

    queue = {
        "version": 1,
        "created": now_iso(),
        "corpus": rel(corpus),
        "corpus_sha256": corpus_sha,
        "corpus_chars": len(text),
        "chunk_chars": args.chunk_chars,
        "shuffle": args.shuffle,
        "chunk_count": len(entries),
        "chunks": entries,
    }
    write_json(p["queue"], queue)

    state = {
        "version": 1,
        "created": now_iso(),
        "updated": now_iso(),
        "next": 0,
        "done": 0,
        "failed": [],
        "current": None,
        "weights": str((args.weights or DEFAULT_WEIGHTS).resolve()),
        "epochs": args.epochs,
    }
    write_json(p["state"], state)
    p["gun"].mkdir(parents=True, exist_ok=True)
    print(f"books_gun: готово: {len(entries)} чанков, корпус {rel(corpus)} "
          f"({human(len(text))} симв.), weights={state['weights']}")
    return 0


def cmd_status(args) -> int:
    p = paths(gun_dir(args))
    q = read_json(p["queue"])
    if not q:
        print(f"books_gun: очередь не создана ({rel(p['queue'])}); сначала `init`")
        return 1
    st = read_json(p["state"], {}) or {}
    chunks = q.get("chunks", [])
    total = len(chunks)
    nxt = int(st.get("next", 0))
    done = max(0, min(nxt, total))
    done_chars = sum(c["chars"] for c in chunks[:done])
    total_chars = sum(c["chars"] for c in chunks)
    runs = read_runs(p["runs"])
    ok = [r for r in runs if r.get("status") == "ok"]
    avg = (sum(float(r["seconds"]) for r in ok) / len(ok)) if ok else None
    remaining = total - done
    eta = avg * remaining if avg else None
    meta = parse_meta(Path(st.get("weights") or DEFAULT_WEIGHTS) / "meta.txt")
    owner = lock_owner(p["lock"])

    print(f"books_gun: {rel(p['gun'])}")
    print(f"  корпус: {q.get('corpus')}  sha={str(q.get('corpus_sha256'))[:12]}…  "
          f"chunk_chars={q.get('chunk_chars')}  shuffle={q.get('shuffle')}")
    print(f"  прогресс: {done}/{total} чанков ({100.0*done/total if total else 0:.1f}%), "
          f"{human(done_chars)}/{human(total_chars)} симв.")
    print(f"  осталось: {remaining} чанков ({human(total_chars-done_chars)} симв.)")
    if avg:
        print(f"  темп: ~{human_time(avg)}/чанк; остаток ~{human_time(eta)}")
    else:
        print("  темп: ещё нет успешных чанков (оценка появится после первого)")
    print(f"  weights: {st.get('weights')}  epochs={st.get('epochs')}")
    if meta:
        print(f"  meta: epoch_run={meta.get('epoch_run')} val_loss={meta.get('val_loss')} "
              f"V={meta.get('V')} T={meta.get('T')} D={meta.get('D')} Dff={meta.get('Dff')}")
    print(f"  пауза: {'ДА' if p['pause'].exists() else 'нет'};  "
          f"runner: {'PID ' + owner if owner else 'нет'}")
    if st.get("failed"):
        print(f"  ошибки: {len(st['failed'])}; последняя: {st['failed'][-1]}")
    if done < total:
        nxt_chunk = chunks[done]
        print(f"  следующий: #{nxt_chunk['index']} {nxt_chunk['first_line']}")
    if runs:
        print("  последние прогоны:")
        for r in runs[-3:]:
            print(f"    #{r.get('chunk')} {r.get('status')} val_loss={r.get('val_loss')} "
                  f"ppl={r.get('ppl')} {r.get('seconds')}s")
    return 0


def build_cmd(args, st: dict, chunk_path: Path, mode: str) -> list[str]:
    weights = Path(st["weights"])
    cmd = [str(NI), str(TRAIN), str(chunk_path), str(st["epochs"]), str(weights), mode]
    if mode == "new":
        cmd += [str(args.D), str(args.Dff), str(args.T)]
    if args.taskset:
        cmd = ["taskset", "-c", args.taskset] + cmd
    if shutil.which("stdbuf"):
        # taskset -> stdbuf -> ni
        if args.taskset:
            cmd = cmd[:3] + ["stdbuf", "-oL", "-eL"] + cmd[3:]
        else:
            cmd = ["stdbuf", "-oL", "-eL"] + cmd
    return cmd


def run_one(args, p: dict[str, Path], q: dict, st: dict, idx: int) -> tuple[bool, dict]:
    chunk = q["chunks"][idx]
    chunk_path = p["chunks"] / chunk["file"]
    if args.verify and not chunk_path.is_file():
        raise SystemExit(f"books_gun: нет чанка {chunk_path}; `verify`/`init`")
    if args.verify:
        data = chunk_path.read_bytes()
        got = sha256_bytes(data)
        if got != chunk["sha256"]:
            raise SystemExit(f"books_gun: sha не совпал у {chunk_path}: {got[:12]} != {chunk['sha256'][:12]}")

    weights = Path(st["weights"])
    weights.mkdir(parents=True, exist_ok=True)
    mode = "new" if not (weights / "We.nrw").is_file() else "resume"
    cmd = build_cmd(args, st, chunk_path, mode)
    env = os.environ.copy()
    env["NEIROMANTIK_METRIC_RESET"] = "1"
    env.setdefault("NEIROMANTIK_SNAP", str(args.snap))
    env.setdefault("NEIROMANTIK_KEEP", str(args.keep))
    if args.ncpu:
        env["NEIRO_NCPU"] = str(args.ncpu)

    log = p["logs"] / f"chunk-{idx+1:05d}.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    started = time.time()
    print(f"\n=== books_gun: chunk {idx+1}/{len(q['chunks'])} mode={mode} "
          f"chars={chunk['chars']} {now_iso()} ===", flush=True)
    print("    " + " ".join(cmd), flush=True)
    lines: list[str] = []
    with log.open("w", encoding="utf-8") as lf:
        lf.write(f"# {now_iso()} {' '.join(cmd)}\n")
        lf.write(f"# env NEIROMANTIK_METRIC_RESET=1 NEIROMANTIK_SNAP={env.get('NEIROMANTIK_SNAP')} "
                 f"NEIROMANTIK_KEEP={env.get('NEIROMANTIK_KEEP')}\n")
        lf.flush()
        proc = subprocess.Popen(
            cmd, cwd=ROOT, env=env,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, bufsize=1,
        )
        assert proc.stdout is not None
        for line in proc.stdout:
            print(line, end="", flush=True)
            lf.write(line)
            lf.flush()
            lines.append(line)
        rc = proc.wait()
    seconds = time.time() - started
    m = parse_metrics(lines)
    ok = rc == 0 and "best_val_loss" in m
    m["rc"] = rc
    m["seconds"] = seconds
    m["log"] = rel(log)
    print(f"=== books_gun: chunk {idx+1} rc={rc} {human_time(seconds)} "
          f"best_val_loss={m.get('best_val_loss')} ===", flush=True)
    return ok, m


def cmd_run(args) -> int:
    p = paths(gun_dir(args))
    q = read_json(p["queue"])
    if not q:
        raise SystemExit("books_gun: нет очереди; сначала `init`")
    st = read_json(p["state"], {}) or {}
    if args.weights:
        st["weights"] = str(args.weights.resolve())
    st.setdefault("weights", str(DEFAULT_WEIGHTS))
    if args.epochs:
        st["epochs"] = args.epochs
    st.setdefault("epochs", 5)
    st.setdefault("next", 0)
    st.setdefault("failed", [])
    st["updated"] = now_iso()

    chunks = args.chunks if args.chunks is not None else 1
    if chunks < 0:
        raise SystemExit("books_gun: --chunks должно быть >= 0 (0 = до конца/паузы)")

    if args.dry_run:
        left = len(q["chunks"]) - st["next"]
        n = left if chunks == 0 else min(chunks, left)
        for k in range(n):
            idx = st["next"] + k
            # только самый первый чанк новой линии может быть new;
            # дальше всегда resume (в т.ч. внутри одной сессии)
            mode = "new" if k == 0 and not (Path(st["weights"]) / "We.nrw").is_file() else "resume"
            print(" ".join(build_cmd(args, st, p["chunks"] / q["chunks"][idx]["file"], mode)))
        return 0

    fd = lock_path(p["lock"])
    if fd is None:
        owner = lock_owner(p["lock"])
        raise SystemExit(f"books_gun: уже идёт прогон (PID {owner or '?'})")
    try:
        if p["pause"].exists():
            print("books_gun: стоит PAUSED; `resume` для продолжения")
            return 3
        start = time.time()
        done_this = 0
        while True:
            if p["pause"].exists():
                print("books_gun: PAUSED — останавливаюсь после текущего чанка")
                break
            if st["next"] >= len(q["chunks"]):
                print("books_gun: очередь закончена")
                break
            if chunks and done_this >= chunks:
                break
            if args.minutes and (time.time() - start) >= args.minutes * 60:
                print(f"books_gun: бюджет {args.minutes:g} мин исчерпан — стоп")
                break
            idx = st["next"]
            st["current"] = idx + 1
            write_json(p["state"], st)
            ok, m = run_one(args, p, q, st, idx)
            chunk = q["chunks"][idx]
            append_run(p["runs"], [
                now_iso(), idx + 1, "ok" if ok else "failed", st["epochs"],
                f"{m.get('seconds', 0):.1f}", m.get("best_val_loss"), m.get("best_ppl"),
                m.get("best_epoch"), chunk["chars"], m.get("log"),
            ])
            if ok:
                st["next"] = idx + 1
                st["done"] = st["next"]
                st["current"] = None
                st["updated"] = now_iso()
                write_json(p["state"], st)
                done_this += 1
            else:
                st["failed"].append({"chunk": idx + 1, "rc": m.get("rc"),
                                     "log": m.get("log"), "ts": now_iso()})
                st["current"] = None
                st["updated"] = now_iso()
                write_json(p["state"], st)
                print("books_gun: чанк упал; состояние не сдвинуто", file=sys.stderr)
                return 1
        return 0
    finally:
        unlock_fd(fd)


def cmd_pause(args) -> int:
    p = paths(gun_dir(args))
    p["gun"].mkdir(parents=True, exist_ok=True)
    p["pause"].write_text(f"{now_iso()} {os.getpid()}\n", encoding="utf-8")
    print("books_gun: PAUSED (текущий чанк доиграет, новые не начнутся)")
    return 0


def cmd_resume(args) -> int:
    p = paths(gun_dir(args))
    if p["pause"].exists():
        p["pause"].unlink()
        print("books_gun: пауза снята")
    else:
        print("books_gun: паузы не было")
    return 0


def cmd_verify(args) -> int:
    p = paths(gun_dir(args))
    q = read_json(p["queue"])
    if not q:
        raise SystemExit("books_gun: нет очереди")
    bad = 0
    for c in q["chunks"]:
        path = p["chunks"] / c["file"]
        if not path.is_file():
            print(f"НЕТ  {c['file']}")
            bad += 1
            continue
        data = path.read_bytes()
        if sha256_bytes(data) != c["sha256"] or len(data) != c["bytes"]:
            print(f"БИТ  {c['file']} (sha/bytes)")
            bad += 1
    print(f"books_gun: проверено {len(q['chunks'])} чанков, ошибок {bad}")
    return 0 if bad == 0 else 1


def cmd_reset(args) -> int:
    p = paths(gun_dir(args))
    if not args.yes:
        raise SystemExit("books_gun: reset требует --yes (архивирует очередь/логи, веса не трогает)")
    if not any(p[k].exists() for k in ("queue", "state", "runs", "chunks", "logs")):
        print("books_gun: нечего сбрасывать")
        return 0
    # веса читаем из state до архивирования, иначе state уже переехал
    st = read_json(p["state"], {}) or {}
    w = Path(st.get("weights") or DEFAULT_WEIGHTS)
    dst = archive_old(p)
    if args.with_weights and w.exists():
        target = dst / "weights"
        shutil.move(str(w), str(target))
        print(f"books_gun: веса -> {rel(target)}")
    print(f"books_gun: состояние -> {rel(dst)}")
    return 0


def cmd_plan(args) -> int:
    p = paths(gun_dir(args))
    q = read_json(p["queue"])
    if not q:
        raise SystemExit("books_gun: нет очереди")
    runs = [r for r in read_runs(p["runs"]) if r.get("status") == "ok"]
    avg = (sum(float(r["seconds"]) for r in runs) / len(runs)) if runs else None
    total = len(q["chunks"])
    total_chars = sum(c["chars"] for c in q["chunks"])
    print(f"books_gun: {total} чанков, {human(total_chars)} симв., "
          f"chunk_chars={q.get('chunk_chars')}, shuffle={q.get('shuffle')}")
    if avg:
        print(f"  среднее: {human_time(avg)}/чанк; весь проход ~{human_time(avg*total)}")
        print(f"  сессия {args.session_chunks} чанков ~{human_time(avg*args.session_chunks)}")
    else:
        print("  среднее неизвестно (ещё нет успешных прогонов)")
    left = total - int(read_json(p["state"], {}).get("next", 0))
    print(f"  осталось: {left} чанков")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="контролируемый книгомёт neiromantik")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(sp):
        sp.add_argument("--gun-dir", type=Path, default=None,
                        help="каталог состояния (по умолчанию kokan/books_gun)")

    sp = sub.add_parser("init", help="нарезать корпус и создать очередь")
    common(sp)
    sp.add_argument("--corpus", type=Path, default=DEFAULT_CORPUS)
    sp.add_argument("--chunk-chars", type=int, default=1_000_000)
    sp.add_argument("--shuffle", type=int, default=0, help="перемешать чанки (seed)")
    sp.add_argument("--weights", type=Path, default=DEFAULT_WEIGHTS)
    sp.add_argument("--epochs", type=int, default=5)
    sp.add_argument("--force", action="store_true")
    sp.add_argument("--dry-run", action="store_true")
    sp.set_defaults(func=cmd_init)

    sp = sub.add_parser("status", help="прогресс, веса, последние прогоны")
    common(sp)
    sp.set_defaults(func=cmd_status)

    sp = sub.add_parser("run", help="обучить следующие чанки")
    common(sp)
    sp.add_argument("--chunks", type=int, default=1, help="0 = до конца/паузы")
    sp.add_argument("--epochs", type=int, default=0, help="0 = из state (по умолчанию 5)")
    sp.add_argument("--minutes", type=float, default=0, help="бюджет времени, мин (0 = нет)")
    sp.add_argument("--weights", type=Path, default=None)
    sp.add_argument("--D", type=int, default=128)
    sp.add_argument("--Dff", type=int, default=256)
    sp.add_argument("--T", type=int, default=128)
    sp.add_argument("--taskset", default="", help="например 0,2,4,6,8,10,12,14")
    sp.add_argument("--ncpu", type=int, default=0)
    sp.add_argument("--snap", type=int, default=0)
    sp.add_argument("--keep", type=int, default=1)
    sp.add_argument("--no-verify", action="store_false", dest="verify")
    sp.add_argument("--dry-run", action="store_true")
    sp.set_defaults(func=cmd_run, verify=True)

    sp = sub.add_parser("pause", help="не начинать новые чанки")
    common(sp)
    sp.set_defaults(func=cmd_pause)

    sp = sub.add_parser("resume", help="снять паузу")
    common(sp)
    sp.set_defaults(func=cmd_resume)

    sp = sub.add_parser("verify", help="проверить sha256 чанков")
    common(sp)
    sp.set_defaults(func=cmd_verify)

    sp = sub.add_parser("reset", help="архивировать очередь/логи (веса по --with-weights)")
    common(sp)
    sp.add_argument("--yes", action="store_true")
    sp.add_argument("--with-weights", action="store_true")
    sp.set_defaults(func=cmd_reset)

    sp = sub.add_parser("plan", help="оценка времени")
    common(sp)
    sp.add_argument("--session-chunks", type=int, default=10)
    sp.set_defaults(func=cmd_plan)

    args = ap.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
