#!/usr/bin/env bash
# tools/j1_best_watch.sh — гейт-наблюдатель J1e-40 по `best` (фаза 119: после
# резюма промежуточные epoch_N чекпоинты не пишутся, core-watch ослеп с ep11).
# На смену mtime $RUN/best: core-сweep на SMT core 1 (eval_nano1.sh,
# chainfix-matched генератор), строка -> $TSV (mtime,epoch,val_loss,dialog,
# math,enru_lm,enru_tool,mathbench). Завершение: процесс трейнера исчез.
set -uo pipefail
cd /home/sen4x/neiro || exit 1

RUN="${WATCH_RUN:-kokan/runs/unified_j1e_v1}"
TSV="${BEST_TSV:-/tmp/opencode/j1e_best_watch.tsv}"
LOG="${BEST_LOG:-/tmp/opencode/j1e_best_watch.log}"
TRAIN_PAT='train_v4_chainfix_rs[.]nr'

log(){ echo "$(date '+%F %T') $*" >> "$LOG"; }
[ -f "$TSV" ] || printf 'mtime\tepoch\tval_loss\tdialog\tmath\tenru_lm\tenru_tool\tmathbench\n' > "$TSV"
log "best-watch запущен (RUN=$RUN, SMT core 1)"

last=""
while pgrep -f "$TRAIN_PAT" > /dev/null; do
  cur=$(stat -c '%Y' "$RUN/best" 2>/dev/null || echo 0)
  if [ "$cur" != "$last" ] && [ "$cur" != "0" ]; then
    last="$cur"
    sleep 60   # дать best дописаться
    out=/tmp/opencode/j1e_best_sweep_$(date +%H%M%S).log
    taskset -c 1 env NEIRO_NCPU=1 NANO1_LM_GEN=tools/generate_kv_chainfix_matched.nr \
      bash tools/eval_nano1.sh "$RUN/best" > "$out" 2>&1
    dlg=$(grep 'corpus=dialog.core.txt pairs=118' "$out" | grep -o 'exact=[0-9]*' | cut -d= -f2)
    mth=$(grep 'corpus=mathanalysis.short.txt pairs=38' "$out" | grep -o 'exact=[0-9]*' | cut -d= -f2)
    enru=$(grep 'corpus=enru.core.txt pairs=214' "$out" | sed -n 1p | grep -o 'exact=[0-9]*' | cut -d= -f2)
    tool=$(grep 'corpus=enru.core.txt pairs=214' "$out" | sed -n 2p | grep -o 'exact=[0-9]*' | cut -d= -f2)
    mb=$(awk '/MATHBENCH accuracy/{for(i=1;i<NF;i++) if($i=="right=") v=$(i+1)} END{print v}' "$out")
    ep=$(grep -o 'epoch=[0-9]*' "$RUN/best/meta.txt" | head -1 | cut -d= -f2)
    vl=$(grep -o 'val_loss=[0-9.]*' "$RUN/best/meta.txt" | head -1 | cut -d= -f2)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$cur" "$ep" "$vl" "${dlg:-NA}" "${mth:-NA}" \
      "${enru:-NA}" "${tool:-NA}" "${mb:-NA}" >> "$TSV"
    log "best обновлён ep=$ep val=$vl: dialog=$dlg math=$mth enruLM=$enru tool=$tool mathbench=$mb"
  fi
  sleep 120
done
log "трейнер исчез -> BEST_WATCH_DONE"