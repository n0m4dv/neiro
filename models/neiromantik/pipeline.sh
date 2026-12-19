#!/bin/sh
# pipeline: inbox -> corpus (ingest) -> [clean] -> finite train(resume) -> info/registry.
# Usage: sh models/neiromantik/pipeline.sh [--config FILE] [--no-ingest] [--clean]
#                                          [--force] [--plan] [--chunks N]
#                                          [data] [out_dir] [chunk_epochs]
#   --config F  : прочитать параметры из файла KEY=VALUE (см. conf.sh);
#                 должен идти первым, аргументы командной строки важнее
#   --no-ingest : не трогать inbox (только обучение)
#   --clean     : обучить на очищенной копии корпуса (kokan/data.clean.txt), не меняя исходник
#   --force     : обучать даже если корпус не менялся с прошлого успешного запуска
#   --plan      : показать, что будет сделано (ingest/clean/ёмкость), и выйти
#   --chunks N  : число чанков обучения (по умолчанию 1; 0 = бесконечно)
# Если корпус не менялся (sha256), обучение пропускается — это делает цикл
# безопасным для cron/повторных запусков. Хэш хранится в <out_dir>/pipeline.sha.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NI="$ROOT/ni"
BASE="$ROOT/models/neiromantik"
. "$BASE/conf.sh"
INBOX="${NEIROMANTIK_INBOX:-$BASE/inbox}"

if [ "${1:-}" = "--config" ]; then
  [ $# -ge 2 ] || { echo "pipeline: --config требует файл" >&2; exit 1; }
  conf_load "$2"
  shift 2
fi

INGEST="${CONF_INGEST:-1}"
CLEAN="${CONF_CLEAN:-0}"
FORCE="${CONF_FORCE:-0}"
PLAN="${CONF_PLAN:-0}"
CHUNKS="${CONF_CHUNKS:-1}"
while [ $# -gt 0 ]; do
  case "$1" in
    --no-ingest) INGEST=0; shift ;;
    --clean) CLEAN=1; shift ;;
    --force) FORCE=1; shift ;;
    --plan) PLAN=1; shift ;;
    --chunks) [ $# -ge 2 ] || { echo "pipeline: --chunks требует N" >&2; exit 1; }; CHUNKS="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "pipeline: неизвестный флаг $1" >&2; exit 1 ;;
    *) break ;;
  esac
done
case "$CHUNKS" in ''|*[!0-9]*) echo "pipeline: --chunks должно быть числом" >&2; exit 1 ;; esac

DATA="${1:-${CONF_DATA:-${NEIROMANTIK_DATA:-$BASE/data.txt}}}"
OUT="${2:-${CONF_OUT:-$ROOT/kokan/weights/neiromantik}}"
CHUNK="${3:-${CONF_CHUNK:-50}}"
CLEAN_OUT="${NEIROMANTIK_CLEAN:-$ROOT/kokan/data.clean.txt}"
SHAFILE="$OUT/pipeline.sha"

# прокинуть ёмкость/снимки/NCPU в auto_train (приоритет: CLI > конфиг > env > по умолчанию)
AUTO_EXTRA=""
[ -n "${CONF_D:-}" ] && AUTO_EXTRA="$AUTO_EXTRA --D $CONF_D"
[ -n "${CONF_DFF:-}" ] && AUTO_EXTRA="$AUTO_EXTRA --Dff $CONF_DFF"
[ -n "${CONF_T:-}" ] && AUTO_EXTRA="$AUTO_EXTRA --T $CONF_T"
if [ -n "${CONF_WD:-}" ]; then NEIROMANTIK_WD="$CONF_WD"; export NEIROMANTIK_WD; fi
if [ -n "${CONF_SNAP:-}" ]; then NEIROMANTIK_SNAP="$CONF_SNAP"; export NEIROMANTIK_SNAP; fi
if [ -n "${CONF_KEEP:-}" ]; then NEIROMANTIK_KEEP="$CONF_KEEP"; export NEIROMANTIK_KEEP; fi
if [ -n "${CONF_NCPU:-}" ]; then NEIRO_NCPU="$CONF_NCPU"; export NEIRO_NCPU; fi

# 1. ingest: непустой inbox -> дописать в корпус, файлы убрать в processed/
NEW_INBOX=0
if [ "$INGEST" = "1" ]; then
  for f in "$INBOX"/*.txt "$INBOX"/*.md "$INBOX"/*.text; do
    [ -f "$f" ] || continue
    NEW_INBOX=$((NEW_INBOX+1))
  done
fi

# 2. clean: неразрушающая очистка в отдельный файл, обучение — на нём
TRAIN_DATA="$DATA"
if [ "$CLEAN" = "1" ]; then
  TRAIN_DATA="$CLEAN_OUT"
fi

if [ "$PLAN" = "1" ]; then
  echo "pipeline_plan: inbox_new=$NEW_INBOX clean=$CLEAN data=$DATA train_data=$TRAIN_DATA chunks=$CHUNKS chunk=$CHUNK out=$OUT"
  sh "$BASE/auto_train.sh" --plan $AUTO_EXTRA "$TRAIN_DATA" "$OUT" "$CHUNK"
  exit 0
fi

mkdir -p "$OUT"

if [ "$NEW_INBOX" -gt 0 ]; then
  echo "== ingest: $NEW_INBOX file(s) from $INBOX"
  sh "$BASE/ingest.sh" --out "$DATA"
fi

if [ "$CLEAN" = "1" ]; then
  echo "== clean: $DATA -> $TRAIN_DATA"
  "$NI" "$BASE/clean.nr" "$DATA" "$CLEAN_OUT"
fi

# 3. обучиться только если корпус изменился (или --force/нет чекпоинта)
hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    cksum "$1" | awk '{print $1 "-" $2}'
  fi
}
NEW_SHA="$(hash_file "$TRAIN_DATA" 2>/dev/null || true)"
OLD_SHA=""
[ -f "$SHAFILE" ] && OLD_SHA="$(cat "$SHAFILE" 2>/dev/null || true)"
HAVE_CKPT=0
[ -f "$OUT/Wf1a.nrw" ] && [ -f "$OUT/meta.txt" ] && HAVE_CKPT=1

if [ "$FORCE" = "0" ] && [ "$HAVE_CKPT" = "1" ] && [ -n "$NEW_SHA" ] && [ "$NEW_SHA" = "$OLD_SHA" ]; then
  echo "== corpus unchanged (sha256=$NEW_SHA), skip training (use --force to retrain)"
else
  echo "== train: data=$TRAIN_DATA out=$OUT chunks=$CHUNKS chunk=$CHUNK"
  sh "$BASE/auto_train.sh" --chunks "$CHUNKS" $AUTO_EXTRA "$TRAIN_DATA" "$OUT" "$CHUNK"
  printf '%s\n' "$NEW_SHA" > "$SHAFILE"
fi

# 4. итог: метрики чекпоинта и таблица прогонов
echo "== info: $OUT"
"$NI" "$BASE/info.nr" "$OUT" 2>/dev/null || true
echo "== runs (best first)"
sh "$ROOT/tools/runs.sh" "$OUT/.." 2>/dev/null | head -6 || true
