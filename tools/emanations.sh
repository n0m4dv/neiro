#!/bin/sh
# emanations: мост neiro <-> локальная LLM (T3)
#
#   ni emanations "задача словами"
#
# 1. всегда печатает локальную подсказку neiro (hint)
# 2. если поднята Ollama — просит малую локальную модель дать каркас
#    программы на neiro под задачу (контекст: doc/spec.md)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

TASK=${1:-}
if [ -z "$TASK" ]; then
    echo 'использование: ni emanations "задача словами"' >&2
    exit 1
fi

echo "[emanations] задача: $TASK"
echo "--- локальная подсказка neiro ---"
./ni hint "$TASK" 2>/dev/null || true

if [ ! -x ./ni ]; then
    echo "[emanations] ./ni не собран — LLM-часть пропущена"
    exit 0
fi

# мост к Ollama — на чистом neiro (tools/emanations.nr), без Python
rc=0
./ni tools/emanations.nr "$TASK" || rc=$?
exit "$rc"
