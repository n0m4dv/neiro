# Чистый Python без NumPy: XOR 2-2-1, tanh, MSE, SGD (списки и циклы).
# Тот же seed, тот же target и max_epoch, что в xor.nr / xor.py.
import math
import random
import time

X = [[0.0, 0.0], [0.0, 1.0], [1.0, 0.0], [1.0, 1.0]]
Y = [[0.0], [1.0], [1.0], [0.0]]
rng = random.Random(12345)


def randmat(rows, cols, scale):
    return [[rng.uniform(-scale, scale) for _ in range(cols)] for _ in range(rows)]


W1, W2 = randmat(2, 2, 1.0), randmat(2, 1, 1.0)
B1, B2 = [[0.0, 0.0]], [[0.0]]
eta, n, target, max_epoch = 0.5, 4, 1e-4, 50000
loss, epoch = 1.0, 0
t0 = time.perf_counter()
while epoch < max_epoch:
    H, O = [], []
    for i in range(n):
        h = [math.tanh(X[i][0] * W1[0][j] + X[i][1] * W1[1][j] + B1[0][j]) for j in range(2)]
        H.append(h)
        O.append([math.tanh(h[0] * W2[0][0] + h[1] * W2[1][0] + B2[0][0])])
    E = [[O[i][0] - Y[i][0]] for i in range(n)]
    loss = sum(e[0] * e[0] for e in E) / n

    dW1 = [[0.0, 0.0], [0.0, 0.0]]
    dB1 = [0.0, 0.0]
    dW2 = [[0.0], [0.0]]
    dB2 = [0.0]
    for i in range(n):
        dZ2 = 2 * E[i][0] / n * (1 - O[i][0] * O[i][0])
        for j in range(2):
            dW2[j][0] += H[i][j] * dZ2
        dB2[0] += dZ2
        for j in range(2):
            dZ1 = dZ2 * W2[j][0] * (1 - H[i][j] * H[i][j])
            for k in range(2):
                dW1[k][j] += X[i][k] * dZ1
            dB1[j] += dZ1
    for k in range(2):
        for j in range(2):
            W1[k][j] -= eta * dW1[k][j]
        B1[0][k] -= eta * dB1[k]
    for j in range(2):
        W2[j][0] -= eta * dW2[j][0]
    B2[0][0] -= eta * dB2[0]
    epoch += 1
    if loss <= target:
        break
dt = time.perf_counter() - t0
print(f"RESULT xor target={target:.6f} loss={loss:.6f} epoch={epoch} time={dt:.6f}")

assert all(abs(O[i][0] - Y[i][0]) < 0.02 for i in range(n)), "xor: prediction"
print("xor: ok")
