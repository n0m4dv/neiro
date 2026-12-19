# Python + NumPy: эквивалент examples/xor.nr (2-2-1, tanh, MSE, SGD)
# Ручной backward: в NumPy autograd нет. Замер — до того же loss, те же 2 потока.
import time

import numpy as np

X = np.array([[0.0, 0.0], [0.0, 1.0], [1.0, 0.0], [1.0, 1.0]])
Y = np.array([[0.0], [1.0], [1.0], [0.0]])
rng = np.random.default_rng(12345)
W1 = rng.uniform(-1.0, 1.0, (2, 2))
W2 = rng.uniform(-1.0, 1.0, (2, 1))
B1, B2 = np.zeros((1, 2)), np.zeros((1, 1))
eta, n, target, max_epoch = 0.5, 4, 1e-4, 50000

loss, epoch = 1.0, 0
t0 = time.perf_counter()
while epoch < max_epoch:
    H = np.tanh(X @ W1 + B1)
    O = np.tanh(H @ W2 + B2)
    E = O - Y
    loss = np.mean(E * E)

    dO = 2 * E / n
    dZ2 = dO * (1 - O * O)
    dW2, dB2 = H.T @ dZ2, dZ2.sum(axis=0, keepdims=True)
    dZ1 = (dZ2 @ W2.T) * (1 - H * H)
    dW1, dB1 = X.T @ dZ1, dZ1.sum(axis=0, keepdims=True)

    W1, W2 = W1 - eta * dW1, W2 - eta * dW2
    B1, B2 = B1 - eta * dB1, B2 - eta * dB2
    epoch += 1
    if loss <= target:
        break
dt = time.perf_counter() - t0
print(f"RESULT xor target={target:.6f} loss={loss:.6f} epoch={epoch} time={dt:.6f}")

pred = O
assert np.allclose(pred, Y, atol=0.02), "xor: prediction"
print("xor: ok")
