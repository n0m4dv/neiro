# Python + NumPy: эквивалент examples/classify.nr (MNIST-подобная синтетика)
# 10 классов, 64 «пикселя», 100 примеров; ручной backward, те же 2 потока.
import time

import numpy as np

K, D, H, n = 10, 64, 32, 100
target, max_epoch, eta = 1e-3, 20000, 0.5
rng = np.random.default_rng(2024)
proto = rng.uniform(-0.6, 0.6, (K, D))
X = np.zeros((n, D))
Y = np.zeros((n, K))
labels = np.zeros(n, dtype=int)
for i in range(n):
    c = i % K
    X[i] = proto[c] + rng.uniform(-0.4, 0.4, D)
    Y[i, c] = 1
    labels[i] = c

W1 = rng.uniform(-0.4, 0.4, (D, H))
B1 = np.zeros((1, H))
W2 = rng.uniform(-0.4, 0.4, (H, K))
B2 = np.zeros((1, K))


def softmax(a):
    e = np.exp(a - a.max(axis=1, keepdims=True))
    return e / e.sum(axis=1, keepdims=True)


loss, epoch = 10.0, 0
t0 = time.perf_counter()
while epoch < max_epoch:
    A = np.tanh(X @ W1 + B1)
    P = softmax(A @ W2 + B2)
    loss = -np.mean(np.sum(Y * np.log(P), axis=1))

    dZ2 = (P - Y) / n
    dW2, dB2 = A.T @ dZ2, dZ2.sum(axis=0, keepdims=True)
    dZ1 = (dZ2 @ W2.T) * (1 - A * A)
    dW1, dB1 = X.T @ dZ1, dZ1.sum(axis=0, keepdims=True)

    W1, W2 = W1 - eta * dW1, W2 - eta * dW2
    B1, B2 = B1 - eta * dB1, B2 - eta * dB2
    epoch += 1
    if loss <= target:
        break
dt = time.perf_counter() - t0
print(f"RESULT classify target={target:.6f} loss={loss:.6f} epoch={epoch} time={dt:.6f}")

acc = np.mean(np.argmax(P, axis=1) == labels)
assert np.allclose(P.sum(axis=1), 1.0), "classify: softmax row sum"
assert loss <= target and acc >= 0.95, "classify: target loss / accuracy"
print("classify: ok, accuracy =", acc)
