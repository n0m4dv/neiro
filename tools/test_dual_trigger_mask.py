#!/usr/bin/env python3
"""Тест dual-trigger ANSWER_ONLY-маски (фаза 91, option 1).

Зеркало train-цикла tools/train_v4_chainfix_rs.nr (ANSWER_ONLY=1, строки
with seen_nl/trig/M): позиция ti маскируется, если её цель (следующий токен)
не-пад и от триггера (511 или 10) в потоке ещё не «прошли».

Проверки:
  A. Обратная совместимость: на compact longctx-корпусах (focus ids.nrw,
     mini_ids.nrw) dual-trigger маска (511|10) побитово равна маске
     nl_id=511-only — токен 10 там встречается только после 511.
  B. Фикс работает: на synthetic core-окнах всех 370 реальных пар
     (dialog/math/enru, кодировка prep_task_bpe) маска nl_id=511-only пуста
     (именно поэтому core стирался), а dual-trigger маска непуста, начинается
     с позиции «предсказание триггера» и непрерывна до конца контента.
  C. Joint-корпус (если построен): все окна с непустой dual-маской; ровно
     370 core-окон (без 511) и 957 compact-окон; core-окна равномерно
     распределены (зазор ≤ 6 окон).
  D. Исходник трейнера содержит dual-trigger (nl_id2 = 10, оба if).

Usage: python3 tools/test_dual_trigger_mask.py
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import encode_bpe  # noqa: E402
from prep_task_bpe import (BPE_OFFSET, NL_ID, PAD_ID, load_pairs,  # noqa: E402
                           read_nrw1_column)

ROOT = Path(__file__).resolve().parent.parent
W = 1152
FOCUS = ROOT / "kokan/ru_v02/longctx_c1024_focus_v1/ids.nrw"
MINI = ROOT / "kokan/runs/chainfix_v1/mini_ids.nrw"
JOINT = ROOT / "kokan/ru_v02/joint_replay_v1/ids.nrw"
TRAINER = ROOT / "tools/train_v4_chainfix_rs.nr"
CORE_FILES = [
    ROOT / "models/neiromantik/dialog.core.txt",
    ROOT / "models/neiromantik/mathanalysis.short.txt",
    ROOT / "models/neiromantik/enru.core.txt",
]
MERGES = ROOT / "kokan/ru_v02/ids/merges.txt"


def masked_positions(ids: list[int], width: int, triggers: tuple[int, ...],
                     bpe_offset: int = BPE_OFFSET, pad_id: int = PAD_ID,
                     ) -> list[list[int]]:
    """Зеркало train-цикла: список маскированных позиций для каждого окна."""
    ntext = len(ids)
    nwin = ntext // width
    out = []
    for wi in range(nwin):
        st = wi * width
        seen_nl = 0
        M: list[int] = []
        for ti in range(width):
            nx = st + ti + 1
            if nx >= ntext:
                nx = ntext - 1
            rawn = ids[nx] - bpe_offset
            if rawn in triggers:
                if seen_nl == 0:
                    seen_nl = 1
            if rawn != pad_id:
                if seen_nl == 1:
                    M.append(ti)
        out.append(M)
    return out


def check_a_backcompat() -> int:
    """Compact-корпуса: dual-маска == 511-only маска (маска не меняется)."""
    n = 0
    for path in (FOCUS, MINI):
        if not path.exists():
            print(f"  SKIP {path.name}: нет файла")
            continue
        ids = [int(v) for v in read_nrw1_column(path)]
        dual = masked_positions(ids, W, (511, NL_ID))
        single = masked_positions(ids, W, (511,))
        for wi, (a, b) in enumerate(zip(dual, single)):
            if a != b:
                raise SystemExit(
                    f"FAIL A: {path.name} окно {wi}: dual != 511-only "
                    f"({len(a)} vs {len(b)} позиций)")
        n += len(dual)
    print(f"  OK A: {n} compact-окон, dual == 511-only побитово")
    return n


def check_b_core_fix() -> int:
    """Core-окна: 511-only пуста, dual непуста и начинается с триггера."""
    merges = [tuple(map(int, line.split()))
              for line in MERGES.read_text(encoding="ascii").splitlines()
              if line.strip()]
    n = 0
    for path in CORE_FILES:
        pairs = load_pairs(path)
        for pi, (q, a) in enumerate(pairs):
            qids = encode_bpe((q + "\n").encode("utf-8"), merges)
            if not qids or qids[-1] != NL_ID:
                qids = qids + [NL_ID]
            aids = encode_bpe((a + "\n").encode("utf-8"), merges)
            ids = qids + aids
            if len(ids) > W:
                raise SystemExit(f"FAIL B: {path.name} пара {pi} > W")
            window = ids + [PAD_ID] * (W - len(ids))
            trig_pos = window.index(NL_ID)  # первый явный триггер
            single = masked_positions([BPE_OFFSET + t for t in window], W, (511,))
            if single[0]:
                raise SystemExit(
                    f"FAIL B: {path.name} пара {pi}: 511-only маска непуста — "
                    "неожиданно (в core-окнах нет 511)")
            dual = masked_positions([BPE_OFFSET + t for t in window], W, (511, NL_ID))
            M = dual[0]
            if not M:
                raise SystemExit(f"FAIL B: {path.name} пара {pi}: dual-маска пуста")
            if M[0] != trig_pos - 1:
                raise SystemExit(
                    f"FAIL B: {path.name} пара {pi}: маска начинается с {M[0]}, "
                    f"ожидался триггер-1 {trig_pos - 1}")
            last_content = max(i for i, t in enumerate(window) if t != PAD_ID)
            expected = list(range(trig_pos - 1, last_content))
            if M != expected:
                raise SystemExit(
                    f"FAIL B: {path.name} пара {pi}: маска не равна ожидаемой "
                    f"непрерывной [trig-1 .. last_content)")
            n += 1
    print(f"  OK B: {n} core-пар — 511-only пуста, dual = [trig-1..контент]")
    return n


def check_c_joint() -> int:
    """Joint-корпус: структура, непустые маски, равномерность core-окон."""
    if not JOINT.exists():
        print("  SKIP C: joint-корпус ещё не построен")
        return 0
    ids = [int(v) for v in read_nrw1_column(JOINT)]
    if len(ids) % W:
        raise SystemExit("FAIL C: ids не кратен W")
    nwin = len(ids) // W
    dual = masked_positions(ids, W, (511, NL_ID))
    empty = [wi for wi, M in enumerate(dual) if not M]
    if empty:
        raise SystemExit(f"FAIL C: окна с пустой dual-маской: {empty[:5]}")
    raws_by_win = [[v - BPE_OFFSET for v in ids[wi * W:(wi + 1) * W]]
                   for wi in range(nwin)]
    core_wins = [wi for wi, raws in enumerate(raws_by_win) if 511 not in raws]
    compact_wins = [wi for wi, raws in enumerate(raws_by_win) if 511 in raws]
    if len(core_wins) != 370 or len(compact_wins) != 957:
        raise SystemExit(f"FAIL C: core={len(core_wins)} compact={len(compact_wins)}, "
                         "ожидалось 370/957")
    for wi in core_wins:
        raws = raws_by_win[wi]
        if NL_ID not in raws:
            raise SystemExit(f"FAIL C: core-окно {wi} без триггера 10")
    gaps = [b - a for a, b in zip(core_wins, core_wins[1:])]
    if gaps and max(gaps) > 6:
        raise SystemExit(f"FAIL C: зазор между core-окнами {max(gaps)} > 6")
    print(f"  OK C: {nwin} окон (370 core + 957 compact), маски непусты, "
          f"max-зазор core {max(gaps) if gaps else 0}")
    return nwin


def check_d_trainer_source() -> None:
    src = TRAINER.read_text(encoding="utf-8")
    if "let nl_id2 = 10" not in src:
        raise SystemExit("FAIL D: в трейнере нет nl_id2 = 10")
    if src.count("if rawn == nl_id2") != 1:
        raise SystemExit("FAIL D: нет проверки rawn == nl_id2")
    if "if rawn == nl_id\n" not in src:
        raise SystemExit("FAIL D: потеряна исходная проверка rawn == nl_id")
    print("  OK D: трейнер содержит dual-trigger (511 ИЛИ 10)")


def main() -> int:
    print("TEST_DUAL_TRIGGER_MASK:")
    check_a_backcompat()
    check_b_core_fix()
    check_c_joint()
    check_d_trainer_source()
    print("TEST_DUAL_TRIGGER_MASK OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
