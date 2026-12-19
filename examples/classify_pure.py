# Чистый Python без NumPy: MNIST-подобная классификация (10 классов, 64 признака).
# Те же seed, target и max_epoch, что в classify.nr / classify.py.
import math
import random
import time

K, D, H, n = 10, 64, 32, 100
target, max_epoch, eta = 1e-3, 20000, 0.5
rng = random.Random(2024)


def randmat(rows, cols, scale):
    return [[rng.uniform(-scale, scale) for _ in range(cols)] for _ in range(rows)]


proto = randmat(K, D, 0.6)
X, Y, labels = [], [], []
for i in range(n):
    c = i % K
    X.append([proto[c][j] + rng.uniform(-0.4, 0.4) for j in range(D)])
    Y.append([1.0 if j == c else 0.0 for j in range(K)])
    labels.append(c)

W1, B1 = randmat(D, H, 0.4), [0.0] * H
W2, B2 = randmat(H, K, 0.4), [0.0] * K


def matvec(x, W, b):
    return [sum(x[i] * W[i][j] for i in range(len(x))) + b[j] for j in range(len(W[0]))]


def softmax(z):
    m = max(z)
    e = [math.exp(v - m) for v in z]
    s = sum(e)
    return [v / s for v in e]


loss, epoch = 10.0, 0
t0 = time.perf_counter()
while epoch < max_epoch:
    Z1 = [matvec(x, W1, B1) for x in X]
    A = [[math.tanh(v) for v in z] for z in Z1]
    Z2 = [matvec(a, W2, B2) for a in A]
    P = [softmax(z) for z in Z2]
    loss = -sum(math.log(P[i][labels[i]]) for i in range(n)) / n

    dW1 = [[0.0] * H for _ in range(D)]
    dB1 = [0.0] * H
    dW2 = [[0.0] * K for _ in range(H)]
    dB2 = [0.0] * K
    for i in range(n):
        dZ2 = [(P[i][k] - Y[i][k]) / n for k in range(K)]
        for h in range(H):
            for k in range(K):
                dW2[h][k] += A[i][h] * dZ2[k]
        for k in range(K):
            dB2[k] += dZ2[k]
        for h in range(H):
            dA = sum(W2[h][k] * dZ2[k] for k in range(K))
            dZ1 = dA * (1 - A[i][h] * A[i][h])
            for d in range(D):
                dW1[d][h] += X[i][d] * dZ1
            dB1[h] += dZ1
    for d in range(D):
        for h in range(H):
            W1[d][h] -= eta * dW1[d][h]
    for h in range(H):
        B1[h] -= eta * dB1[h]
    for h in range(H):
        for k in range(K):
            W2[h][k] -= eta * dW2[h][k]
    for k in range(K):
        B2[k] -= eta * dB2[k]
    epoch += 1
    if loss <= target:
        break
dt = time.perf_counter() - t0
print(f"RESULT classify target={target:.6f} loss={loss:.6f} epoch={epoch} time={dt:.6f}")

correct = sum(1 for i in range(n) if P[i].index(max(P[i])) == labels[i])
assert all(abs(sum(P[i]) - 1.0) < 1e-9 for i in range(n)), "classify: softmax row sum"
assert loss <= target and correct >= 0.95 * n, "classify: target loss / accuracy"
print("classify: ok, accuracy =", correct / n)
