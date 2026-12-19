#!/usr/bin/env bash
# tools/j1_crash_watch.sh — crash-watchdog J1e (2026-12-13, защита от
# внештатных ситуаций). При исчезновении процесса-трейнера автоматически
# возобновляет прогон через ПРОВЕРЕННЫЙ путь wrapper'а train_long_resume.sh
# (авто-резюм из best/latest epoch). Защиты от косячных циклов:
#   - сентинел плановой остановки: перед ручным kill выполнить
#       touch /tmp/opencode/j1_planned_stop
#     watchdog не будет мешать (окно 15 мин);
#   - лимит: >=3 авто-резюмов за 6ч -> ALERT в лог и молчание (ручное
#     вмешательство), чтобы не зациклиться на воспроизводимом краше.
# Лог: /tmp/opencode/j1_crash_watch.log; счётчик: /tmp/opencode/j1_crash_count
set -uo pipefail
cd /home/sen4x/neiro || exit 1

LOG=/tmp/opencode/j1_crash_watch.log
CNT=/tmp/opencode/j1_crash_count
SENT=/tmp/opencode/j1_planned_stop
TRAIN_PAT='train_v4_chainfix_rs[.]nr'
OUT=kokan/runs/unified_j1e_v1
EPOCHS="${J1_EPOCHS:-86}"   # целевая эпоха (2026-12-15: +6 по решению пользователя = 86)
IDS=kokan/ru_v02/unified_j1c_v1/ids.nrw
VAL=kokan/ru_v02/longctx_gen2048_v1/ids_val.nrw

log(){ echo "$(date '+%F %T') $*" >> "$LOG"; }
log "crash-watch запущен (cap 3/6ч, сентинел $SENT)"

while true; do
  if ! pgrep -f "$TRAIN_PAT" > /dev/null 2>&1; then
    if [ -f "$SENT" ] && [ $(( $(date +%s) - $(stat -c %Y "$SENT" 2>/dev/null || echo 0) )) -lt 900 ]; then
      sleep 300; continue   # плановая остановка — не мешаем
    fi
    now=$(date +%s)
    n=$( [ -f "$CNT" ] && awk -v c=$((now-21600)) '$1+0>c' "$CNT" | wc -l || echo 0 )
    if [ "$n" -ge 3 ]; then
      log "ALERT: >=3 авто-резюмов за 6ч — воспроизводимый краш? ручное вмешательство"
      sleep 3600; continue
    fi
    echo "$now" >> "$CNT"
    log "трейнер исчез — авто-резюм через wrapper (резюм #=$((n+1)) за 6ч)"
    setsid nohup env P_CPUS=0,2,4,6,8,10,12,14 NEIRO_NCPU=8 \
      NEIROMANTIK_TRAIN_SCRIPT=tools/train_v4_chainfix_rs.nr \
      NEIROMANTIK_LR_EFF=0.01 \
      bash tools/train_long_resume.sh "$OUT" "$IDS" "$VAL" "$EPOCHS" "$OUT/best" \
        2176 0.002 0.9 >> /tmp/opencode/j1e_train.log 2>&1 < /dev/null &
  fi
  sleep 120
done