// tools/gpu_matmul.cu — F4.3 прототип: внешний GPU-helper matmul f64.
// Вызов через exec из neiro (ni остаётся без libc). Читает A/B в формате
// NRW1 ("NRW1"|rows:u64|cols:u64|data:f64 LE), считает C=A@B на GPU
// (tiled GEMM 16x16, прямоугольный), пишет C в NRW1, печатает тайминги.
// Назначение — честный замер end-to-end (процесс+CUDA init+передачи+io),
// а не паспортные GFLOPS. Критерий F4.3: >=1.5x к CPU-f64 на M=512.
//
// Usage: gpu_matmul A.nrw B.nrw C.nrw
// Коды: 0 ok, 2 аргументы/формат, 3 CUDA/несовпадение с CPU-эталлоном.

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <chrono>
#include <vector>
#include <cuda_runtime.h>

#define CK(x) do { cudaError_t e = (x); if (e != cudaSuccess) { \
    std::fprintf(stderr, "gpu_matmul: error=%s at %s:%d\n", cudaGetErrorString(e), __FILE__, __LINE__); \
    return 3; } } while (0)

struct Mat { int r = 0, c = 0; std::vector<double> d; };

static bool read_nrw(const char *path, Mat &m) {
    FILE *f = std::fopen(path, "rb");
    if (!f) { std::fprintf(stderr, "gpu_matmul: cannot open %s\n", path); return false; }
    char magic[4];
    uint64_t r = 0, c = 0;
    bool ok = std::fread(magic, 1, 4, f) == 4 && std::memcmp(magic, "NRW1", 4) == 0
        && std::fread(&r, 8, 1, f) == 1 && std::fread(&c, 8, 1, f) == 1;
    if (ok) {
        m.r = (int)r; m.c = (int)c;
        m.d.resize((size_t)r * c);
        ok = std::fread(m.d.data(), 8, m.d.size(), f) == m.d.size();
    }
    std::fclose(f);
    if (!ok) std::fprintf(stderr, "gpu_matmul: bad NRW1 %s\n", path);
    return ok;
}

static bool write_nrw(const char *path, const Mat &m) {
    FILE *f = std::fopen(path, "wb");
    if (!f) return false;
    uint64_t r = m.r, c = m.c;
    bool ok = std::fwrite("NRW1", 1, 4, f) == 4 && std::fwrite(&r, 8, 1, f) == 1
        && std::fwrite(&c, 8, 1, f) == 1 && std::fwrite(m.d.data(), 8, m.d.size(), f) == m.d.size();
    std::fclose(f);
    return ok;
}

__global__ void gemm64(const double *A, const double *B, double *C, int M, int K, int N) {
    __shared__ double As[16][16];
    __shared__ double Bs[16][16];
    int row = blockIdx.y * 16 + threadIdx.y;
    int col = blockIdx.x * 16 + threadIdx.x;
    double sum = 0.0;
    for (int t = 0; t < K; t += 16) {
        int ak = t + threadIdx.x, bk = t + threadIdx.y;
        As[threadIdx.y][threadIdx.x] = (row < M && ak < K) ? A[(size_t)row * K + ak] : 0.0;
        Bs[threadIdx.y][threadIdx.x] = (bk < K && col < N) ? B[(size_t)bk * N + col] : 0.0;
        __syncthreads();
        #pragma unroll
        for (int k = 0; k < 16; ++k) sum += As[threadIdx.y][k] * Bs[k][threadIdx.x];
        __syncthreads();
    }
    if (row < M && col < N) C[(size_t)row * N + col] = sum;
}

int main(int argc, char **argv) {
    auto t_start = std::chrono::steady_clock::now();
    if (argc != 4) {
        std::fprintf(stderr, "usage: gpu_matmul A.nrw B.nrw C.nrw\n");
        return 2;
    }
    Mat A, B, C;
    auto t_io0 = std::chrono::steady_clock::now();
    if (!read_nrw(argv[1], A) || !read_nrw(argv[2], B)) return 2;
    if (A.c != B.r || A.r <= 0 || A.c <= 0 || B.c <= 0) {
        std::fprintf(stderr, "gpu_matmul: shape mismatch A=%dx%d B=%dx%d\n", A.r, A.c, B.r, B.c);
        return 2;
    }
    int M = A.r, K = A.c, N = B.c;
    C.r = M; C.c = N; C.d.resize((size_t)M * N);
    auto t_io1 = std::chrono::steady_clock::now();

    // init CUDA-контекста (честная цена каждого exec-вызова)
    auto t_init0 = std::chrono::steady_clock::now();
    CK(cudaFree(0));
    auto t_init1 = std::chrono::steady_clock::now();

    double *dA = nullptr, *dB = nullptr, *dC = nullptr;
    size_t sa = A.d.size() * 8, sb = B.d.size() * 8, sc = C.d.size() * 8;
    CK(cudaMalloc(&dA, sa));
    CK(cudaMalloc(&dB, sb));
    CK(cudaMalloc(&dC, sc));

    cudaEvent_t e0, e1, e2, e3;
    CK(cudaEventCreate(&e0)); CK(cudaEventCreate(&e1));
    CK(cudaEventCreate(&e2)); CK(cudaEventCreate(&e3));

    CK(cudaEventRecord(e0));
    CK(cudaMemcpy(dA, A.d.data(), sa, cudaMemcpyHostToDevice));
    CK(cudaMemcpy(dB, B.d.data(), sb, cudaMemcpyHostToDevice));
    CK(cudaEventRecord(e1));
    dim3 blk(16, 16);
    dim3 grd((N + 15) / 16, (M + 15) / 16);
    gemm64<<<grd, blk>>>(dA, dB, dC, M, K, N);
    CK(cudaGetLastError());
    CK(cudaEventRecord(e2));
    CK(cudaMemcpy(C.d.data(), dC, sc, cudaMemcpyDeviceToHost));
    CK(cudaEventRecord(e3));
    CK(cudaEventSynchronize(e3));
    float h2d = 0, kern = 0, d2h = 0;
    CK(cudaEventElapsedTime(&h2d, e0, e1));
    CK(cudaEventElapsedTime(&kern, e1, e2));
    CK(cudaEventElapsedTime(&d2h, e2, e3));

    // CPU-эталон (скалярный тройной цикл) и сверка
    auto t_chk0 = std::chrono::steady_clock::now();
    double maxrel = 0.0;
    for (int i = 0; i < M; ++i) {
        for (int j = 0; j < N; ++j) {
            double s = 0.0;
            for (int k = 0; k < K; ++k) s += A.d[(size_t)i * K + k] * B.d[(size_t)k * N + j];
            double got = C.d[(size_t)i * N + j];
            double den = std::fabs(s) > 1e-300 ? std::fabs(s) : 1e-300;
            double rel = std::fabs(got - s) / den;
            if (rel > maxrel) maxrel = rel;
        }
    }
    auto t_chk1 = std::chrono::steady_clock::now();
    int ok = maxrel < 1e-12 ? 1 : 0;

    auto t_w0 = std::chrono::steady_clock::now();
    if (!write_nrw(argv[3], C)) { std::fprintf(stderr, "gpu_matmul: write fail\n"); return 2; }
    auto t_w1 = std::chrono::steady_clock::now();

    double io_ms = std::chrono::duration<double, std::milli>(t_io1 - t_io0).count()
                 + std::chrono::duration<double, std::milli>(t_w1 - t_w0).count();
    double init_ms = std::chrono::duration<double, std::milli>(t_init1 - t_init0).count();
    double check_ms = std::chrono::duration<double, std::milli>(t_chk1 - t_chk0).count();
    double total_ms = std::chrono::duration<double, std::milli>(t_w1 - t_start).count();
    double gflops = kern > 0 ? (2.0 * M * K * N) / (kern * 1e6) : 0.0;
    std::printf("gpu_matmul: M=%d K=%d N=%d init_ms=%.2f h2d_ms=%.2f kernel_ms=%.2f d2h_ms=%.2f io_ms=%.2f check_ms=%.2f total_ms=%.2f gflops=%.2f maxrel=%.3e ok=%d\n",
        M, K, N, init_ms, h2d, kern, d2h, io_ms, check_ms, total_ms, gflops, maxrel, ok);

    cudaFree(dA); cudaFree(dB); cudaFree(dC);
    cudaEventDestroy(e0); cudaEventDestroy(e1); cudaEventDestroy(e2); cudaEventDestroy(e3);
    return ok ? 0 : 3;
}