#!/bin/bash
# chain_watchdog.sh — state-machine chain-прогона книг @W=32768 (10 сегментов).
# Запускается automation'ом каждые 15 мин (shell-action, без модели).
#
# Standing-правило (2026-12-16): пользователь НЕ гадает о статусе — репортит watchdog:
#   RUNNING -> heartbeat (pid/cpu/rss/win=N/103/ram_avail) в watchdog.log;
#   DEAD    -> авто-перезапуск того же сегмента (cap MAX_RELAUNCH, затем halted);
#   DONE    -> health-gate (val_loss конечен, ppl<=HALT_PPL) -> авто-запуск seg(NN+1)
#              (NN==10 -> CHAIN_DONE); значимые события -> wake сессии отчёта
#              через `opencode run --auto -s $WAKE_SESSION` (отчёт пользователю +
#              fail-fast оценка + ОБЯЗАТЕЛЬНЫЙ коммит docs по итогам сегмента).
# Memory-guard: ram_avail < MEM_WARN_GB -> WARNING; < MEM_CRIT_GB -> URGENT wake
#   (OOM убьёт strata-host первым: oom_score 1003 > ni 890 — ляжет локальная модель).
# Тест: WATCHDOG_DRY=1 CHAIN_DIR=... LOGDIR=... — без запусков/убийств/wake.
set -uo pipefail

REPO="${REPO:-/home/sen4x/neiro}"
CHAIN_DIR="${CHAIN_DIR:-$REPO/kokan/runs/babata_w32768_v1/chain}"
LOGDIR="${LOGDIR:-/tmp/opencode}"
STATE="$CHAIN_DIR/chain_state"
WLOG="$CHAIN_DIR/watchdog.log"
NSEG=10
MAX_RELAUNCH=3
HALT_PPL=500            # catastrophe-gate val ppl (stage-1a=823 garble -> halt)
MEM_WARN_GB=4
MEM_CRIT_GB=2
WAKE_SESSION="${WAKE_SESSION:-ses_da39d622affeD6gxDbiKyRE3lc}"
DRY="${WATCHDOG_DRY:-0}"

mkdir -p "$CHAIN_DIR"
ts() { date '+%F %T'; }
log() { echo "[$(ts)] $*" | tee -a "$WLOG"; }

wake() { # $1=prompt — fire-and-forget wake сессии отчёта
    log "WAKE: $1"
    [ "$DRY" = "1" ] && return 0
    ( cd /tmp/opencode && nohup timeout 3600 opencode run --auto -s "$WAKE_SESSION" "$1" >> "$WLOG" 2>&1 & )
}

NN=1; RELAUNCH=0; STATUS="running"
if [ -f "$STATE" ]; then IFS=: read -r NN RELAUNCH STATUS < "$STATE"; fi
save_state() { printf '%s:%s:%s\n' "$1" "$2" "$3" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }

NNP=$(printf '%02d' "$NN")
SEGLOG="$LOGDIR/chain_seg${NNP}.log"
BEST="$CHAIN_DIR/seg${NNP}/best/meta.txt"
RAMAV=$(free -g | awk '/^Mem:/{print $7}')
log "WD tick: seg=$NNP status=$STATUS relaunch=$RELAUNCH ram_avail=${RAMAV}G"

case "$STATUS" in
    done)    log "CHAIN_DONE — действий нет. Удалить automation + финальный отчёт+коммит."; exit 0 ;;
    halted*) log "CHAIN $STATUS — действий нет (нужно человеческое вмешательство)."; exit 0 ;;
esac

# --- memory guard (не зависит от состояния сегмента) ---
if [ "$RAMAV" -lt "$MEM_CRIT_GB" ]; then
    CPID=$(pgrep -f "train_babata_curr17.nr.*chain/seg${NNP}.nrw" | head -1)
    CRSS=$(ps -o rss= -p "$CPID" 2>/dev/null | tr -d ' ')
    wake "URGENT memory: ram_avail=${RAMAV}G (<${MEM_CRIT_GB}G), seg$NNP RSS=$(( ${CRSS:-0} / 1024 / 1024 ))G. OOM убьёт strata-host первым (oom_score 1003>890) — ляжет локальная модель и сессия. Реши: остановить seg$NNP (kill $CPID) или принять риск (swap). Тренд: /tmp/opencode/mem_watch.log"
elif [ "$RAMAV" -lt "$MEM_WARN_GB" ]; then
    log "WARNING: ram_avail=${RAMAV}G < ${MEM_WARN_GB}G — OOM-риск, см. /tmp/opencode/mem_watch.log"
fi

# --- завершён? (best/meta.txt пишется последним в best-блоке трейнера) ---
if [ -f "$BEST" ] && grep -qE 'V4 epoch= ?1([^0-9]|$)' "$SEGLOG" 2>/dev/null; then
    READ_VAL=$(python3 -c "
import re, math
try:
    txt = open('$SEGLOG').read()
    m = re.findall(r'val_loss=\s*([0-9.eE+-]+)', txt)
    v = float(m[-1]); print(f'{v:.4f} {math.exp(v):.1f}')
except Exception:
    print('PARSE_FAIL nan')
")
    VL=${READ_VAL% *}; PPL=${READ_VAL#* }
    if [ "$VL" = "PARSE_FAIL" ] || python3 -c "import sys; sys.exit(0 if $PPL > $HALT_PPL else 1)" 2>/dev/null; then
        save_state "$NN" "$RELAUNCH" "halted:health_ppl=$PPL"
        log "CHAIN_HALTED health: seg$NNP val_loss=$VL ppl=$PPL (gate<=$HALT_PPL)"
        wake "CHAIN HALTED: сегмент $NNP завершён с val ppl=$PPL > $HALT_PPL (катастрофа, тип stage-1a ppl=823)._DIAGNOZ: $SEGLOG. Отчитайся пользователю, предложи фикс (lr/replay/данные) до возобновления."
        exit 0
    fi
    log "SEG$NNP DONE: val_loss=$VL ppl=$PPL — health OK (gate<=$HALT_PPL)"
    if [ "$NN" -ge "$NSEG" ]; then
        save_state "$NN" 0 "done"
        wake "CHAIN_DONE: все $NSEG сегментов книг @W=32768 завершены. Собери сводный отчёт (val_loss/ppl по сегментам), прогони финальную оценку (needle + chainfix-гейты vs ep87 99/38/214), СДЕЛАЙ КОММИТ docs (start.md, neiro_plan/06_current_state.md, 04_decisions_log.md), удали watchdog-автоматизацию (automation.list -> delete)."
        exit 0
    fi
    NEXT=$(printf '%02d' "$((NN + 1))")
    if [ "$DRY" = "1" ]; then
        log "NEXT(dry): launch run_chain_seg.sh $NEXT (load=seg${NNP}/best)"
    else
        OUT=$(cd "$REPO" && tools/run_chain_seg.sh "$NEXT" 2>&1) && {
            save_state "$((NN + 1))" 0 "running"
            log "SEG$NEXT LAUNCHED: $OUT"
            wake "Сегмент $NNP завершён (val ppl=$PPL), сегмент $NEXT авто-запущен ($OUT). ОБЯЗАТЕЛЬНО: (1) fail-fast оценка seg$NNP — needle-проба + chainfix-гейты vs ep87 (99/38/214); при FAIL — останови chain (kill PID seg$NEXT, состояние halted) и отчитайся; (2) КОММИТ docs с результатами seg$NNP (start.md, neiro_plan/06_current_state.md, 04_decisions_log.md) — правило сохранения прогресса; (3) отчёт пользователю."
        } || {
            save_state "$NN" "$((RELAUNCH + 1))" "running"
            log "LAUNCH_FAILED seg$NEXT: $OUT — ретрай на следующем тике"
        }
    fi
    exit 0
fi

# --- жив? (точный паттерн; не доверять одному pgrep — затем ps -p) ---
PID=$(pgrep -f "train_babata_curr17.nr.*chain/seg${NNP}.nrw" | head -1)
if [ -n "$PID" ]; then
    CPU=$(ps -o pcpu= -p "$PID" | tr -d ' ')
    RSS=$(ps -o rss= -p "$PID" | tr -d ' ')
    WIN=$(grep -c 'win=' "$SEGLOG" 2>/dev/null || true)
    log "SEG$NNP RUNNING: pid=$PID cpu=${CPU}% rss=$((RSS / 1024 / 1024))G win=${WIN:-0}/103 ram_avail=${RAMAV}G"
    exit 0
fi

# --- мёртв, не завершён -> перезапуск того же сегмента ---
if [ "$RELAUNCH" -ge "$MAX_RELAUNCH" ]; then
    save_state "$NN" "$RELAUNCH" "halted:relaunch_limit"
    log "CHAIN_HALTED: seg$NNP мёртв $RELAUNCH раз (cap $MAX_RELAUNCH) — диагностика: tail -30 $SEGLOG; dmesg | grep -i oom"
    wake "CHAIN HALTED: сегмент $NNP мёртв $RELAUNCH раз подряд (лимит перезапусков). Про диагностику: tail $SEGLOG, dmesg oom, ps. Отчитайся пользователю."
    exit 0
fi
if [ "$DRY" = "1" ]; then
    log "RELAUNCH(dry): seg$NNP attempt $((RELAUNCH + 1))/$MAX_RELAUNCH"
else
    OUT=$(cd "$REPO" && tools/run_chain_seg.sh "$NNP" 2>&1) && {
        save_state "$NN" "$((RELAUNCH + 1))" "running"
        log "SEG$NNP RELAUNCHED (attempt $((RELAUNCH + 1))/$MAX_RELAUNCH): $OUT"
        wake "Сегмент $NNP был мёртв (отключение электричества/краш?) — авто-перезапуск (attempt $((RELAUNCH + 1))/$MAX_RELAUNCH): $OUT. Прогресс сохранён (load=пред. best/ или load_blk). Отчитайся пользователю о статусе."
    } || log "RELAUNCH_FAILED seg$NNP: $OUT"
fi
exit 0