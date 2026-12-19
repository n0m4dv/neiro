// tools/gpu_probe.cu — автономная CUDA-проба матричного умножения.
// Назначение: честно измерить, что даёт обнаруженная GPU (F4.3), не трогая ni.
// Собирается tools/gpu.sh (nvcc), запускается `make gpu`.
// Формат строк стабильный и машинно-читаемый: "gpu_probe: ...".

#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <algorithm>
#include <vector>
#include <cuda_runtime.h>

#define CK(x) do { cudaError_t e = (x); if (e != cudaSuccess) { \
    std::printf("gpu_probe: error=%s at %s:%d\n", cudaGetErrorString(e), __FILE__, __LINE__); \
    return 2; } } while (0)

template <typename T>
__global__ void gemm_tiled(const T *A, const T *B, T *C, int n) {
    __shared__ T As[16][16];
    __shared__ T Bs[16][16];
    int row = blockIdx.y * 16 + threadIdx.y;
    int col = blockIdx.x * 16 + threadIdx.x;
    T sum = (T)0;
    for (int t = 0; t < n; t += 16) {
        As[threadIdx.y][threadIdx.x] = A[row * n + t + threadIdx.x];
        Bs[threadIdx.y][threadIdx.x] = B[(t + threadIdx.y) * n + col];
        __syncthreads();
        #pragma unroll
        for (int k = 0; k < 16; ++k) sum = sum + As[threadIdx.y][k] * Bs[k][threadIdx.x];
        __syncthreads();
    }
    C[row * n + col] = sum;
}

template <typename T>
static double bench_type(const char *tag, int n, int reps, int *ok_out) {
    size_t nn = (size_t)n * (size_t)n;
    T *hA = (T *)std::malloc(nn * sizeof(T));
    T *hB = (T *)std::malloc(nn * sizeof(T));
    T *hC = (T *)std::malloc(nn * sizeof(T));
    if (!hA || !hB || !hC) { std::printf("gpu_probe: error=host_alloc\n"); return 0; }
    for (size_t i = 0; i < nn; ++i) {
        hA[i] = (T)(0.001 * (double)((i * 13 + 7) % 1000) + (T)0.5);
        hB[i] = (T)(0.001 * (double)((i * 29 + 3) % 1000) + (T)0.5);
    }
    T *dA = nullptr, *dB = nullptr, *dC = nullptr;
    cudaError_t e;
    e = cudaMalloc(&dA, nn * sizeof(T)); if (e) { std::printf("gpu_probe: error=%s (a)\n", cudaGetErrorString(e)); return 0; }
    e = cudaMalloc(&dB, nn * sizeof(T)); if (e) { std::printf("gpu_probe: error=%s (b)\n", cudaGetErrorString(e)); return 0; }
    e = cudaMalloc(&dC, nn * sizeof(T)); if (e) { std::printf("gpu_probe: error=%s (c)\n", cudaGetErrorString(e)); return 0; }
    cudaMemcpy(dA, hA, nn * sizeof(T), cudaMemcpyHostToDevice);
    cudaMemcpy(dB, hB, nn * sizeof(T), cudaMemcpyHostToDevice);

    dim3 block(16, 16);
    dim3 grid(n / 16, n / 16);
    // warmup
    for (int i = 0; i < 2; ++i) gemm_tiled<T><<<grid, block>>>(dA, dB, dC, n);
    CK(cudaDeviceSynchronize());

    cudaEvent_t s, f;
    CK(cudaEventCreate(&s));
    CK(cudaEventCreate(&f));
    std::vector<double> ms;
    ms.reserve(reps);
    for (int i = 0; i < reps; ++i) {
        CK(cudaEventRecord(s));
        gemm_tiled<T><<<grid, block>>>(dA, dB, dC, n);
        CK(cudaEventRecord(f));
        CK(cudaEventSynchronize(f));
        float dt = 0.f;
        CK(cudaEventElapsedTime(&dt, s, f));
        ms.push_back((double)dt);
    }
    std::sort(ms.begin(), ms.end());
    double med = ms[ms.size() / 2];
    double gflops = (2.0 * (double)n * (double)n * (double)n) / (med * 1e-3) / 1e9;

    // проверка нескольких элементов против CPU-эталона на double
    CK(cudaMemcpy(hC, dC, nn * sizeof(T), cudaMemcpyDeviceToHost));
    int ok = 1;
    int probes[3] = {0, n + 1, (n / 2) * n + (n / 3)};
    for (int p = 0; p < 3; ++p) {
        int r = probes[p] / n, c = probes[p] % n;
        double sum = 0.0;
        for (int k = 0; k < n; ++k)
            sum += (double)hA[(size_t)r * n + k] * (double)hB[(size_t)k * n + c];
        double got = (double)hC[probes[p]];
        double tol = (sizeof(T) == 4) ? 1e-2 : 1e-8;
        if (std::fabs(got - sum) > tol * (1.0 + std::fabs(sum))) ok = 0;
    }
    *ok_out = ok;
    std::printf("gpu_probe: %s N=%d gflops=%.2f [%.2f..%.2f] reps=%d ok=%d\n",
                tag, n,
                gflops,
                (2.0 * (double)n * (double)n * (double)n) / (ms.back() * 1e-3) / 1e9,
                (2.0 * (double)n * (double)n * (double)n) / (ms.front() * 1e-3) / 1e9,
                reps, ok);
    cudaFree(dA); cudaFree(dB); cudaFree(dC);
    std::free(hA); std::free(hB); std::free(hC);
    return gflops;
}

int main() {
    int ndev = 0;
    cudaError_t e = cudaGetDeviceCount(&ndev);
    if (e != cudaSuccess || ndev < 1) {
        std::printf("gpu_probe: unavailable: %s\n", cudaGetErrorString(e));
        return 0;
    }
    for (int d = 0; d < ndev; ++d) {
        cudaDeviceProp p;
        CK(cudaGetDeviceProperties(&p, d));
        size_t free_mem = 0, total_mem = 0;
        cudaMemGetInfo(&free_mem, &total_mem);
        std::printf("gpu_probe: device=%d name=%s cc=%d.%d sm=%d mem_mib=%zu free_mib=%zu\n",
                    d, p.name, p.major, p.minor, p.multiProcessorCount,
                    total_mem / (1024 * 1024), free_mem / (1024 * 1024));
        CK(cudaSetDevice(d));
        int ok32 = 0, ok64 = 0;
        bench_type<float>("f32", 2048, 10, &ok32);
        bench_type<double>("f64", 1024, 10, &ok64);
    }
    std::printf("gpu_probe: done devices=%d\n", ndev);
    return 0;
}
