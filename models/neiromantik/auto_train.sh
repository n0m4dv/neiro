#!/bin/sh
# auto_train: циклическое дообучение nano чанками (fresh -> resume -> ...).
# Usage: sh models/neiromantik/auto_train.sh [--config FILE] [--plan]
#          [--chunks N|--once] [--D N] [--Dff N] [--T N] [data] [out_dir] [chunk_epochs]
#   --config F  : прочитать параметры из файла KEY=VALUE (см. conf.sh);
#                 должен идти первым, аргументы командной строки важнее
#   --plan      : только показать выбранную ёмкость/режим и выйти (без обучения)
#   --chunks N  : остановиться после N успешных чанков (0 = бесконечно, по умолчанию)
#   --once      : то же, что --chunks 1
#   --D/--Dff/--T : явная ёмкость (иначе выбирается по памяти и корпусу)
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NI="$ROOT/ni"
. "$ROOT/models/neiromantik/conf.sh"

if [ "${1:-}" = "--config" ]; then
  [ $# -ge 2 ] || { echo "auto_train: --config требует файл" >&2; exit 1; }
  conf_load "$2"
  shift 2
fi

PLAN=0
CHUNKS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --plan) PLAN=1; shift ;;
    --once) CHUNKS=1; shift ;;
    --chunks) [ $# -ge 2 ] || { echo "auto_train: --chunks требует N" >&2; exit 1; }; CHUNKS="$2"; shift 2 ;;
    --D) [ $# -ge 2 ] || { echo "auto_train: --D требует N" >&2; exit 1; }; ARG_D="$2"; shift 2 ;;
    --Dff|--DFF) [ $# -ge 2 ] || { echo "auto_train: --Dff требует N" >&2; exit 1; }; ARG_DFF="$2"; shift 2 ;;
    --T) [ $# -ge 2 ] || { echo "auto_train: --T требует N" >&2; exit 1; }; ARG_T="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "auto_train: неизвестный флаг $1" >&2; exit 1 ;;
    *) break ;;
  esac
done
if [ -n "${CONF_PLAN:-}" ] && [ "$PLAN" = "0" ]; then PLAN="$CONF_PLAN"; fi
if [ -z "${ARG_D:-}" ] && [ -n "${CONF_D:-}" ]; then ARG_D="$CONF_D"; fi
if [ -z "${ARG_DFF:-}" ] && [ -n "${CONF_DFF:-}" ]; then ARG_DFF="$CONF_DFF"; fi
if [ -z "${ARG_T:-}" ] && [ -n "${CONF_T:-}" ]; then ARG_T="$CONF_T"; fi
if [ "$CHUNKS" = "0" ] && [ -n "${CONF_CHUNKS:-}" ]; then CHUNKS="$CONF_CHUNKS"; fi
case "$CHUNKS" in ''|*[!0-9]*) echo "auto_train: --chunks должно быть числом" >&2; exit 1 ;; esac

DATA="${1:-${CONF_DATA:-$ROOT/models/neiromantik/data.txt}}"
OUT="${2:-${CONF_OUT:-$ROOT/kokan/weights/neiromantik}}"
CHUNK="${3:-${CONF_CHUNK:-50}}"

mkdir -p "$OUT"

# detect resources (portable, cgroup-aware best-effort)
CORES="$(nproc 2>/dev/null || echo 4)"
MEM_MB="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 4096)"
if [ -r /sys/fs/cgroup/memory.max ]; then
  cg="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)"
  case "$cg" in
    max) ;;
    *[!0-9]*) ;;
    *) cg_mb=$((cg/1024/1024)); [ "$cg_mb" -gt 0 ] && [ "$cg_mb" -lt "$MEM_MB" ] && MEM_MB="$cg_mb" ;;
  esac
fi

# Ёмкость: память — это лимит, а не рекомендация. На малом корпусе большая
# модель переобучается (см. TRAINING.md §4: 37k символов -> лучше 32/128/32).
# Поэтому берём меньшую из «по памяти» и «по объёму корпуса».
D=32; DFF=64; T=64
if [ "$MEM_MB" -ge 28000 ]; then D=512; DFF=2048; T=256
elif [ "$MEM_MB" -ge 14000 ]; then D=256; DFF=1024; T=192
elif [ "$MEM_MB" -ge 7000 ]; then D=128; DFF=512; T=128
elif [ "$MEM_MB" -ge 3500 ]; then D=64; DFF=256; T=64
fi
CHARS="$(wc -m < "$DATA" 2>/dev/null | tr -d ' ' || echo 0)"
case "$CHARS" in ''|*[!0-9]*) CHARS=0 ;; esac
CORPUS_CAP=""
if [ "$CHARS" -gt 0 ] && [ "$CHARS" -lt 60000 ]; then
  D=32; DFF=128; T=32; CORPUS_CAP="<60k"
elif [ "$CHARS" -gt 0 ] && [ "$CHARS" -lt 200000 ]; then
  D=64; DFF=256; T=64; CORPUS_CAP="<200k"
elif [ "$CHARS" -gt 0 ] && [ "$CHARS" -lt 500000 ]; then
  D=96; DFF=384; T=96; CORPUS_CAP="<500k"
fi
# явная ёмкость (--D/--Dff/--T или конфиг) важнее авто-выбора
CAP_SRC="auto"
if [ -n "${ARG_D:-}${ARG_DFF:-}${ARG_T:-}" ]; then CAP_SRC="explicit"; fi
if [ -n "${ARG_D:-}" ]; then D="$ARG_D"; fi
if [ -n "${ARG_DFF:-}" ]; then DFF="$ARG_DFF"; fi
if [ -n "${ARG_T:-}" ]; then T="$ARG_T"; fi
# limit chunk on constrained memory to avoid OOM during long runs
if [ "$MEM_MB" -lt 5000 ] && [ "$CHUNK" -gt 10 ]; then CHUNK=10; fi
# на малом корпусе полезна L2-регуляризация.
# Приоритет: CLI > конфиг > env > значение по умолчанию.
if [ -n "${CONF_WD:-}" ]; then NEIROMANTIK_WD="$CONF_WD"; fi
if [ -z "${NEIROMANTIK_WD:-}" ]; then NEIROMANTIK_WD=0.001; fi
export NEIROMANTIK_WD
# снимки для длинных прогонов: ckpt_<epoch> при улучшении раз в 50 эпох,
# храним 3 последних (защита от порчи/сбоя; best/ пишется и так)
if [ -n "${CONF_SNAP:-}" ]; then NEIROMANTIK_SNAP="$CONF_SNAP"; fi
if [ -n "${CONF_KEEP:-}" ]; then NEIROMANTIK_KEEP="$CONF_KEEP"; fi
if [ -z "${NEIROMANTIK_SNAP:-}" ]; then NEIROMANTIK_SNAP=50; fi
if [ -z "${NEIROMANTIK_KEEP:-}" ]; then NEIROMANTIK_KEEP=3; fi
export NEIROMANTIK_SNAP NEIROMANTIK_KEEP
if [ -n "${CONF_NCPU:-}" ]; then NEIRO_NCPU="$CONF_NCPU"; export NEIRO_NCPU; fi

echo "auto_train: cores=$CORES mem_mb=$MEM_MB chars=$CHARS cap=$CAP_SRC corpus_cap=${CORPUS_CAP:-none} D=$D DFF=$DFF T=$T wd=$NEIROMANTIK_WD snap=$NEIROMANTIK_SNAP keep=$NEIROMANTIK_KEEP chunk=$CHUNK chunks=$CHUNKS out=$OUT" >&2

MODE="new"
if [ -f "$OUT/Wf1a.nrw" ] && [ -f "$OUT/meta.txt" ]; then
  MODE="resume"
  echo "auto_train: found compatible checkpoint, resuming (arch from checkpoint)" >&2
fi

if [ "$PLAN" = "1" ]; then
  echo "auto_train_plan: mode=$MODE cap=$CAP_SRC D=$D DFF=$DFF T=$T wd=$NEIROMANTIK_WD snap=$NEIROMANTIK_SNAP keep=$NEIROMANTIK_KEEP chunk=$CHUNK chunks=$CHUNKS chars=$CHARS out=$OUT"
  exit 0
fi

i=0
done_chunks=0
while :; do
  i=$((i+1))
  echo "=== chunk $i mode=$MODE $(date -Is 2>/dev/null || date) ===" >&2
  rc=0
  if [ "$MODE" = "new" ]; then
    "$NI" "$ROOT/models/neiromantik/train.nr" "$DATA" "$CHUNK" "$OUT" new "$D" "$DFF" "$T" || rc=$?
    [ "$rc" -eq 0 ] && MODE="resume"
  else
    "$NI" "$ROOT/models/neiromantik/train.nr" "$DATA" "$CHUNK" "$OUT" resume || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    if [ "$CHUNKS" -gt 0 ]; then
      echo "auto_train: chunk failed rc=$rc, stopping (finite --chunks)" >&2
      exit "$rc"
    fi
    echo "auto_train: chunk failed rc=$rc, retrying in 5s" >&2
    sleep 5
  else
    done_chunks=$((done_chunks+1))
    if [ "$CHUNKS" -gt 0 ] && [ "$done_chunks" -ge "$CHUNKS" ]; then
      echo "auto_train: done, $done_chunks chunk(s)" >&2
      break
    fi
  fi
done
