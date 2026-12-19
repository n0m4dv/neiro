// tools/gpu_matmul_daemon.cu — persistent GPU matmul daemon (F4.3 / v0.7 f32).
// Держит CUDA-контекст живым (амортизирует ~110-160ms инициализации на exec).
// Протокол (binary, LE) НЕ менялся, поэтому старый клиент и builtin работают:
//   Request:  "NMM1"(4) | M:u64 | K:u64 | N:u64 | A[M*K]:f64 | B[K*N]:f64
//   Response: "NMR1"(4) | ok:u32 | kernel_ms:f64 | C[M*N]:f64   (on ok)
//             "NME1"(4) | msglen:u32 | msg[msglen]                  (on error)
//
// Режимы (2-й аргумент, по умолчанию f64 — обратная совместимость):
//   f64 : tiled gemm16 на double, точный эталон;
//   f32 : host-конвертация double->float, tiled gemm32 на GPU f32,
//         обратная конвертация результата в double для NRW1-контракта.
// f32 на RTX 4070 ≈ 2381 GFLOPS против ≈446 GFLOPS f64 (замер make gpu).
//
// Build: nvcc -O3 -std=c++17 -o tochka_sborki/gpu_matmul_daemon tools/gpu_matmul_daemon.cu
// Usage: gpu_matmul_daemon [port] [f64|f32]   (port default 19777, bind 127.0.0.1)

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cmath>
#include <chrono>
#include <vector>
#include <string>
#include <unistd.h>
#include <sys/time.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <signal.h>
#include <cuda_runtime.h>

#define CK(x) do { cudaError_t e = (x); if (e != cudaSuccess) { \
    send_err(cfd, cudaGetErrorString(e)); return; } } while (0)

static volatile bool g_run = true;
static bool g_f32 = false;
static void on_sig(int) { g_run = false; }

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

__global__ void gemm32(const float *A, const float *B, float *C, int M, int K, int N) {
    __shared__ float As[32][32];
    __shared__ float Bs[32][32];
    int row = blockIdx.y * 32 + threadIdx.y;
    int col = blockIdx.x * 32 + threadIdx.x;
    float sum = 0.0f;
    for (int t = 0; t < K; t += 32) {
        int ak = t + threadIdx.x, bk = t + threadIdx.y;
        As[threadIdx.y][threadIdx.x] = (row < M && ak < K) ? A[(size_t)row * K + ak] : 0.0f;
        Bs[threadIdx.y][threadIdx.x] = (bk < K && col < N) ? B[(size_t)bk * N + col] : 0.0f;
        __syncthreads();
        #pragma unroll
        for (int k = 0; k < 32; ++k) sum += As[threadIdx.y][k] * Bs[k][threadIdx.x];
        __syncthreads();
    }
    if (row < M && col < N) C[(size_t)row * N + col] = sum;
}

static bool read_full(int fd, void *buf, size_t n) {
    char *p = (char *)buf;
    while (n > 0) {
        ssize_t r = ::read(fd, p, n);
        if (r <= 0) return false;
        p += r; n -= (size_t)r;
    }
    return true;
}
static bool write_full(int fd, const void *buf, size_t n) {
    const char *p = (const char *)buf;
    while (n > 0) {
        ssize_t r = ::write(fd, p, n);
        if (r <= 0) return false;
        p += r; n -= (size_t)r;
    }
    return true;
}
static void send_err(int fd, const char *msg) {
    const char hdr[4] = {'N','M','E','1'};
    uint32_t len = (uint32_t)std::strlen(msg);
    write_full(fd, hdr, 4);
    write_full(fd, &len, 4);
    write_full(fd, msg, len);
}

static void handle(int cfd) {
    char magic[4];
    if (!read_full(cfd, magic, 4)) return;
    if (std::memcmp(magic, "NMM1", 4) != 0) { send_err(cfd, "bad magic (expected NMM1)"); return; }
    uint64_t M = 0, K = 0, N = 0;
    if (!read_full(cfd, &M, 8) || !read_full(cfd, &K, 8) || !read_full(cfd, &N, 8)) { send_err(cfd, "short header"); return; }
    // Запас до 2048000 по одной размерности; реальный лимит — VRAM и MAXMATELEM
    // движка. Полная T×T-матрица при таких T НЕ выделяется: только attn-тайлы.
    if (M == 0 || K == 0 || N == 0 || M > (1u<<22) || K > (1u<<22) || N > (1u<<22)) { send_err(cfd, "bad dims"); return; }
    size_t sa = (size_t)M * K, sb = (size_t)K * N, sc = (size_t)M * N;
    std::vector<double> A(sa), B(sb), C(sc);
    if (!read_full(cfd, A.data(), sa * 8) || !read_full(cfd, B.data(), sb * 8)) { send_err(cfd, "short payload"); return; }

    cudaEvent_t e0, e1, e2, e3;
    cudaEventCreate(&e0); cudaEventCreate(&e1); cudaEventCreate(&e2); cudaEventCreate(&e3);
    double k_ms = 0.0;
    float kern = 0;   // объявляем до goto, чтобы не пересекать инициализацию

    if (!g_f32) {
        double *dA = nullptr, *dB = nullptr, *dC = nullptr;
        cudaError_t e;
        e = cudaMalloc(&dA, sa * 8); if (e) { send_err(cfd, cudaGetErrorString(e)); goto out64; }
        e = cudaMalloc(&dB, sb * 8); if (e) { cudaFree(dA); send_err(cfd, cudaGetErrorString(e)); goto out64; }
        e = cudaMalloc(&dC, sc * 8); if (e) { cudaFree(dA); cudaFree(dB); send_err(cfd, cudaGetErrorString(e)); goto out64; }
        cudaEventRecord(e0);
        e = cudaMemcpy(dA, A.data(), sa * 8, cudaMemcpyHostToDevice);
        if (e) { send_err(cfd, cudaGetErrorString(e)); goto free64; }
        e = cudaMemcpy(dB, B.data(), sb * 8, cudaMemcpyHostToDevice);
        if (e) { send_err(cfd, cudaGetErrorString(e)); goto free64; }
        cudaEventRecord(e1);
        {
            dim3 blk(16, 16), grd(((int)N + 15) / 16, ((int)M + 15) / 16);
            gemm64<<<grd, blk>>>(dA, dB, dC, (int)M, (int)K, (int)N);
        }
        e = cudaGetLastError(); if (e) { send_err(cfd, cudaGetErrorString(e)); goto free64; }
        cudaEventRecord(e2);
        e = cudaMemcpy(C.data(), dC, sc * 8, cudaMemcpyDeviceToHost);
        if (e) { send_err(cfd, cudaGetErrorString(e)); goto free64; }
        cudaEventRecord(e3);
        cudaEventSynchronize(e3);
        cudaEventElapsedTime(&kern, e1, e2); k_ms = (double)kern;
free64:
        cudaFree(dA); cudaFree(dB); cudaFree(dC);
out64:  ;
    } else {
        // f32-путь: host-конвертация в float, GEMM f32, возврат double.
        // Для future T=204800/2048000 здесь будет тайловая/consumer-конвертация
        // вместо полных A/B в host-памяти; контракт протокола от этого не зависит.
        std::vector<float> Af(sa), Bf(sb), Cf(sc);
        for (size_t i = 0; i < sa; ++i) Af[i] = (float)A[i];
        for (size_t i = 0; i < sb; ++i) Bf[i] = (float)B[i];
        float *dA = nullptr, *dB = nullptr, *dC = nullptr;
        cudaError_t e;
        e = cudaMalloc(&dA, sa * 4); if (e) { send_err(cfd, cudaGetErrorString(e)); goto out32; }
        e = cudaMalloc(&dB, sb * 4); if (e) { cudaFree(dA); send_err(cfd, cudaGetErrorString(e)); goto out32; }
        e = cudaMalloc(&dC, sc * 4); if (e) { cudaFree(dA); cudaFree(dB); send_err(cfd, cudaGetErrorString(e)); goto out32; }
        cudaEventRecord(e0);
        e = cudaMemcpy(dA, Af.data(), sa * 4, cudaMemcpyHostToDevice);
        if (e) { send_err(cfd, cudaGetErrorString(e)); goto free32; }
        e = cudaMemcpy(dB, Bf.data(), sb * 4, cudaMemcpyHostToDevice);
        if (e) { send_err(cfd, cudaGetErrorString(e)); goto free32; }
        cudaEventRecord(e1);
        {
            dim3 blk(32, 32), grd(((int)N + 31) / 32, ((int)M + 31) / 32);
            gemm32<<<grd, blk>>>(dA, dB, dC, (int)M, (int)K, (int)N);
        }
        e = cudaGetLastError(); if (e) { send_err(cfd, cudaGetErrorString(e)); goto free32; }
        cudaEventRecord(e2);
        e = cudaMemcpy(Cf.data(), dC, sc * 4, cudaMemcpyDeviceToHost);
        if (e) { send_err(cfd, cudaGetErrorString(e)); goto free32; }
        cudaEventRecord(e3);
        cudaEventSynchronize(e3);
        cudaEventElapsedTime(&kern, e1, e2); k_ms = (double)kern;
        for (size_t i = 0; i < sc; ++i) C[i] = (double)Cf[i];
free32:
        cudaFree(dA); cudaFree(dB); cudaFree(dC);
out32:  ;
    }

    {
        const char hdr[4] = {'N','M','R','1'};
        uint32_t ok = 1;
        write_full(cfd, hdr, 4);
        write_full(cfd, &ok, 4);
        write_full(cfd, &k_ms, 8);
        write_full(cfd, C.data(), sc * 8);
    }
    cudaEventDestroy(e0); cudaEventDestroy(e1); cudaEventDestroy(e2); cudaEventDestroy(e3);
}

int main(int argc, char **argv) {
    int port = 19777;
    if (argc >= 2) port = std::atoi(argv[1]);
    if (argc >= 3) {
        if (std::strcmp(argv[2], "f32") == 0) g_f32 = true;
        else if (std::strcmp(argv[2], "f64") != 0) {
            std::fprintf(stderr, "usage: gpu_matmul_daemon [port] [f64|f32]\n");
            return 2;
        }
    }
    signal(SIGPIPE, SIG_IGN);
    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);

    int sfd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (sfd < 0) { perror("socket"); return 1; }
    int one = 1; setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    // accept() должен просыпаться и проверять g_run: иначе SIGTERM из Makefile
    // не закрывает демона и порт остаётся занятым (наблюдалось на 19778/19779).
    struct timeval tv{}; tv.tv_sec = 1;
    setsockopt(sfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    sockaddr_in addr{}; addr.sin_family = AF_INET; addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(sfd, (sockaddr*)&addr, sizeof(addr)) < 0) { perror("bind"); return 1; }
    if (listen(sfd, 8) < 0) { perror("listen"); return 1; }

    // CUDA-контекст инициализируется один раз на всё время жизни демона.
    cudaError_t e = cudaFree(0);
    if (e != cudaSuccess) { std::fprintf(stderr, "gpu_matmul_daemon: cuda init: %s\n", cudaGetErrorString(e)); return 2; }
    int dev = 0; cudaDeviceProp p{}; cudaGetDevice(&dev); cudaGetDeviceProperties(&p, dev);
    std::printf("gpu_matmul_daemon: ready port=%d dtype=%s device=%s cc=%d.%d\n",
                port, g_f32 ? "f32" : "f64", p.name, p.major, p.minor);
    std::fflush(stdout);

    while (g_run) {
        int cfd = ::accept(sfd, nullptr, nullptr);
        if (cfd < 0) { if (!g_run) break; continue; }
        handle(cfd);
        ::close(cfd);
    }
    ::close(sfd);
    std::printf("gpu_matmul_daemon: stopped\n");
    return 0;
}
