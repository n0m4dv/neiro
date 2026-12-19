#!/usr/bin/env bash
# Честное сравнение GPU-моста и 8-поточного P-пула на формах train_v3.
# f32-демон крутится на одном E-ядре (инструмент), бенчмарк — на P-ядрах.
# Результат пишется в лог и печатается в stdout.
#
# Usage:
#   tools/bench_gpu_vs_p.sh [PORT]
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PORT="${1:-${PORT:-19781}}"
LOG="${LOG:-/tmp/opencode/gpu_vs_p_$(date +%Y%m%d_%H%M%S).log}"
DAEMON_CPU="${DAEMON_CPU:-16}"
P_CPUS="${P_CPUS:-0,2,4,6,8,10,12,14}"
NP="${NP:-8}"

mkdir -p "$(dirname "$LOG")"
echo "GPU_VS_P start=$(date '+%F %T') port=$PORT daemon_cpu=$DAEMON_CPU p_cpus=$P_CPUS np=$NP" | tee "$LOG"

if [ ! -x ./tochka_sborki/gpu_matmul_daemon ]; then
    echo "bench_gpu_vs_p: нет ./tochka_sborki/gpu_matmul_daemon (make gpu-daemon)" >&2
    exit 1
fi

taskset -c "$DAEMON_CPU" ./tochka_sborki/gpu_matmul_daemon "$PORT" f32 \
    > "$LOG.daemon" 2>&1 &
dpid=$!
trap 'kill "$dpid" 2>/dev/null || true' EXIT INT TERM
sleep 1

set +e
taskset -c "$P_CPUS" env NEIRO_NCPU="$NP" NEIRO_GPU_PORT="$PORT" \
    ./ni tools/gpu_bench_v3.nr 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e
echo "GPU_VS_P rc=$rc log=$LOG" | tee -a "$LOG"
exit "$rc"
