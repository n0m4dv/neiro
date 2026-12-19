#!/usr/bin/env bash
# tools/chainfix_gate_watch.sh — гейт-наблюдатель прогона
# (по умолчанию kokan/runs/longctx_c1024_chainfix_v1; переопределяется
#  через WATCH_RUN/WATCH_TSV/WATCH_LOG/WATCH_SEEN/WATCH_LOCK/
#  WATCH_OUTPREFIX/WATCH_TRAIN_PAT — так следит и за rs_v1).
#
# На каждый НОВЫЙ завершённый чекпоинт (epoch_*, затем best) меряет
# exact@512,1024 рантаймом generate_kv_chainfix.nr на E-ядре (taskset 16).
# P-пул не трогается. Строки -> $WATCH_TSV.
# Завершение: процесс трейнера исчез И все чекпоинты обработаны
# -> WATCHER_DONE в логе.
set -uo pipefail
cd /home/sen4x/neiro || exit 1

RUN="${WATCH_RUN:-kokan/runs/longctx_c1024_chainfix_v1}"
DISTANCES="${WATCH_DISTANCES:-512,1024}"
TSV="${WATCH_TSV:-/tmp/opencode/chainfix_gate_watch.tsv}"
LOG="${WATCH_LOG:-/tmp/opencode/chainfix_gate_watch.log}"
SEEN="${WATCH_SEEN:-/tmp/opencode/chainfix_watch_seen}"
OUTPREFIX="${WATCH_OUTPREFIX:-/tmp/opencode/chainfix_gate}"
TRAIN_PAT="${WATCH_TRAIN_PAT:-train_v4_chainfix\.nr}"
LOCKF="${WATCH_LOCK:-/tmp/opencode/chainfix_watch.lock}"

exec 9>"$LOCKF"
flock -n 9 || { echo "chainfix-watch: второй экземпляр уже работает" >&2; exit 1; }

log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

[ -f "$TSV" ] || printf 'epoch\tdistance\texact\tprefix\tseconds\ttokens\n' > "$TSV"
touch "$SEEN"
log "watcher запущен (RUN=$RUN, E-ядро 16, distances $DISTANCES)"

while :; do
    need_more=0
    for ck in "$RUN"/epoch_* "$RUN"/best; do
        [ -d "$ck" ] || continue
        name=$(basename "$ck")
        grep -qx "$name" "$SEEN" 2>/dev/null && continue
        # meta.txt пишется последним — маркер завершённости чекпоинта
        [ -f "$ck/meta.txt" ] || { need_more=1; continue; }
        echo "$name" >> "$SEEN"
        log "чекпоинт $name: эвал @$DISTANCES (chainfix runtime)"
        out="${OUTPREFIX}_${name}.tsv"
        taskset -c 16 env NEIRO_NCPU=1 python3 tools/longctx_eval.py "$ck" \
            --distances "$DISTANCES" --script generate_kv_chainfix.nr \
            --compact --no-v2 --out "$out" >> "$LOG" 2>&1
        rc=$?
        if [ -f "$out" ]; then
            # eval пишет CSV (csv.DictWriter, запятая; answer — последнее поле,
            # поля 1-7 от кавычек не страдают): distance,gen,tokens,bytes,seconds,exact,prefix,answer
            awk -F',' -v ep="$name" 'NR>1 && $2=="kv" {gsub(/\r/,"");print ep"\t"$1"\t"$6"\t"$7"\t"$5"\t"$3}' "$out" >> "$TSV"
        fi
        log "чекпоинт $name: эвал готов rc=$rc"
    done
    if ! pgrep -f "$TRAIN_PAT" >/dev/null 2>&1 && [ "$need_more" -eq 0 ]; then
        log "обучение завершено, все чекпоинты обработаны"
        break
    fi
    sleep 120
done
log "WATCHER_DONE"