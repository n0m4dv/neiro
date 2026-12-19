# Чистый Python без NumPy: char-level трансформер (1 блок, 1 голова).
# Те же seed, target и max_epoch, что в transformer.nr / transformer.py.
import math
import random
import time

T, V, D = 8, 4, 8
seq = "abcd"
X, Y = [[0.0] * V for _ in range(T)], [[0.0] * V for _ in range(T)]
for i in range(T):
    c = ord(seq[i % V]) - 97
    X[i][c] = 1.0
    Y[i][(c + 1) % V] = 1.0

rng = random.Random(777)


def randmat(rows, cols, scale):
    return [[rng.uniform(-scale, scale) for _ in range(cols)] for _ in range(rows)]


def matmul(A, B):
    return [[sum(A[i][k] * B[k][j] for k in range(len(B))) for j in range(len(B[0]))] for i in range(len(A))]


def transpose(A):
    return [list(row) for row in zip(*A)]


def add(A, B):
    return [[A[i][j] + B[i][j] for j in range(len(A[0]))] for i in range(len(A))]


def softmax_rows(A):
    out = []
    for row in A:
        m = max(row)
        e = [math.exp(v - m) for v in row]
        s = sum(e)
        out.append([v / s for v in e])
    return out


We, P = randmat(V, D, 0.4), randmat(T, D, 0.1)
Wq, Wk, Wv, Wo = randmat(D, D, 0.4), randmat(D, D, 0.4), randmat(D, D, 0.4), randmat(D, D, 0.4)
Wh = randmat(D, V, 0.4)
eta, sc, target, max_epoch = 0.2, 1 / math.sqrt(D), 0.05, 20000

loss, epoch = 1.0, 0
t0 = time.perf_counter()
while epoch < max_epoch:
    E = add(matmul(X, We), P)
    Q, K, Vv = matmul(E, Wq), matmul(E, Wk), matmul(E, Wv)
    S = [[v * sc for v in row] for row in matmul(Q, transpose(K))]
    A = softmax_rows(S)
    C = matmul(A, Vv)
    U = add(matmul(C, Wo), E)
    H = [[math.tanh(v) for v in row] for row in U]
    Z = matmul(H, Wh)
    Pr = softmax_rows(Z)
    loss = -sum(math.log(Pr[i][Y[i].index(1.0)]) for i in range(T)) / T

    dZ = [[(Pr[i][j] - Y[i][j]) / T for j in range(V)] for i in range(T)]
    dWh = matmul(transpose(H), dZ)
    dH = matmul(dZ, transpose(Wh))
    dU = [[dH[i][j] * (1 - H[i][j] * H[i][j]) for j in range(D)] for i in range(T)]
    dWo = matmul(transpose(C), dU)
    dC = matmul(dU, transpose(Wo))
    dE = [row[:] for row in dU]
    dA = matmul(dC, transpose(Vv))
    dVv = matmul(transpose(A), dC)
    dS = []
    for i in range(T):
        m = sum(dA[i][j] * A[i][j] for j in range(T))
        dS.append([A[i][j] * (dA[i][j] - m) * sc for j in range(T)])
    dQ, dK = matmul(dS, K), matmul(transpose(dS), Q)
    dE = add(add(dE, matmul(dQ, transpose(Wq))), add(matmul(dK, transpose(Wk)), matmul(dVv, transpose(Wv))))
    dWe, dP = matmul(transpose(X), dE), [row[:] for row in dE]
    dWq, dWk, dWv = matmul(transpose(E), dQ), matmul(transpose(E), dK), matmul(transpose(E), dVv)

    for i in range(V):
        for j in range(D):
            We[i][j] -= eta * dWe[i][j]
    for i in range(T):
        for j in range(D):
            P[i][j] -= eta * dP[i][j]
    for W, dW in ((Wq, dWq), (Wk, dWk), (Wv, dWv), (Wo, dWo)):
        for i in range(D):
            for j in range(D):
                W[i][j] -= eta * dW[i][j]
    for i in range(D):
        for j in range(V):
            Wh[i][j] -= eta * dWh[i][j]
    epoch += 1
    if loss <= target:
        break
dt = time.perf_counter() - t0
print(f"RESULT transformer target={target:.6f} loss={loss:.6f} epoch={epoch} time={dt:.6f}")

correct = sum(1 for i in range(T) if Pr[i].index(max(Pr[i])) == Y[i].index(1.0))
assert correct == T, "transformer: all next chars predicted"
assert loss <= target, "transformer: target loss reached"
print("transformer: ok, accuracy =", correct / T)
