#!/bin/sh
# tools/runs.sh [каталог] — таблица прогонов обучения nano (make runs).
#
# Читает <каталог>/progression.txt (по умолчанию kokan/weights), который
# train.nr дописывает при каждом успешном сохранении. Строки — через «|»:
#   dir|time_s|val_loss|ppl|acc|val_acc|best_epoch|epochs|T|D|Dff|V|ni_version|wd|chars
# Старые строки без wd/chars (13 полей) тоже читаются: wd/chars = «-».
# Нечисловое время (например «-», когда процесс убит до RESULT) печатается
# как «-», а не как 0.0 — иначе таблица ложно выглядит мгновенным прогоном.
# Таблица сортируется по лучшему val_loss (меньше — лучше), чтобы лучший
# прогон был первым. Пустые строки и «#» пропускаются.
#
# Usage: sh tools/runs.sh [weights_dir]
#   sh tools/runs.sh                  # kokan/weights/progression.txt
#   sh tools/runs.sh /tmp/my_runs     # отладочный каталог

LC_ALL=C
export LC_ALL

dir=${1:-kokan/weights}
p="$dir/progression.txt"

if [ ! -f "$p" ]; then
    echo "нет $p"
    echo "прогоны регистрирует train.nr при сохранении; обучите модель:"
    echo "  ./ni models/neiromantik/train.nr models/neiromantik/data.txt 50 $dir/neiromantik-x13 new 128 512 128"
    exit 0
fi

sort -t'|' -k3,3g "$p" | awk -F'|' '
BEGIN {
    printf "%-26s %6s %7s %10s %7s %8s %7s %7s %6s %4s %4s %4s %3s\n",
           "run", "best_ep", "epochs", "val_loss", "ppl", "val_acc",
           "wd", "chars", "time_s", "T", "D", "Dff", "V"
}
NF >= 13 && $1 !~ /^#/ && $1 != "" {
    n = split($1, a, "/")
    run = a[n]
    wd = (NF >= 14) ? $14 : "-"
    chars = (NF >= 15) ? $15 : "-"
    ts = ($2 ~ /^[0-9]+([.][0-9]+)?$/) ? sprintf("%6.1f", $2) : sprintf("%6s", "-")
    printf "%-26s %6d %7d %10s %7.3f %8.4f %7s %7s %6s %4d %4d %4d %3d\n",
           run, $7 + 0, $8 + 0, $3, $4 + 0, $6 + 0, wd, chars, ts,
           $9 + 0, $10 + 0, $11 + 0, $12 + 0
}
'
