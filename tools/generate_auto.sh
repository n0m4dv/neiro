#!/usr/bin/env bash
# Универсальный вызов генератора для /api/select.
#
# Старые чекпоинты (v0.11) используют generate.nr и имена файлов Wq1.nrw;
# BPE-чекпоинты neiromantik-1 — generate_v2.nr и Wq_1.nrw. Сервер вызывает
# этот скрипт с теми же аргументами, что и generate.nr, поэтому здесь
# определяем тип весов и при необходимости убираем legacy-аргумент
# math_tool (arg 9), чтобы stop_nl оказался на ожидаемом месте.
set -e
cd "$(dirname "$0")/.." || exit 1

if [ $# -lt 2 ]; then
    echo "usage: tools/generate_auto.sh MODEL PROMPT [steps temp topk topp seed rep rep_window math_tool stop_nl]" >&2
    exit 2
fi

NI="${NEIRO_NI:-./ni}"
model="$1"
shift
args=("$@")

if [ -f "$model/Wq_1.nrw" ]; then
    export NEIROMANTIK_BPE_MERGES="${NEIROMANTIK_BPE_MERGES:-kokan/ru_v02/ids/merges.txt}"
    # generate_v2.nr — чистая LM: в нём нет tool-веток v0.11. Сначала
    # спрашиваем tool_try.nr (только прелюдия generate.nr, без весов);
    # распознанный запрос получает тот же ответ, что и на v0.11.
    tool_out=$("$NI" tools/tool_try.nr "$model" "${args[@]}" 2>/dev/null || true)
    if [ -n "$tool_out" ]; then
        printf '%s\n' "$tool_out"
        exit 0
    fi
    if [ ${#args[@]} -ge 9 ]; then
        # args[8] = math_tool (только generate.nr), args[9] = stop_nl.
        v2args=("${args[@]:0:8}")
        if [ ${#args[@]} -ge 10 ]; then
            v2args+=("${args[9]}")
        fi
    else
        v2args=("${args[@]}")
    fi
    exec "$NI" models/neiromantik/generate_v2.nr "$model" "${v2args[@]}"
fi

exec "$NI" models/neiromantik/generate.nr "$model" "${args[@]}"
