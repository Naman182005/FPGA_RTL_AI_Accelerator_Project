import argparse
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import qnn_model as qm

def quant_vectors(n, seed):
    rng = np.random.RandomState(seed)
    vecs = []
    special_acc = [0, 1, -1, qm.AMAX, qm.AMIN, 12345, -12345, 1 << 20, -(1 << 20)]
    for i in range(n):
        if i < 200:
            acc = special_acc[i % len(special_acc)]
        else:
            mag = rng.randint(0, 32)
            acc = int(rng.randint(-(1 << mag), (1 << mag) + 1, dtype=np.int64))
            acc = max(qm.AMIN, min(qm.AMAX, acc))
        mult = int(rng.choice([0, 1, 65535, 32768, int(rng.randint(0, 65536))]))
        shift = int(rng.choice([0, 1, 8, 16, 24, 31, 40, 47, int(rng.randint(0, 48))]))
        zp = int(rng.randint(-128, 128)) if rng.rand() < 0.5 else 0
        prod = acc * mult
        if shift > 0:
            prod += 1 << (shift - 1)
        raw = (prod >> shift) + zp
        y = int(qm.requant(np.array([acc]), mult, shift, zp)[0])
        assert y == max(qm.QMIN, min(qm.QMAX, raw))
        clip = int(raw > qm.QMAX or raw < qm.QMIN)
        vecs.append((acc, mult, shift, zp, y, clip))
    return vecs

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--n', type=int, default=3000)
    ap.add_argument('--seed', type=int, default=7)
    ap.add_argument('--out', default=qm.OUT)
    a = ap.parse_args(argv)
    os.makedirs(a.out, exist_ok=True)
    vecs = quant_vectors(a.n, a.seed)
    with open(os.path.join(a.out, 'quant_vectors.hex'), 'w') as f:
        for acc, mult, shift, zp, y, clip in vecs:
            f.write('%08x%04x%02x%02x%02x%02x\n' % (acc & 0xFFFFFFFF, mult, shift, zp & 0xFF, y & 0xFF, clip))
    with open(os.path.join(a.out, 'quant_vectors.svh'), 'w') as f:
        f.write('localparam int N_QVEC = %d;\n' % len(vecs))
    n_clip = sum(v[5] for v in vecs)
    print('wrote %d requantisation vectors (%d clipped) to %s' % (len(vecs), n_clip, a.out))
    return 0

if __name__ == '__main__':
    sys.exit(main())
