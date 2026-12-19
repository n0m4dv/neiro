#!/usr/bin/env bash
# tools/train_long_resume.sh — долгий контекст: тот же train_v4, но nl_id=511
# (в compact-корпусе `\nОтвет:` — один BPE-токен) и удлинённая Pp из весов.
#
# ВАЖНО: скрипт и веса лежат в /tmp/opencode; канонические
# models/neiromantik/train_v4.nr и kokan/weights/... не перезаписываются.
#
# Usage: tools/train_long_resume.sh OUT_DIR IDS VAL_IDS EPOCHS BASE_DIR W [ETA] [MOM]
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

OUT="${1:?нужен OUT_DIR}"
IDS="${2:?нужны ids.nrw}"
VAL="${3:?нужны ids_val.nrw}"
EPOCHS="${4:-10}"
BASE="${5:?нужен BASE_DIR с Pp.nrw>=W}"
W="${6:-2176}"
ETA="${7:-0.02}"
MOM="${8:-0.9}"

LOAD="$BASE"
RESUME=0
SRC_META=""
if [ -f "$OUT/best/meta.txt" ]; then
    SRC_META="$OUT/best/meta.txt"
    LOAD="$OUT/best"
    RESUME=1
else
    latest=$(find "$OUT" -maxdepth 1 -type d -name 'epoch_*' 2>/dev/null \
        | sed 's/.*epoch_//' | grep -E '^[0-9]+$' | sort -n | tail -1)
    if [ -n "$latest" ] && [ -f "$OUT/epoch_$latest/meta.txt" ]; then
        SRC_META="$OUT/epoch_$latest/meta.txt"
        LOAD="$OUT/epoch_$latest"
        RESUME=1
    fi
fi
if [ -n "$SRC_META" ]; then
    done_epochs=$(sed -n 's/.*best_epoch=\([0-9][0-9]*\).*/\1/p' "$SRC_META" | head -1)
    if [ -z "$done_epochs" ]; then
        done_epochs=$(sed -n 's/.*epoch=\([0-9][0-9]*\).*/\1/p' "$SRC_META" | head -1)
    fi
    if [ -n "$done_epochs" ] && [ "$done_epochs" -ge "$EPOCHS" ] 2>/dev/null; then
        echo "LONG RESUME: уже пройдено epoch=$done_epochs >= $EPOCHS, пропуск"
        exit 0
    fi
fi

P_CPUS="${P_CPUS:-0,2,4,6,8,10}"
P_N="${NEIRO_NCPU:-6}"
TRAIN_SCRIPT="${NEIROMANTIK_TRAIN_SCRIPT:-tools/train_v4_long.nr}"

mkdir -p "$OUT" || exit 1
echo "LONG RESUME: load=$LOAD resume=$RESUME epochs=$EPOCHS W=$W cpus=$P_CPUS/$P_N script=$TRAIN_SCRIPT"
exec taskset -c "$P_CPUS" env \
    NEIRO_NCPU="$P_N" P_CPUS="$P_CPUS" \
    NEIROMANTIK_RESUME="$RESUME" \
    NEIROMANTIK_ANSWER_ONLY=1 NEIROMANTIK_PICK="${NEIROMANTIK_PICK:-last}" \
    NEIROMANTIK_LR_EFF="${NEIROMANTIK_LR_EFF:-0.1}" \
    NEIROMANTIK_SAVE_EVERY=1 NEIROMANTIK_DECAY=1.0 \
    "${NI_BIN:-./ni}" "$TRAIN_SCRIPT" \
    "$IDS" "$VAL" "$EPOCHS" "$OUT" "$LOAD" "$W" "$ETA" "$MOM"
