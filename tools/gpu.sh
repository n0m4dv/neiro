#!/bin/sh
# tools/gpu.sh — собрать и запустить CUDA-пробу (tools/gpu_probe.cu).
# Без GPU/nvcc печатает диагностику и выходит 2, не ломая остальные цели.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/tochka_sborki/gpu_probe"

if ! command -v nvcc >/dev/null 2>&1; then
    echo "gpu_probe: unavailable: nvcc not found (GPU-путь F4.3 не активен)"
    exit 2
fi
if ! command -v nvidia-smi >/dev/null 2>&1; then
    echo "gpu_probe: unavailable: nvidia-smi not found"
    exit 2
fi
if ! nvidia-smi -L >/dev/null 2>&1; then
    echo "gpu_probe: unavailable: nvidia-smi не видит устройств"
    exit 2
fi

mkdir -p "$ROOT/tochka_sborki"
if ! nvcc -O3 -std=c++17 -arch=native -o "$OUT" "$ROOT/tools/gpu_probe.cu" 2>/tmp/neiro_gpu_nvcc.$$.log; then
    echo "gpu_probe: nvcc -arch=native не собрал, повтор без arch" >&2
    if ! nvcc -O3 -std=c++17 -o "$OUT" "$ROOT/tools/gpu_probe.cu"; then
        echo "gpu_probe: сборка не удалась" >&2
        cat /tmp/neiro_gpu_nvcc.$$.log >&2
        rm -f /tmp/neiro_gpu_nvcc.$$.log
        exit 2
    fi
fi
rm -f /tmp/neiro_gpu_nvcc.$$.log
exec "$OUT"
