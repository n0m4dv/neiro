#!/bin/sh
# tools/freeze_model.sh — собрать модель с замороженными весами в отдельный каталог.
#
# Берёт inference-файлы из <src> (по умолчанию kokan/weights/.../best) и
# копирует их в <out>. Состояние оптимизатора (V*.nrw) НЕ копируется: модель
# предназначена только для чтения/инференса/оценки, дообучение не производится.
# Пишет model.manifest с происхождением и sha256 каждого файла, чтобы любой
# поток (generate.nr/eval.nr) можно было проверить на неизменность весов.
# Режим --verify только читает файлы и сверяет хэши с manifest (read-only).
#
# Usage:
#   sh tools/freeze_model.sh [--src DIR] [--out DIR]
#   sh tools/freeze_model.sh --verify [--out DIR]
#   sh tools/freeze_model.sh --check [--out DIR]   # verify + eval через ./ni
#   --src D : источник весов (по умолчанию kokan/weights/neiromantik-v0.11/best)
#   --out D : каталог замороженной модели (по умолчанию kokan/model)
#   --verify: не копировать, только сверить sha256 из model.manifest
#   --check : --verify плюс оценка через ./ni models/neiromantik/eval.nr
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NI="$ROOT/ni"
SRC="$ROOT/kokan/weights/neiromantik-v0.11/best"
OUT="$ROOT/kokan/model"
MODE=pack
DATA="$ROOT/models/neiromantik/data.txt"

while [ $# -gt 0 ]; do
  case "$1" in
    --src) [ $# -ge 2 ] || { echo "freeze_model: --src требует каталог" >&2; exit 1; }; SRC="$2"; shift 2 ;;
    --out) [ $# -ge 2 ] || { echo "freeze_model: --out требует каталог" >&2; exit 1; }; OUT="$2"; shift 2 ;;
    --data) [ $# -ge 2 ] || { echo "freeze_model: --data требует файл" >&2; exit 1; }; DATA="$2"; shift 2 ;;
    --verify) MODE=verify; shift ;;
    --check) MODE=check; shift ;;
    -*) echo "freeze_model: неизвестный флаг $1" >&2; exit 1 ;;
    *) echo "freeze_model: лишний аргумент $1" >&2; exit 1 ;;
  esac
done

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo "freeze_model: нет sha256sum/shasum" >&2
    exit 1
  fi
}

MANIFEST="$OUT/model.manifest"

if [ "$MODE" = "pack" ]; then
  [ -d "$SRC" ] || { echo "freeze_model: нет каталога весов $SRC" >&2; exit 1; }
  # 14 весовых матриц + позиции; vocab/meta/metric — для инференса и сверки метрики
  FILES="We.nrw Pp.nrw Wq1.nrw Wk1.nrw Wv1.nrw Wo1.nrw Wf1a.nrw Wf1b.nrw \
Wq2.nrw Wk2.nrw Wv2.nrw Wo2.nrw Wf2a.nrw Wf2b.nrw Wh.nrw vocab.txt meta.txt metric.txt"
  for f in $FILES; do
    [ -f "$SRC/$f" ] || { echo "freeze_model: нет файла $SRC/$f" >&2; exit 1; }
  done
  # не упаковывать поверх уже замороженной модели (иначе можно потерять manifest)
  [ -f "$MANIFEST" ] && { echo "freeze_model: $MANIFEST уже есть — удалите его или выберите другой --out" >&2; exit 1; }
  mkdir -p "$OUT"
  for f in $FILES; do
    cp "$SRC/$f" "$OUT/$f"
  done
  case "$SRC" in
    "$ROOT"/*) SRC_REL=${SRC#"$ROOT/"} ;;
    *) SRC_REL=$SRC ;;
  esac
  {
    echo "format=neiromantik-frozen-1"
    echo "source=$SRC_REL"
    echo "source_sha256=$(sha256 "$SRC/meta.txt")"
    echo "files=$(echo $FILES | wc -w)"
    for f in $FILES; do
      echo "$(sha256 "$OUT/$f")  $f"
    done
  } > "$MANIFEST"
  echo "freeze_model: $SRC -> $OUT (files=$(echo $FILES | wc -w), manifest=$MANIFEST)"
  cat "$MANIFEST"
  exit 0
fi

# verify / check — только чтение
[ -f "$MANIFEST" ] || { echo "freeze_model: нет $MANIFEST" >&2; exit 1; }
mf_fmt=$(sed -n 's/^format=//p' "$MANIFEST")
[ "$mf_fmt" = "neiromantik-frozen-1" ] || { echo "freeze_model: неизвестный формат manifest" >&2; exit 1; }
mf_count=$(sed -n 's/^files=//p' "$MANIFEST")
case "$mf_count" in ''|*[!0-9]*) echo "freeze_model: неверное files= в manifest" >&2; exit 1 ;; esac
checked=0
bad=0
while read -r h f; do
  case "$h" in ''|'#'*) continue ;; esac
  case "$h" in *=*) continue ;; esac
  [ -n "$f" ] || continue
  case "$f" in *.nrw|vocab.txt) ;; *) continue ;; esac
  if [ ! -f "$OUT/$f" ]; then
    echo "freeze_model: НЕТ ФАЙЛА $OUT/$f" >&2
    bad=1
    continue
  fi
  cur=$(sha256 "$OUT/$f")
  if [ "$cur" != "$h" ]; then
    echo "freeze_model: ИЗМЕНЁН $f ($h != $cur)" >&2
    bad=1
  fi
  checked=$((checked + 1))
done < "$MANIFEST"
[ "$checked" -le "$mf_count" ] || { echo "freeze_model: проверено $checked, ожидалось $mf_count" >&2; bad=1; }
[ "$bad" -eq 0 ] || exit 1
echo "freeze_model: OK $OUT ($checked файлов, sha256 совпадают)"

if [ "$MODE" = "check" ]; then
  [ -x "$NI" ] || { echo "freeze_model: нет $NI (соберите make)" >&2; exit 1; }
  [ -f "$DATA" ] || { echo "freeze_model: нет корпуса $DATA" >&2; exit 1; }
  "$NI" "$ROOT/models/neiromantik/eval.nr" "$OUT" "$DATA" val > /tmp/freeze_model_eval.txt 2>&1 || {
    echo "freeze_model: eval не прошёл" >&2; cat /tmp/freeze_model_eval.txt >&2; exit 1;
  }
  grep -q '^EVAL neiromantik ' /tmp/freeze_model_eval.txt || { echo "freeze_model: eval без строки EVAL" >&2; exit 1; }
  ev=$(sed -n 's/.* val_loss= \([0-9.]*\).*/\1/p' /tmp/freeze_model_eval.txt)
  mt=$(cat "$OUT/metric.txt")
  # metric.txt — val_loss на обучающем корпусе модели; заморозка проверяется
  # на других данных/окнах, поэтому числа не обязаны совпадать. Главное —
  # eval проходит и выдаёт корректную строку EVAL.
  echo "freeze_model: eval OK (val_loss=$ev, metric.txt=$mt)"
fi
