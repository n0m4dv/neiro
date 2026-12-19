# Python + NumPy: эквивалент examples/transformer.nr (char-level, 1 блок, 1 голова)
# Ручной backward: в NumPy autograd нет. Замер — до того же loss, те же 2 потока.
import time

import numpy as np

T, V, D = 8, 4, 8
seq = "abcd"

X = np.zeros((T, V))
Y = np.zeros((T, V))
for i in range(T):
    c = ord(seq[i % V]) - 97
    X[i, c] = 1
    Y[i, (c + 1) % V] = 1

rng = np.random.default_rng(777)
We = rng.uniform(-0.4, 0.4, (V, D))
P = rng.uniform(-0.1, 0.1, (T, D))
Wq = rng.uniform(-0.4, 0.4, (D, D))
Wk = rng.uniform(-0.4, 0.4, (D, D))
Wv = rng.uniform(-0.4, 0.4, (D, D))
Wo = rng.uniform(-0.4, 0.4, (D, D))
Wh = rng.uniform(-0.4, 0.4, (D, V))
eta, sc, target, max_epoch = 0.2, 1 / np.sqrt(D), 0.05, 20000


def softmax(a):
    e = np.exp(a - a.max(axis=1, keepdims=True))
    return e / e.sum(axis=1, keepdims=True)


loss, epoch = 1.0, 0
t0 = time.perf_counter()
while epoch < max_epoch:
    E = X @ We + P
    Q, K, Vv = E @ Wq, E @ Wk, E @ Wv
    A = softmax((Q @ K.T) * sc)
    C = A @ Vv
    U = C @ Wo + E
    H = np.tanh(U)
    Z = H @ Wh
    Pr = softmax(Z)
    loss = -np.mean(np.sum(Y * np.log(Pr), axis=1))

    dZ = (Pr - Y) / T
    dWh = H.T @ dZ
    dH = dZ @ Wh.T
    dU = dH * (1 - H * H)
    dWo = C.T @ dU
    dC = dU @ Wo.T
    dE = dU
    dA = dC @ Vv.T
    dVv = A.T @ dC
    dS = A * (dA - np.sum(dA * A, axis=1, keepdims=True)) * sc
    dQ, dK = dS @ K, dS.T @ Q
    dE = dE + dQ @ Wq.T + dK @ Wk.T + dVv @ Wv.T
    dWe, dP = X.T @ dE, dE
    dWq, dWk, dWv = E.T @ dQ, E.T @ dK, E.T @ dVv

    We, P = We - eta * dWe, P - eta * dP
    Wq, Wk, Wv = Wq - eta * dWq, Wk - eta * dWk, Wv - eta * dWv
    Wo, Wh = Wo - eta * dWo, Wh - eta * dWh
    epoch += 1
    if loss <= target:
        break
dt = time.perf_counter() - t0
print(f"RESULT transformer target={target:.6f} loss={loss:.6f} epoch={epoch} time={dt:.6f}")

correct = int(np.sum(np.argmax(Pr, axis=1) == np.argmax(Y, axis=1)))
assert correct == T, "transformer: all next chars predicted"
assert loss <= target, "transformer: target loss reached"
print("transformer: ok, accuracy =", correct / T)
