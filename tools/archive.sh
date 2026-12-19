#!/bin/sh
# neiro archive: быстрая самоархивация и извлечение "интеллекта" (T4)
#
#   ni archive                -> archives/neiro_<ts>.tar.gz + .sha256
#   ni archive --restore FILE -> распаковать в dubli/restore_<ts>/
#   ni archive --list         -> список архивов
#   ni archive --release      -> чистый релиз для внешнего пользователя:
#       $NEIRO_GIT_PROJECT (по умолчанию ~/git-project)/neiro_<ver>._<ЧЧММДДММГГГГ>.tar.gz
#       исходники+примеры+инструменты+доки+лицензия+start.md+agent-заметки+ni
#       + лучшая модель с открытыми весами (best/ + заморозка kokan/model).
#       Без promt.txt, бэкапов (dubli/), снапшотов (kokan/<ts>/), сборочного
#       мусора (*.o, tochka_sborki/). Модель: NEIRO_RELEASE_MODEL (относительный
#       путь к каталогу чекпоинта с best/, по умолчанию модель neiromantik-v0.11).
#       Артефакты складываются в каталог на релиз:
#       $DEST/neiro_<версия>._<ts>/ (tar.gz + .sha256) — набор не рассыпается.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
mkdir -p archives dubli

case "${1:-}" in
    --list)
        ls -lh archives/*.tar.gz 2>/dev/null || echo "[archive] архивов нет"
        exit 0
        ;;
    --release)
        DEST=${NEIRO_GIT_PROJECT:-$HOME/git-project}
        MODEL=${NEIRO_RELEASE_MODEL:-kokan/weights/neiromantik-v0.11}
        case "$MODEL" in
            /*) echo "[release] NEIRO_RELEASE_MODEL должен быть относительным путём" >&2; exit 1 ;;
        esac
        VER=$(./ni version 2>/dev/null | awk '{print $2}')
        if [ -z "$VER" ]; then
            VER=$(sed -n 's/^s_version: db "\([0-9.]*\)".*/\1/p' asm/p1_head.asm | head -1)
        fi
        [ -n "$VER" ] || { echo "[release] не удалось определить версию" >&2; exit 1; }
        TS=$(date +%H%M%d%m%Y)
        mkdir -p "$DEST"
        RELDIR="$DEST/neiro_${VER}._${TS}"
        mkdir -p "$RELDIR"
        OUT="$RELDIR/neiro_${VER}._${TS}.tar.gz"
        STAGE=$(mktemp -d)
        trap 'rm -rf "$STAGE"' EXIT
        mkdir -p "$STAGE/neiro"
        # исходники, примеры, инструменты, доки, лицензия, трекер, заметки, бинарник
        for f in asm self examples tools doc models agent Makefile README.md start.md LICENSE NOTICE ni; do
            if [ -e "$f" ]; then cp -a "$f" "$STAGE/neiro/"; fi
        done
        # сборочный мусор, питоновский кэш и входной промт в релиз не входят
        find "$STAGE/neiro" -name '*.o' -delete
        find "$STAGE/neiro" -name '__pycache__' -type d -prune -exec rm -rf {} +
        rm -f "$STAGE/neiro/promt.txt"
        # kokan: только базовые файлы + лучшая модель, без снапшотов/бэкапов
        mkdir -p "$STAGE/neiro/kokan/weights"
        for f in best_metric demo_weights.nrw state.nrs; do
            if [ -f "kokan/$f" ]; then cp -a "kokan/$f" "$STAGE/neiro/kokan/"; fi
        done
        if [ -f kokan/weights/progression.txt ]; then
            cp -a kokan/weights/progression.txt "$STAGE/neiro/kokan/weights/"
        fi
        # BPE-моделям нужны merges и по каноническому пути eval, и по
        # дефолтному пути generate_v2.nr (kokan/bpe.merges.v2).
        if [ -f kokan/ru_v02/ids/merges.txt ]; then
            mkdir -p "$STAGE/neiro/kokan/ru_v02/ids"
            cp -a kokan/ru_v02/ids/merges.txt "$STAGE/neiro/kokan/ru_v02/ids/"
            cp -a kokan/ru_v02/ids/merges.txt "$STAGE/neiro/kokan/bpe.merges.v2"
        fi
        if [ -d "$MODEL/best" ]; then
            mkdir -p "$STAGE/neiro/$MODEL"
            cp -a "$MODEL/best" "$STAGE/neiro/$MODEL/"
        else
            echo "[release] ВНИМАНИЕ: $MODEL/best не найден — архив без весов модели" >&2
        fi
        if [ -d kokan/model ]; then cp -a kokan/model "$STAGE/neiro/kokan/"; fi
        tar -czf "$OUT" -C "$STAGE" neiro
        sha256sum "$OUT" > "$OUT.sha256"
        SIZE=$(du -h "$OUT" | cut -f1)
        echo "[release] создан $OUT ($SIZE)"
        cat "$OUT.sha256"
        exit 0
        ;;
    --restore)
        SRC=${2:-}
        if [ -z "$SRC" ] || [ ! -f "$SRC" ]; then
            echo "использование: ni archive --restore archives/neiro_<ts>.tar.gz" >&2
            exit 1
        fi
        TS=$(date +%Y%m%d_%H%M%S)
        DEST="dubli/restore_$TS"
        mkdir -p "$DEST"
        tar -xzf "$SRC" -C "$DEST"
        echo "[archive] интеллект извлечён в $DEST/"
        exit 0
        ;;
esac

NAME=${1:-neiro}
TS=$(date +%Y%m%d_%H%M%S)
OUT="archives/${NAME}_${TS}.tar.gz"

# архив: исходники + веса + трекер (без самих архивов и сборочного мусора)
tar -czf "$OUT" \
    asm doc examples tools Makefile README.md start.md kokan \
    --exclude='*.o' --exclude='ni' 2>/dev/null || \
tar -czf "$OUT" asm doc examples tools Makefile README.md start.md

sha256sum "$OUT" > "$OUT.sha256"
SIZE=$(du -h "$OUT" | cut -f1)
echo "[archive] создан $OUT ($SIZE)"
cat "$OUT.sha256"
exit 0
