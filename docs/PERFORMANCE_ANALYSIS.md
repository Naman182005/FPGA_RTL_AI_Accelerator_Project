# Performance Analysis

**Source of every number:** `reports/performance.json` and `reports/inference.json`, produced by `scripts/run_performance.py` / `run_inference.py`. Cycle counts are read from the accelerator's own hardware counters (`PERF_CYCLES`, `PERF_PE_ACTIVE`, `PERF_STALL`, `PERF_CE_OFF`) during cycle-accurate RTL simulation. They are **measured in simulation**. They are not analytical estimates and not board measurements.

Columns marked **@100 MHz (assumed)** multiply measured cycles by an assumed clock. No timing analysis was possible (see SYNTHESIS_REPORT), so they are projections, not achieved frequencies.

## 1. Workload and metric definitions

64-32-10 MLP, two layers per inference. Useful MACs per image: 64·32 + 32·10 = **2,368** (4,736 ops counting multiply and add).

| Metric | Definition |
|---|---|
| cycles | `PERF_CYCLES` of layer 1 + layer 2 (busy cycles from START to DONE, including the 4-cycle CHECK and the drain) |
| cycles / image | cycles / N |
| MAC / cycle | useful MACs / cycles. Padding rows (when M is not a multiple of ROWS) are **not** counted as useful |
| PE utilization | MAC/cycle ÷ (ROWS·COLS) |
| speed-up | baseline (SERIAL mode) cycles / optimized (pipelined) cycles, same RTL and same data |

Host time to load weights and inputs and to program registers is **not** included. In the testbench, memories are preloaded with `$readmemh` (back door) or written over AXI4-Lite (front door). Front-door loading of one batch costs far more bus cycles than the computation; a DMA port is listed as future work.

## 2. Baseline vs optimized architecture (4×4, 32 images)

| | Baseline (SERIAL) | Optimized (pipelined) |
|---|---|---|
| tile scheduling | next tile only after the previous tile has fully left the array and post-processor | next tile issued as soon as the address generator is free; descriptors queued in `sync_fifo` |
| layer 1 cycles | 4,934 | 4,115 |
| layer 2 cycles | 1,094 | 788 |
| **total** | **6,028** | **4,903 (1.23× faster)** |
| stall cycles (`PERF_STALL`) | 1,125 | 0 |
| cycles / image | 188.4 | 153.2 |

Ideal cycle count for this layer pair: L1 = 64 tiles × 64 beats = 4,096 and L2 = 24 tiles × 32 beats = 768. The pipelined design is within **19–20 cycles per layer** of that ideal: the fixed cost of CHECK, skew fill, drain and post-processing, paid once per layer. The serial baseline pays roughly 13 extra cycles **per tile** ((4,934−4,096)/64 ≈ 13.1).

Both modes produce identical outputs (integration test T6).

## 3. Scaling with array size (32 images, measured)

![cycles per image](figures/perf_cycles_per_image.png)

| Array | PEs | Baseline cycles | Optimized cycles | Speed-up | Cycles / image | MAC / cycle | PE util. | images/s @100 MHz (assumed) | GOPS @100 MHz (assumed) |
|---|---|---|---|---|---|---|---|---|---|
| 2×2 | 4 | 21,996 | 18,975 | 1.16× | 593.0 | 3.99 | 99.8 % | 168,643 | 0.80 |
| 4×4 | 16 | 6,028 | 4,903 | 1.23× | 153.2 | 15.46 | 96.6 % | 652,662 | 3.09 |
| 4×8 | 32 | 3,196 | 2,479 | 1.29× | 77.5 | 30.57 | 95.5 % | 1,290,843 | 6.11 |
| 8×4 | 32 | 3,396 | 2,607 | 1.30× | 81.5 | 29.07 | 90.8 % | 1,227,465 | 5.81 |
| 8×8 | 64 | 1,800 | 1,335 | 1.35× | 41.7 | 56.76 | 88.7 % | 2,397,004 | 11.35 |

![MAC per cycle](figures/perf_mac_per_cycle.png)

Observations:

* **Parallel MACs scale almost linearly.** 16× more PEs (2×2 → 8×8) gives 14.2× fewer cycles per image.
* **Utilization falls with ROWS because of padding.** Layer 2 has M = 10 neurons. With ROWS = 4 it runs 3 tiles (12 rows, 83 % useful); with ROWS = 8 it runs 2 tiles (16 rows, 62.5 % useful). That is why 4×8 (95.5 %) beats 8×4 (90.8 %) with the same number of PEs: for this network, wider is better than taller. `PERF_PE_ACTIVE`, which counts padding rows as busy, shows the array itself is 95.9–99.8 % busy in every configuration.
* **The pipelining benefit grows with array size.** Per-tile overhead (skew + drain ≈ ROWS + COLS) grows while K stays fixed, so the serial baseline wastes a larger fraction: 1.16× at 2×2, 1.35× at 8×8.
* **Fixed cost matters more for small K.** Layer 2 (K = 32) shows the largest relative overhead.

## 4. Batch size, latency and throughput (4×4, measured)

![utilization vs batch](figures/perf_utilisation_vs_batch.png)

| Images per run | Cycles | Cycles / image | MAC / cycle | PE util. | Run latency @100 MHz (assumed) |
|---|---|---|---|---|---|
| 4 (one batch tile, minimum) | 647 | 161.8 | 14.64 | 91.5 % | 6.5 µs |
| 16 | 2,471 | 154.4 | 15.33 | 95.8 % | 24.7 µs |
| 64 | 9,767 | 152.6 | 15.52 | **97.0 %** | 97.7 µs |

* **Latency:** the smallest unit of work is one batch tile (COLS = 4 images). Its two-layer latency is **647 cycles**. A single image costs the same as four, because the other three columns would be idle.
* **Throughput:** at 64 images per run the fixed per-layer cost is amortized to < 1 cycle/image. The measured steady state is **152.6 cycles/image = 15.52 useful MAC/cycle**, which is 97.0 % of the 16 MAC/cycle peak. At the assumed 100 MHz that would be about 655 k images/s or 3.1 GOPS. The theoretical peak of a 4×4 array at 100 MHz is 3.2 GOPS; that number is **not** a measured result.
* **Full test set (inference run):** 360 images in 6 runs of 60 took 54,954 cycles = **152.7 cycles/image** (`reports/inference.json`).

## 5. Optimizations explored

| # | Technique | Implementation | Measured / observed effect |
|---|---|---|---|
| 1 | Pipelining | every PE, skew line, post-processor stage registered; pipelined tile issue with a descriptor FIFO and back-to-back accumulation (result holding register) | 1.16×–1.35× vs serial baseline, 0 stall cycles, ≤ 20 overhead cycles per layer |
| 2 | Parallel MAC operations | ROWS × COLS PEs, parameterized | 3.99 → 56.76 MAC/cycle from 2×2 to 8×8 |
| 3 | Clock-enable power reduction | `ce` pin AND `CORE_CFG.CLK_EN` drives the enable of every core register | T7: with random `ce`, the active-cycle count is identical to the ungated run (e.g. 788 cycles for layer 2) and the gated cycles are counted separately (323). Results are bit-identical. See POWER_ANALYSIS |
| 4 | Operand isolation | `OPERAND_ISOLATION` parameter forces multiplier inputs to 0 when idle | **No benefit in this architecture**: +1.0 % toggles in a 50 %-bubble phase (POWER_ANALYSIS) |
| 5 | Memory access optimization | 4 INT8 values packed per 32-bit word; one weight word + one activation word per cycle; addresses generated incrementally; RAM output registers hold during stalls | 2 word reads feed 16 MACs → 0.5 byte/MAC from memory (4×4), 0.25 byte/MAC (8×8), vs 2 bytes/MAC for a scalar MAC |
| 6 | PE utilization | output tile inner loop, issue interval S = K, wide-array preference for small M | 97.0 % (4×4, 64 images); padding identified as the main loss |
| 7 | Data reuse | each fetched weight used COLS times, each activation ROWS times; hidden layer kept on chip (written back into IFM) | layer chaining needs no host traffic between layers |
| 8 | Fixed-point arithmetic | integer-only requantization (M0 · 2^−s), 4 requantizers shared row-serially instead of 16 | 4 instead of 16 32×17 multipliers with zero throughput loss (rows arrive on consecutive cycles); INT8 accuracy = float accuracy |

## 6. Resource vs performance trade-off

Pre-synthesis inventory (see SYNTHESIS_REPORT; RTL counts, not tool results):

| Array | Register bits | INT8 multipliers | MAC/cycle (measured) | MAC/cycle per INT8 multiplier |
|---|---|---|---|---|
| 2×2 | 2,238 | 4 | 3.99 | 1.00 |
| 4×4 | 3,651 | 16 | 15.46 | 0.97 |
| 4×8 | 5,759 | 32 | 30.57 | 0.96 |
| 8×4 | 5,269 | 32 | 29.07 | 0.91 |
| 8×8 | 8,721 | 64 | 56.76 | 0.89 |

Throughput per multiplier stays near 1 because the dataflow keeps the array fed. Register cost grows slower than PE count because the control, register file and memories are shared.
