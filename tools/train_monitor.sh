#!/bin/sh
# tools/train_monitor.sh — лёгкий монитор прогона обучения neiromantik.
# Отслеживает активность процесса, прогресс (log/meta), падение/завершение
# и пишет статус + оповещения (alerts). Не вмешивается в обучение.
#
# Usage:
#   sh tools/train_monitor.sh --name books \
#     --pgrep 'train.nr.*neiromantik-books' \
#     --log /tmp/opencode/nano_books_long.log \
#     --meta kokan/weights/neiromantik-books/best/meta.txt \
#     --target 33 --interval 30 \
#     --status /tmp/opencode/train_books.status \
#     --alerts /tmp/opencode/train_books.alerts.log
#
# Можно запустить на E-ядрах: taskset -c 16-17 sh tools/train_monitor.sh ...
# Остановить: kill <PID монитора> (пишется в status).

set -eu

NAME="train"
PGREP=""
PID=""
LOGF=""
META=""
TARGET=""
INTERVAL=30
STATUS="/tmp/opencode/train_monitor.status"
ALERTS="/tmp/opencode/train_monitor.alerts.log"
STALL_SECS=600

while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME=$2; shift 2;;
    --pgrep) PGREP=$2; shift 2;;
    --pid) PID=$2; shift 2;;
    --log) LOGF=$2; shift 2;;
    --meta) META=$2; shift 2;;
    --target) TARGET=$2; shift 2;;
    --interval) INTERVAL=$2; shift 2;;
    --status) STATUS=$2; shift 2;;
    --alerts) ALERTS=$2; shift 2;;
    --stall-secs) STALL_SECS=$2; shift 2;;
    -h|--help)
      sed -n '2,20p' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

mkdir -p "$(dirname "$STATUS")" "$(dirname "$ALERTS")" 2>/dev/null || true

ts() { date '+%Y-%m-%d %H:%M:%S'; }

alert() {
  msg="[$(ts)] [$NAME] $*"
  echo "$msg" >> "$ALERTS"
  echo "$msg"
}

meta_num() {
  # best/meta.txt может содержать литералы \n
  [ -f "$1" ] || { echo ""; return; }
  sed 's/\\n/\n/g' "$1" 2>/dev/null | sed -n "s/^${2}=//p" | head -1 | tr -d '\r'
}

log_mtime() { [ -f "$1" ] && stat -c %Y "$1" 2>/dev/null || echo 0; }
log_size()  { [ -f "$1" ] && stat -c %s "$1" 2>/dev/null || echo 0; }

is_running() {
  if [ -n "$PID" ]; then
    kill -0 "$PID" 2>/dev/null
    return $?
  fi
  if [ -n "$PGREP" ]; then
    pgrep -af "$PGREP" 2>/dev/null | grep -v 'train_monitor.sh' | grep -v 'finish_and_merge_books' | grep -v 'pgrep' >/dev/null 2>&1
    return $?
  fi
  return 1
}

running_pid() {
  if [ -n "$PID" ]; then echo "$PID"; return; fi
  if [ -n "$PGREP" ]; then
    pgrep -af "$PGREP" 2>/dev/null | grep -v 'train_monitor.sh' | grep -v 'finish_and_merge_books' | grep -v 'pgrep' | awk '{print $1}' | head -1
    return
  fi
  echo ""
}

LAST_EPOCH=""
LAST_MTIME=0
LAST_SIZE=0
LAST_STATE=""
SEEN_RUNNING=0

alert "monitor start (interval=${INTERVAL}s target=${TARGET:-none} log=${LOGF:-none} meta=${META:-none})"

while :; do
  NOW=$(date +%s)
  ER=""; BL=""; BV=""; BE=""
  if [ -n "$META" ] && [ -f "$META" ]; then
    ER=$(meta_num "$META" epoch_run)
    BL=$(meta_num "$META" val_loss)
    BV=$(meta_num "$META" V)
    BE=$(meta_num "$META" best_epoch)
  fi
  MT=$(log_mtime "$LOGF")
  SZ=$(log_size "$LOGF")
  RP=$(running_pid)
  ET=""; CPU=""; MEM=""
  if [ -n "$RP" ]; then
    ET=$(ps -p "$RP" -o etime= 2>/dev/null | tr -d ' ' || true)
    CPU=$(ps -p "$RP" -o pcpu= 2>/dev/null | tr -d ' ' || true)
    MEM=$(ps -p "$RP" -o pmem= 2>/dev/null | tr -d ' ' || true)
  fi

  if is_running; then
    SEEN_RUNNING=1
    STATE="RUNNING"
    if [ "$MT" -gt "$LAST_MTIME" ] || [ "$SZ" -gt "$LAST_SIZE" ]; then
      STATE="PROGRESS"
      LAST_MTIME=$MT; LAST_SIZE=$SZ
    else
      # no log growth
      if [ "$MT" -gt 0 ] && [ $((NOW - MT)) -ge "$STALL_SECS" ]; then
        STATE="STALE"
      fi
    fi
  else
    if [ "$SEEN_RUNNING" -eq 1 ] || [ -n "$ER" ]; then
      # exited
      reached=0
      if [ -n "$TARGET" ] && [ -n "$ER" ]; then
        case "$ER" in ''|*[!0-9]*) ;; *) [ "$ER" -ge "$TARGET" ] && reached=1 ;; esac
      fi
      if [ "$reached" -eq 1 ]; then
        STATE="EXITED_TARGET"
      else
        STATE="EXITED_EARLY"
      fi
    else
      STATE="NOT_RUNNING"
    fi
  fi

  # alerts on transitions/changes
  reached_now=0
  if [ -n "$TARGET" ] && [ -n "$ER" ]; then
    case "$ER" in ''|*[!0-9]*) ;; *) [ "$ER" -ge "$TARGET" ] && reached_now=1 ;; esac
  fi
  if [ -n "$ER" ] && [ "$ER" != "$LAST_EPOCH" ]; then
    alert "progress: epoch_run=$ER best_epoch=${BE:-?} val_loss=${BL:-?} V=${BV:-?}"
    if [ "$reached_now" -eq 1 ]; then
      alert "milestone: target ${TARGET} reached (epoch_run=$ER) — process may still be running until chunk end"
    fi
    LAST_EPOCH=$ER
  fi
  if [ "$STATE" != "$LAST_STATE" ]; then
    case "$STATE" in
      RUNNING|PROGRESS) alert "status=$STATE pid=${RP:-?} etime=${ET:-?} cpu=${CPU:-?}% mem=${MEM:-?}%";;
      STALE) alert "ALERT status=STALE no log growth for >=${STALL_SECS}s (pid=${RP:-?} etime=${ET:-?})";;
      EXITED_TARGET) alert "status=EXITED_TARGET reached target=${TARGET} epoch_run=${ER:-?} val_loss=${BL:-?}";;
      EXITED_EARLY) alert "ALERT status=EXITED_EARLY process ended before target=${TARGET:-?} epoch_run=${ER:-?} val_loss=${BL:-?} (possible crash/OOM; check log, resume from best if needed)";;
      NOT_RUNNING) alert "status=NOT_RUNNING (no active process detected yet)";;
    esac
    LAST_STATE=$STATE
  fi
  # periodic stale reminder while stale
  if [ "$STATE" = "STALE" ] && [ $((NOW % (STALL_SECS>0?STALL_SECS:600))) -lt "$INTERVAL" ]; then
    alert "ALERT still STALE (pid=${RP:-?} etime=${ET:-?} mem=${MEM:-?}%)"
  fi

  cat > "$STATUS" <<EOF
name=$NAME
ts=$(ts)
state=$STATE
pid=${RP}
etime=${ET}
cpu_pct=${CPU}
mem_pct=${MEM}
epoch_run=${ER}
best_epoch=${BE}
val_loss=${BL}
V=${BV}
log=${LOGF}
log_mtime=${MT}
log_size=${SZ}
target=${TARGET}
monitor_pid=$$
EOF

  # stop after terminal exit states? keep running to notice restarts? better keep running unless target reached
  if [ "$STATE" = "EXITED_TARGET" ]; then
    alert "monitor stop (target reached)"
    exit 0
  fi

  sleep "$INTERVAL"
done
