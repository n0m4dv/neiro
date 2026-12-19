#!/usr/bin/env bash
# tools/train_v4_resume.sh — task-imprint с продолжением из последнего best.
#
# Если OUT/best/meta.txt уже есть, training стартует из него с NEIROMANTIK_RESUME=1
# и оптимайзер-буферами best-эпохи. Если best_epoch уже >= EPOCHS, скрипт
# ничего не трогает и возвращает 0 (иначе пустой прогон записал бы val_loss=inf
# поверх хороших весов). P-ядра берутся из tools/profile.sh.
#
# Usage:
#   NEIROMANTIK_LR_EFF=0.2 NEIROMANTIK_TRAIN_ONLY=Wh \
#   tools/train_v4_resume.sh OUT_DIR IDS VAL_IDS EPOCHS [BASE] [W] [ETA] [MOM]
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

OUT="${1:?нужен OUT_DIR}"
IDS="${2:-kokan/ru_v02/tasks_dlg15/ids.nrw}"
VAL="${3:-kokan/ru_v02/tasks_dlg15/ids_val.nrw}"
EPOCHS="${4:-200}"
BASE="${5:-kokan/weights/neiromantik-1.5-book-lm}"
W="${6:-128}"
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
    # v0.7.0.2: старые/прерванные прогоны могли умереть до первого сброса
    # best. Периодический epoch_N содержит веса И momentum-буферы, поэтому
    # продолжаем с последнего такого чекпоинта, а не с базовой модели.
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
        echo "V4 RESUME: уже пройдено epoch=$done_epochs >= $EPOCHS, пропуск"
        exit 0
    fi
fi

P_CPUS="${P_CPUS:-$(sh tools/profile.sh | sed -n 's/^profile_p: cpus=\([^ ]*\).*/\1/p' | head -1)}"
P_N="${NEIRO_NCPU:-$(sh tools/profile.sh | sed -n 's/^profile_p: cpus=[^ ]* n=\([0-9]*\).*/\1/p' | head -1)}"
[ -n "$P_CPUS" ] || P_CPUS=0
[ -n "$P_N" ] || P_N=1

mkdir -p "$OUT" || exit 1
echo "V4 RESUME: load=$LOAD resume=$RESUME epochs=$EPOCHS cpus=$P_CPUS/$P_N"
exec taskset -c "$P_CPUS" env \
    NEIRO_NCPU="$P_N" \
    NEIROMANTIK_RESUME="$RESUME" \
    ./ni models/neiromantik/train_v4.nr \
    "$IDS" "$VAL" "$EPOCHS" "$OUT" "$LOAD" "$W" "$ETA" "$MOM"
