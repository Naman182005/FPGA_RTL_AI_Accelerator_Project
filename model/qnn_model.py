import argparse
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OUT = os.path.join(ROOT, 'data', 'generated')

ROWS, COLS = 4, 4
DATA_W, ACC_W = 8, 32
IFM_DEPTH, WGT_DEPTH, BIAS_DEPTH, OFM_DEPTH = 2048, 1024, 64, 256
QMIN, QMAX = -(1 << (DATA_W - 1)), (1 << (DATA_W - 1)) - 1
AMIN, AMAX = -(1 << (ACC_W - 1)), (1 << (ACC_W - 1)) - 1

SEED = 2026
HIDDEN = 32

def sat(x, lo, hi):
    return np.minimum(np.maximum(x, lo), hi)

def requant(acc, mult, shift, zp):
    acc = acc.astype(object)
    prod = acc * int(mult)
    if shift > 0:
        prod = prod + (1 << (shift - 1))
    y = np.vectorize(lambda v: v >> shift, otypes=[object])(prod)
    y = y + int(zp)
    return sat(y, QMIN, QMAX).astype(np.int64)

def activation(y, mode, zp, clip):
    if mode == 0:
        return y
    y = np.maximum(y, zp)
    if mode == 2:
        y = np.minimum(y, clip)
    return y

def hw_layer(x_q, w_q, b_q, mult, shift, zp, act_mode, act_clip=QMAX, bias_en=True):
    M, K = w_q.shape
    N = x_q.shape[1]
    acc = np.zeros((M, N), dtype=np.int64)
    sat_flag = False
    for k in range(K):
        acc = acc + np.outer(w_q[:, k].astype(np.int64), x_q[k, :].astype(np.int64))
        if (acc > AMAX).any() or (acc < AMIN).any():
            sat_flag = True
            acc = sat(acc, AMIN, AMAX)
    if bias_en:
        acc_b = sat(acc + b_q.astype(np.int64)[:, None], AMIN, AMAX)
    else:
        acc_b = acc
    y = requant(acc_b, mult, shift, zp)
    y = activation(y, act_mode, zp, act_clip)
    return y, acc, sat_flag

def hw_argmax(y):
    return np.argmax(y, axis=0)

def choose_multiplier(real_scale, mult_bits=16):
    assert real_scale > 0
    shift = 0
    while real_scale * (1 << (shift + 1)) < (1 << mult_bits) - 1 and shift < 47:
        shift += 1
    m0 = int(round(real_scale * (1 << shift)))
    m0 = min(m0, (1 << mult_bits) - 1)
    return m0, shift

def load_data():
    from sklearn.datasets import load_digits
    d = load_digits()
    X = d.data.astype(np.float32) / 16.0
    y = d.target.astype(np.int64)
    rng = np.random.RandomState(SEED)
    idx = rng.permutation(len(X))
    n_test = 360
    te, tr = idx[:n_test], idx[n_test:]
    return X[tr], y[tr], X[te], y[te]

def train_mlp(Xtr, ytr, epochs=60, lr=0.05, batch=32):
    rng = np.random.RandomState(SEED)
    W1 = rng.randn(HIDDEN, 64).astype(np.float32) * np.sqrt(2.0 / 64)
    b1 = np.zeros(HIDDEN, np.float32)
    W2 = rng.randn(10, HIDDEN).astype(np.float32) * np.sqrt(2.0 / HIDDEN)
    b2 = np.zeros(10, np.float32)
    n = len(Xtr)
    for ep in range(epochs):
        perm = rng.permutation(n)
        for s in range(0, n, batch):
            ib = perm[s:s + batch]
            x, t = Xtr[ib], ytr[ib]
            h_pre = x @ W1.T + b1
            h = np.maximum(h_pre, 0)
            z = h @ W2.T + b2
            z = z - z.max(axis=1, keepdims=True)
            p = np.exp(z)
            p /= p.sum(axis=1, keepdims=True)
            g = p.copy()
            g[np.arange(len(t)), t] -= 1
            g /= len(t)
            gW2 = g.T @ h
            gb2 = g.sum(0)
            gh = g @ W2
            gh[h_pre <= 0] = 0
            gW1 = gh.T @ x
            gb1 = gh.sum(0)
            W1 -= lr * gW1
            b1 -= lr * gb1
            W2 -= lr * gW2
            b2 -= lr * gb2
    return W1, b1, W2, b2

def float_predict(X, W1, b1, W2, b2):
    h = np.maximum(X @ W1.T + b1, 0)
    return np.argmax(h @ W2.T + b2, axis=1), h, h @ W2.T + b2

def quantize(Xtr, W1, b1, W2, b2):
    s_x = 1.0 / 127.0
    s_w1 = float(np.abs(W1).max()) / 127.0
    s_w2 = float(np.abs(W2).max()) / 127.0
    w1_q = np.clip(np.round(W1 / s_w1), -127, 127).astype(np.int64)
    w2_q = np.clip(np.round(W2 / s_w2), -127, 127).astype(np.int64)
    b1_q = np.round(b1 / (s_x * s_w1)).astype(np.int64)
    _, h_tr, z_tr = float_predict(Xtr, W1, b1, W2, b2)
    s_h = float(np.percentile(h_tr, 99.9)) / 127.0
    b2_q = np.round(b2 / (s_h * s_w2)).astype(np.int64)
    s_o = float(np.abs(z_tr).max()) / 127.0
    m1, sh1 = choose_multiplier(s_x * s_w1 / s_h)
    m2, sh2 = choose_multiplier(s_h * s_w2 / s_o)
    return dict(s_x=s_x, s_w1=s_w1, s_w2=s_w2, s_h=s_h, s_o=s_o,
                w1_q=w1_q, b1_q=b1_q, w2_q=w2_q, b2_q=b2_q,
                m1=m1, sh1=sh1, m2=m2, sh2=sh2)

def quantize_input(X):
    return np.clip(np.round(X * 127.0), 0, 127).astype(np.int64)

def int_inference(Xq_cols, q):
    y1, _, s1 = hw_layer(Xq_cols, q['w1_q'], q['b1_q'], q['m1'], q['sh1'], 0, 1)
    y2, _, s2 = hw_layer(y1, q['w2_q'], q['b2_q'], q['m2'], q['sh2'], 0, 0)
    return y1, y2, hw_argmax(y2), (s1 or s2)

def to_u(v, bits):
    return int(v) & ((1 << bits) - 1)

def pack_ifm(xq, base, mem):
    K, N = xq.shape
    nb = N // COLS
    for k in range(K):
        for b in range(nb):
            w = 0
            for j in range(COLS):
                w |= to_u(xq[k, b * COLS + j], DATA_W) << (j * DATA_W)
            mem[base + k * nb + b] = w

def pack_wgt(wq, base, mem):
    M, K = wq.shape
    ot_n = (M + ROWS - 1) // ROWS
    for ot in range(ot_n):
        for k in range(K):
            w = 0
            for i in range(ROWS):
                o = ot * ROWS + i
                v = wq[o, k] if o < M else 0
                w |= to_u(v, DATA_W) << (i * DATA_W)
            mem[base + ot * K + k] = w

def write_hex(path, mem, width):
    digits = (width + 3) // 4
    with open(path, 'w') as f:
        for v in mem:
            f.write('%0*x\n' % (digits, v))

def build_layout(n_batch):
    nb = n_batch // COLS
    lay = dict(N=n_batch, NB=nb,
               L1_IFM=0, L1_WGT=0, L1_BIAS=0,
               L1_OUT=64 * nb,
               L2_WGT=((HIDDEN + ROWS - 1) // ROWS) * 64, L2_BIAS=HIDDEN,
               L2_OUT=0, ARGMAX=10 * nb)
    assert lay['L1_OUT'] + HIDDEN * nb <= IFM_DEPTH
    assert lay['L2_WGT'] + 3 * HIDDEN <= WGT_DEPTH
    assert lay['ARGMAX'] + nb <= OFM_DEPTH
    return lay

def main(argv=None):
    global ROWS, COLS, WGT_DEPTH
    ap = argparse.ArgumentParser()
    ap.add_argument('--n-batch', type=int, default=64, help='images per hardware run (multiple of COLS)')
    ap.add_argument('--batch-index', type=int, default=0, help='which slice of the test set to export')
    ap.add_argument('--out', default=OUT)
    ap.add_argument('--rows', type=int, default=ROWS, help='systolic array rows (power of two)')
    ap.add_argument('--cols', type=int, default=COLS, help='systolic array columns')
    ap.add_argument('--wgt-depth', type=int, default=WGT_DEPTH, help='weight memory depth (words)')
    a = ap.parse_args(argv)
    ROWS, COLS, WGT_DEPTH = a.rows, a.cols, a.wgt_depth
    assert ROWS >= 1 and (ROWS & (ROWS - 1)) == 0, 'ROWS must be a power of two'
    assert COLS >= 1
    os.makedirs(a.out, exist_ok=True)
    np.random.seed(SEED)

    Xtr, ytr, Xte, yte = load_data()
    W1, b1, W2, b2 = train_mlp(Xtr, ytr)
    pf_tr, _, _ = float_predict(Xtr, W1, b1, W2, b2)
    pf_te, _, _ = float_predict(Xte, W1, b1, W2, b2)
    q = quantize(Xtr, W1, b1, W2, b2)

    Xq_te = quantize_input(Xte)
    _, _, cls_te, satf = int_inference(Xq_te.T, q)
    acc_float = float((pf_te == yte).mean())
    acc_int = float((cls_te == yte).mean())
    agree = float((cls_te == pf_te).mean())

    n = a.n_batch
    assert n % COLS == 0
    s0 = a.batch_index * n
    idx = np.arange(s0, s0 + n) % len(Xte)
    xb = Xq_te[idx].T
    y1, y2, cls, _ = int_inference(xb, q)
    lay = build_layout(n)
    nb = lay['NB']

    ifm = [0] * IFM_DEPTH
    pack_ifm(xb, lay['L1_IFM'], ifm)
    wgt = [0] * WGT_DEPTH
    pack_wgt(q['w1_q'], lay['L1_WGT'], wgt)
    pack_wgt(q['w2_q'], lay['L2_WGT'], wgt)
    bias = [0] * BIAS_DEPTH
    for o in range(HIDDEN):
        bias[lay['L1_BIAS'] + o] = to_u(q['b1_q'][o], ACC_W)
    for o in range(10):
        bias[lay['L2_BIAS'] + o] = to_u(q['b2_q'][o], ACC_W)
    write_hex(os.path.join(a.out, 'ifm_init.hex'), ifm, COLS * DATA_W)
    write_hex(os.path.join(a.out, 'wgt_init.hex'), wgt, ROWS * DATA_W)
    write_hex(os.path.join(a.out, 'bias_init.hex'), bias, ACC_W)

    exp_l1 = [0] * (HIDDEN * nb)
    pack_ifm(y1, 0, exp_l1)
    exp_out = [0] * (10 * nb)
    pack_ifm(y2, 0, exp_out)
    exp_cls = [0] * nb
    for b in range(nb):
        w = 0
        for j in range(COLS):
            w |= int(cls[b * COLS + j]) << (j * DATA_W)
        exp_cls[b] = w
    write_hex(os.path.join(a.out, 'expected_l1.hex'), exp_l1, COLS * DATA_W)
    write_hex(os.path.join(a.out, 'expected_out.hex'), exp_out, COLS * DATA_W)
    write_hex(os.path.join(a.out, 'expected_class.hex'), exp_cls, COLS * DATA_W)
    with open(os.path.join(a.out, 'labels.txt'), 'w') as f:
        f.write('\n'.join(str(int(v)) for v in yte[idx]) + '\n')
    with open(os.path.join(a.out, 'labels.hex'), 'w') as f:
        f.write('\n'.join('%02x' % int(v) for v in yte[idx]) + '\n')

    cfg = {
        'ROWS': ROWS, 'COLS': COLS,
        'IFM_DEPTH': IFM_DEPTH, 'WGT_DEPTH': WGT_DEPTH, 'BIAS_DEPTH': BIAS_DEPTH, 'OFM_DEPTH': OFM_DEPTH,
        'N_BATCH': n, 'NB': nb,
        'L1_M': HIDDEN, 'L1_K': 64, 'L1_IFM': lay['L1_IFM'], 'L1_WGT': lay['L1_WGT'], 'L1_BIAS': lay['L1_BIAS'],
        'L1_OUT': lay['L1_OUT'], 'L1_MULT': q['m1'], 'L1_SHIFT': q['sh1'],
        'L2_M': 10, 'L2_K': HIDDEN, 'L2_IFM': lay['L1_OUT'], 'L2_WGT': lay['L2_WGT'], 'L2_BIAS': lay['L2_BIAS'],
        'L2_OUT': lay['L2_OUT'], 'L2_MULT': q['m2'], 'L2_SHIFT': q['sh2'], 'ARGMAX_BASE': lay['ARGMAX'],
    }
    with open(os.path.join(a.out, 'net_config.svh'), 'w') as f:
        for k, v in cfg.items():
            f.write('localparam int NET_%s = %d;\n' % (k, v))

    n_corr_batch = int((cls == yte[idx]).sum())
    report = {
        'dataset': 'scikit-learn digits (8x8, 1797 images; 1437 train / 360 test, seed %d)' % SEED,
        'network': '64-%d(ReLU)-10 MLP' % HIDDEN,
        'float_train_accuracy': float((pf_tr == ytr).mean()),
        'float_test_accuracy': acc_float,
        'int8_test_accuracy_bit_exact_model': acc_int,
        'int8_vs_float_prediction_agreement': agree,
        'accumulator_saturation_seen': bool(satf),
        'quant': {k: (float(v) if isinstance(v, float) else int(v)) for k, v in q.items() if not hasattr(v, 'shape')},
        'export_batch': {'batch_index': a.batch_index, 'n_images': n, 'test_indices': [int(i) for i in idx],
                         'int8_correct_in_batch': n_corr_batch},
        'config': cfg,
        'weight_ranges': {'w1': [int(q['w1_q'].min()), int(q['w1_q'].max())],
                          'w2': [int(q['w2_q'].min()), int(q['w2_q'].max())],
                          'b1': [int(q['b1_q'].min()), int(q['b1_q'].max())],
                          'b2': [int(q['b2_q'].min()), int(q['b2_q'].max())]},
    }
    with open(os.path.join(a.out, 'model_report.json'), 'w') as f:
        json.dump(report, f, indent=2)
    np.savez(os.path.join(a.out, 'qnn_params.npz'), w1=q['w1_q'], b1=q['b1_q'], w2=q['w2_q'], b2=q['b2_q'],
             m1=q['m1'], sh1=q['sh1'], m2=q['m2'], sh2=q['sh2'], xq_test=Xq_te, y_test=yte)
    print('float test accuracy      : %.4f' % acc_float)
    print('INT8 bit-exact accuracy  : %.4f (agreement with float %.4f)' % (acc_int, agree))
    print('layer1 M0=%d shift=%d | layer2 M0=%d shift=%d' % (q['m1'], q['sh1'], q['m2'], q['sh2']))
    print('exported batch %d (%d images, %d correct by INT8 model) to %s' % (a.batch_index, n, n_corr_batch, a.out))
    return 0

if __name__ == '__main__':
    sys.exit(main())
