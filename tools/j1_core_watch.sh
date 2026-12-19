#!/usr/bin/env bash
# tools/j1_core_watch.sh — core-гейт-наблюдатель unified-прогона J1 (фаза 108).
# На каждый НОВЫЙ epoch_* чекпоинт меряет core-гейты на SMT core 1
# (NEIRO_NCPU=1), канон-генератор chainfix (NANO1_LM_GEN=
# tools/generate_kv_chainfix_matched.nr — методология фазы 91). P-пул не трогает.
# Строки -> $CORE_TSV (epoch, dialog, math, enru_lm, enru_tool, mathbench).
# ВАЖНО: enru_tool меряется generate_v3.nr (E-ветка, детерминированная) — на
# chainfix-весах НЕВалиден как capability-сигнал, только инвентарная строка.
# Завершение: процесс трейнера исчез -> CORE_WATCH_DONE.
set -uo pipefail
cd /home/sen4x/neiro || exit 1

RUN="${WATCH_RUN:-kokan/runs/unified_j1_v1}"
TSV="${CORE_TSV:-/tmp/opencode/j1_core_watch.tsv}"
LOG="${CORE_LOG:-/tmp/opencode/j1_core_watch.log}"
SEEN="${CORE_SEEN:-/tmp/opencode/j1_core_seen}"
TRAIN_PAT='train_v4_chainfix_rs\.nr'
LOCKF="${CORE_LOCK:-/tmp/opencode/j1_core_watch.lock}"

exec 9>"$LOCKF"
flock -n 9 || { echo "core-watch: второй экземпляр уже работает" >&2; exit 1; }
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

[ -f "$TSV" ] || printf 'epoch\tdialog\tmath\tenru_lm\tenru_tool\tmathbench\n' > "$TSV"
touch "$SEEN"
log "core-watch запущен (RUN=$RUN, SMT core 1, chainfix-matched)"

while :; do
    for ck in "$RUN"/epoch_*; do
        [ -d "$ck" ] || continue
        name=$(basename "$ck")
        grep -qx "$name" "$SEEN" 2>/dev/null && continue
        # meta.txt пишется последним — маркер завершённости чекпоинта
        [ -f "$ck/meta.txt" ] || continue
        echo "$name" >> "$SEEN"
        log "чекпоинт $name: core-сweep (SMT 1, ~15-20 мин)"
        # префикс из имени RUN — иначе параллельные прогоны затирают логи друг друга
        out="/tmp/opencode/core_${RUN##*/}_${name}.log"
        NANO1_LM_GEN=tools/generate_kv_chainfix_matched.nr \
            taskset -c 1 env NEIRO_NCPU=1 \
            bash tools/eval_nano1.sh "$ck" > "$out" 2>&1
        dlg=$(grep 'PAIR_EVAL_BPE corpus=dialog.core.txt' "$out" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
        mth=$(grep 'PAIR_EVAL_BPE corpus=mathanalysis' "$out" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
        enru=$(grep 'PAIR_EVAL_BPE corpus=enru.core.txt' "$out" | grep -o 'exact=[0-9]*' | head -1 | cut -d= -f2)
        tool=$(grep 'PAIR_EVAL_BPE corpus=enru.core.txt' "$out" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
        mb=$(grep 'MATHBENCH accuracy' "$out" | grep -o 'right= *[0-9]*' | head -1 | grep -o '[0-9]*$')
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "${dlg:-?}" "${mth:-?}" \
            "${enru:-?}" "${tool:-?}" "${mb:-?}" >> "$TSV"
        log "чекпоинт $name: dialog=$dlg math=$mth enruLM=$enru tool=$tool mathbench=$mb"
    done
    if ! pgrep -f "$TRAIN_PAT" >/dev/null 2>&1; then
        log "обучение завершено — core-watch закрывается"
        break
    fi
    sleep 120
done
log "CORE_WATCH_DONE"