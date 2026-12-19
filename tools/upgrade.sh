#!/bin/sh
# neiro -upgrade: протокол само-доработки (T2)
#
#   1. вынести состояние/веса в kokan/<ts>/
#   2. собрать изолированную копию в tochka_sborki/<ts>/
#   3. (если есть Ollama) попросить локальную LLM предложить патч
#   4. собрать + прогнать тесты + bench в копии
#   5. успех  -> применить патч в корне, пересобрать, артефакт в dubli/<ts>/
#      провал -> откат, корень не тронут
#
# Использование: ni upgrade ["задача словами"]
set -eu

# Сравнение метрик: A лучше B (строго меньше). Выделено для теста в make test.
metric_better() {
    awk -v a="$1" -v b="$2" 'BEGIN{exit !((a+0)<(b+0))}'
}

# Режим без побочных эффектов: проверка решения о регрессе METRIC.
if [ "${1:-}" = "--check-metric" ]; then
    [ "$#" -eq 3 ] || { echo "использование: upgrade.sh --check-metric A B" >&2; exit 2; }
    if metric_better "$2" "$3"; then exit 0; else exit 1; fi
fi

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

TASK=${1:-}
TS=$(date +%Y%m%d_%H%M%S)
KOKAN="$ROOT/kokan/$TS"
BUILD="$ROOT/tochka_sborki/$TS"
DUBLI="$ROOT/dubli/$TS"

mkdir -p kokan tochka_sborki dubli "$KOKAN" "$BUILD"
echo "[upgrade] сессия $TS"

# --- 1. вынос весов/состояния -----------------------------------------
for f in Makefile start.md README.md LICENSE NOTICE; do
    [ -f "$f" ] && cp -a "$f" "$KOKAN/"
done
cp -a asm doc examples tools models "$KOKAN/"
[ -d agent ] && cp -a agent "$KOKAN/"
[ -f kokan/weights.nrw ] && cp -a kokan/weights.nrw "$KOKAN/"
echo "[upgrade] состояние сохранено в kokan/$TS/"

# --- 2. изолированная сборка ------------------------------------------
cp -a asm doc examples tools models Makefile "$BUILD/"
for f in start.md README.md LICENSE NOTICE; do
    [ -f "$f" ] && cp -a "$f" "$BUILD/"
done
[ -d agent ] && cp -a agent "$BUILD/"
mkdir -p "$BUILD/kokan"
for f in kokan/*.nrw kokan/*.nrs; do
    if [ -f "$f" ]; then cp -a "$f" "$BUILD/kokan/"; fi
done
PATCHED=0

# --- 3. предложение локальной LLM -------------------------------------
if [ -n "$TASK" ]; then
    if [ -x ./ni ]; then
        if ./ni tools/llm_patch.nr "$TASK" "$BUILD" >"$BUILD/llm.log" 2>&1; then
            if [ -s "$BUILD/proposal.patch" ]; then
                echo "[upgrade] LLM предложила патч: $BUILD/proposal.patch"
                if ( cd "$BUILD" && patch -p1 --dry-run < proposal.patch ) >/dev/null 2>&1; then
                    ( cd "$BUILD" && patch -p1 < proposal.patch ) >/dev/null 2>&1
                    PATCHED=1
                    echo "[upgrade] патч применён в изолированной копии"
                else
                    echo "[upgrade] патч не применился (dry-run) — пропускаю"
                fi
            else
                echo "[upgrade] LLM не вернула патч — только самопроверка"
            fi
        else
            echo "[upgrade] LLM недоступна — только самопроверка"
        fi
    fi
else
    echo "[upgrade] задача не задана — режим самопроверки"
fi

# --- 4. сборка, тесты, bench ------------------------------------------
echo "[upgrade] сборка и тесты в tochka_sborki/$TS ..."
if ! ( cd "$BUILD" && make clean >/dev/null 2>&1 && make && make test ) >"$BUILD/build.log" 2>&1; then
    echo "[upgrade] ПРОВАЛ сборки/тестов. Откат; корень не тронут."
    echo "          лог: tochka_sborki/$TS/build.log"
    tail -n 20 "$BUILD/build.log" || true
    exit 1
fi
( cd "$BUILD" && ./ni bench ) >>"$BUILD/build.log" 2>&1 || true

# --- 4b. обучение и метрика (T2) --------------------------------------
METRIC=""
if [ -f "$BUILD/examples/train.nr" ]; then
    OUT=$( ( cd "$BUILD" && ./ni examples/train.nr ) 2>>"$BUILD/build.log" || true )
    METRIC=$(printf '%s\n' "$OUT" | sed -n 's/^METRIC=//p' | tail -n1)
    [ -n "$METRIC" ] && echo "[upgrade] METRIC=$METRIC"
fi
BEST_FILE="$ROOT/kokan/best_metric"
if [ -n "$METRIC" ]; then
    BETTER=1
    if [ -f "$BEST_FILE" ]; then
        BEST=$(cat "$BEST_FILE")
        if ! metric_better "$METRIC" "$BEST"; then
            BETTER=0
        fi
    fi
    if [ "$BETTER" = "1" ]; then
        printf '%s\n' "$METRIC" >"$BEST_FILE"
        echo "[upgrade] лучшая метрика сохранена: kokan/best_metric = $METRIC"
    else
        echo "[upgrade] метрика не улучшилась (best=$(cat "$BEST_FILE"))"
    fi
fi

# --- 5. принятие -------------------------------------------------------
if [ "$PATCHED" = "1" ]; then
    echo "[upgrade] патч прошёл тесты — применяю к корню"
    cp -a "$BUILD/asm/." "$ROOT/asm/"
    cp -a "$BUILD/doc/." "$ROOT/doc/"
    cp -a "$BUILD/examples/." "$ROOT/examples/"
    cp -a "$BUILD/tools/." "$ROOT/tools/"
    cp -a "$BUILD/models/." "$ROOT/models/"
    cp -a "$BUILD/Makefile" "$ROOT/Makefile"
    if ! ( cd "$ROOT" && make clean >/dev/null 2>&1 && make ) >"$BUILD/root_build.log" 2>&1; then
        echo "[upgrade] корневая пересборка провалилась — восстанавливаю из kokan/$TS"
        cp -a "$KOKAN/asm/." "$ROOT/asm/"
        cp -a "$KOKAN/doc/." "$ROOT/doc/"
        cp -a "$KOKAN/examples/." "$ROOT/examples/"
        cp -a "$KOKAN/tools/." "$ROOT/tools/"
        cp -a "$KOKAN/models/." "$ROOT/models/"
        cp -a "$KOKAN/Makefile" "$ROOT/Makefile"
        ( cd "$ROOT" && make clean >/dev/null 2>&1 && make ) >/dev/null 2>&1 || true
        exit 1
    fi
fi

mkdir -p "$DUBLI"
cp -a "$BUILD/ni" "$DUBLI/" 2>/dev/null || true
cp -a "$BUILD/build.log" "$DUBLI/" 2>/dev/null || true
[ -f "$BUILD/proposal.patch" ] && cp -a "$BUILD/proposal.patch" "$DUBLI/" 2>/dev/null || true
cp -a "$BUILD/asm" "$DUBLI/" 2>/dev/null || true

{
    printf '\n## upgrade %s\n' "$TS"
    printf -- '- задача: %s\n' "${TASK:-<самопроверка>}"
    printf -- '- сборка/тесты: OK\n'
    printf -- '- артефакт: dubli/%s/ni\n' "$TS"
    printf -- '- снапшот: kokan/%s/\n' "$TS"
    [ -n "$METRIC" ] && printf -- '- METRIC: %s\n' "$METRIC"
    [ "$PATCHED" = "1" ] && printf -- '- LLM-патч: применён и проверен\n'
} >>start.md

echo "[upgrade] OK. Артефакт: dubli/$TS/ni"
exit 0
