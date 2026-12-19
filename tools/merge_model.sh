#!/bin/sh
# tools/merge_model.sh — слить линию чекпоинтов в одну активную модель.
#
# Идея: `code-3900` — не независимая модель, а продолжение `-3600`: resume
# сохранил порядок старого словаря, расширил его и продолжил историю. Поэтому
# правильное «объединение» — не усреднение матриц разной формы (V=115 vs 164),
# а продвижение продолжения в единственную рабочую модель с сохранением
# полной истории и доказательства преемственности.
#
# Usage:
#   sh tools/merge_model.sh [--base DIR] [--branch DIR] [--out DIR]
#                           [--version X.Y.Z] [--force]
#
# Defaults:
#   base   = kokan/weights/neiromantik-x1-wd1e-3-3600
#   branch = kokan/weights/neiromantik-code-3900
#   out    = kokan/weights/neiromantik-max
#
# При существующем out без --force скрипт отказывается перезаписывать его.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

BASE="kokan/weights/neiromantik-x1-wd1e-3-3600"
BRANCH="kokan/weights/neiromantik-code-3900"
OUT="kokan/weights/neiromantik-max"
VERSION=""
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --base)    [ $# -ge 2 ] || { echo "merge_model: --base требует каталог" >&2; exit 1; }; BASE=$2; shift 2 ;;
    --branch)  [ $# -ge 2 ] || { echo "merge_model: --branch требует каталог" >&2; exit 1; }; BRANCH=$2; shift 2 ;;
    --out)     [ $# -ge 2 ] || { echo "merge_model: --out требует каталог" >&2; exit 1; }; OUT=$2; shift 2 ;;
    --version) [ $# -ge 2 ] || { echo "merge_model: --version требует значение" >&2; exit 1; }; VERSION=$2; shift 2 ;;
    --force) FORCE=1; shift ;;
    *) echo "merge_model: неизвестный аргумент $1" >&2; exit 1 ;;
  esac
done

if [ -z "$VERSION" ]; then
  VERSION=$(./ni version 2>/dev/null | awk '{print $2}')
  [ -n "$VERSION" ] || VERSION=$(sed -n 's/^s_version: db "\([0-9.]*\)".*/\1/p' asm/p1_head.asm | head -1)
fi
[ -n "$VERSION" ] || { echo "merge_model: не удалось определить версию neiro" >&2; exit 1; }

for d in "$BASE" "$BASE/best" "$BRANCH" "$BRANCH/best"; do
  [ -d "$d" ] || { echo "merge_model: нет каталога $d" >&2; exit 1; }
done
for f in vocab.txt meta.txt history.txt; do
  [ -f "$BASE/$f" ] || { echo "merge_model: нет $BASE/$f" >&2; exit 1; }
  [ -f "$BRANCH/$f" ] || { echo "merge_model: нет $BRANCH/$f" >&2; exit 1; }
done

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo "merge_model: нет sha256sum/shasum" >&2
    exit 1
  fi
}

meta_num() {
  sed -n "s/.*$2=\([0-9][0-9.]*\).*/\1/p" "$1" | head -1
}

base_T=$(meta_num "$BASE/best/meta.txt" T)
base_D=$(meta_num "$BASE/best/meta.txt" D)
base_Dff=$(meta_num "$BASE/best/meta.txt" Dff)
base_V=$(meta_num "$BASE/best/meta.txt" V)
br_T=$(meta_num "$BRANCH/best/meta.txt" T)
br_D=$(meta_num "$BRANCH/best/meta.txt" D)
br_Dff=$(meta_num "$BRANCH/best/meta.txt" Dff)
br_V=$(meta_num "$BRANCH/best/meta.txt" V)

for k in T D Dff V; do
  eval "bv=\$base_$k"; eval "cv=\$br_$k"
  [ -n "$bv" ] && [ -n "$cv" ] || { echo "merge_model: не прочитан $k из meta.txt" >&2; exit 1; }
done
[ "$base_T" = "$br_T" ] && [ "$base_D" = "$br_D" ] && [ "$base_Dff" = "$br_Dff" ] || {
  echo "merge_model: несовместимая архитектура base/branch (T/D/Dff)" >&2; exit 1
}
[ "$br_V" -ge "$base_V" ] || {
  echo "merge_model: V branch ($br_V) меньше V base ($base_V) — это не продолжение" >&2; exit 1
}

# Доказательство преемственности 1: старый словарь — точный байтовый префикс нового.
base_vocab_bytes=$(wc -c < "$BASE/vocab.txt" | tr -d ' ')
if ! head -c "$base_vocab_bytes" "$BRANCH/vocab.txt" | cmp -s - "$BASE/vocab.txt"; then
  echo "merge_model: vocab.txt branch не начинается с vocab.txt base" >&2; exit 1
fi

# Доказательство преемственности 2: история branch уже содержит всю историю base.
base_hist_bytes=$(wc -c < "$BASE/history.txt" | tr -d ' ')
if ! head -c "$base_hist_bytes" "$BRANCH/history.txt" | cmp -s - "$BASE/history.txt"; then
  echo "merge_model: history.txt branch не начинается с history.txt base" >&2; exit 1
fi

if [ -e "$OUT" ] && [ "$FORCE" -eq 0 ]; then
  echo "merge_model: $OUT уже есть (для перезаписи используйте --force)" >&2; exit 1
fi
[ -e "$OUT" ] && rm -rf "$OUT"
mkdir -p "$OUT/best"

WFILES="We.nrw Pp.nrw Wq1.nrw Wk1.nrw Wv1.nrw Wo1.nrw Wf1a.nrw Wf1b.nrw \
Wq2.nrw Wk2.nrw Wv2.nrw Wo2.nrw Wf2a.nrw Wf2b.nrw Wh.nrw"
VFILES="VWe.nrw VPp.nrw VWq1.nrw VWk1.nrw VWv1.nrw VWo1.nrw VWf1a.nrw VWf1b.nrw \
VWq2.nrw VWk2.nrw VWv2.nrw VWo2.nrw VWf2a.nrw VWf2b.nrw VWh.nrw"

for f in $WFILES $VFILES vocab.txt meta.txt metric.txt history.txt; do
  [ -f "$BRANCH/$f" ] || { echo "merge_model: нет $BRANCH/$f" >&2; exit 1; }
  cp -a "$BRANCH/$f" "$OUT/$f"
done
for f in $WFILES $VFILES vocab.txt meta.txt metric.txt; do
  cp -a "$BRANCH/best/$f" "$OUT/best/$f"
done
cp -a "$BRANCH/history.txt" "$OUT/best/history.txt"

# meta: та же архитектура/метрика, но имя и путь уже канонические.
for m in "$OUT/meta.txt" "$OUT/best/meta.txt"; do
  sed -e "s|name=neiromantik|name=neiromantik-max|" \
      -e "s|$BRANCH|$OUT|g" \
      -e "s|ni_version=0\\.6\\.6|ni_version=$VERSION|" \
      "$m" > "$m.tmp"
  mv "$m.tmp" "$m"
done

BRANCH_REL=$BRANCH
BASE_REL=$BASE
OUT_REL=$OUT
{
  echo "format=neiromantik-lineage-1"
  echo "canonical=$OUT_REL"
  echo "base=$BASE_REL"
  echo "base_epochs=$(meta_num "$BASE/best/meta.txt" epoch_run)"
  echo "base_val_loss_lang=$(meta_num "$BASE/best/meta.txt" val_loss)"
  echo "branch=$BRANCH_REL"
  echo "branch_epochs=$(meta_num "$BRANCH/best/meta.txt" epoch_run)"
  echo "branch_new_epochs=$(meta_num "$BRANCH/best/meta.txt" epoch_run | awk -v b=$(meta_num "$BASE/best/meta.txt" epoch_run) '{print $1-b}')"
  echo "branch_val_loss_mixed=$(meta_num "$BRANCH/best/meta.txt" val_loss)"
  echo "branch_retention_lang=$(sed -n 's/^val_loss_merged=//p' models/neiromantik/retention_lang.txt 2>/dev/null | head -1 || true)"
  echo "arch=T${br_T}_D${br_D}_Dff${br_Dff}"
  echo "vocab_base_bytes=$base_vocab_bytes"
  echo "vocab_merged_bytes=$(wc -c < "$OUT/vocab.txt" | tr -d ' ')"
  echo "vocab_prefix=OK (base vocab — точный префикс merged vocab)"
  echo "history_prefix=OK ($base_hist_bytes байт истории base сохранены в history.txt)"
  echo "history_merged_bytes=$(wc -c < "$OUT/history.txt" | tr -d ' ')"
  echo "merge_rule=continuation, not averaging: V=115 -> V=164, все старые строки весов сохранены порядком"
  echo "source_base_meta_sha256=$(sha256 "$BASE/best/meta.txt")"
  echo "source_branch_meta_sha256=$(sha256 "$BRANCH/best/meta.txt")"
  echo "source_base_vocab_sha256=$(sha256 "$BASE/vocab.txt")"
  echo "source_branch_vocab_sha256=$(sha256 "$BRANCH/vocab.txt")"
  echo "ni_version=$VERSION"
  echo "-- sha256 canonical files --"
  for f in $WFILES $VFILES vocab.txt meta.txt metric.txt history.txt; do
    echo "$(sha256 "$OUT/$f")  $f"
    echo "$(sha256 "$OUT/best/$f")  best/$f"
  done
} > "$OUT/lineage.txt"

echo "merge_model: $BASE + $BRANCH -> $OUT"
echo "merge_model: V $base_V -> $br_V, history $base_hist_bytes bytes prefix OK, ni_version=$VERSION"
echo "merge_model: lineage=$OUT/lineage.txt"
