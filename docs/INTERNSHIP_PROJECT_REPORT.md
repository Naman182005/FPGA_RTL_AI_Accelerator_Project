# Design and Implementation of a Parameterized FPGA-Based AI Accelerator Using RTL with Quantized Neural Network Processing

*Internship project report*

---

## 1. Abstract

This project designs a synthesizable, parameterized accelerator for INT8 quantized neural-network inference, implements it in SystemVerilog, and verifies it against a bit-exact software model. The core is an output-stationary systolic array of ROWS × COLS multiply-accumulate processing elements (default 4 × 4) with 32-bit saturating accumulators. It is fed from on-chip input, weight and bias memories and followed by a pipelined bias / fixed-point requantization / activation / argmax unit. It is controlled through an AXI4-Lite register interface with a hardware-validated layer configuration, an interrupt and eight performance counters.

A 64-32-10 multilayer perceptron was trained on the scikit-learn *digits* dataset of real handwritten digits and quantized to INT8 with integer-only requantization. On the 360-image test split, the RTL classifies 345 images correctly (95.83 %). That is identical to the Python INT8 and float32 models, and 42,840 intermediate and output values match the fixed-point model with zero mismatches.

Measured in cycle-accurate simulation, the 4 × 4 array needs 152.6 cycles per image at 97.0 % PE utilization. Pipelined tile issue is 1.16–1.35× faster than a serial baseline, and scaling from 2 × 2 to 8 × 8 reduces cycles per image by 14.2×. Verification comprises 10 unit testbenches (344,706 checks), a 12-part integration test, runs with random initial state, and a 17-mutant fault-injection campaign in which every injected bug was detected.

No HDL simulator or synthesis tool was available in the development environment. All simulation therefore used a purpose-built SystemVerilog-subset simulator, and synthesis, timing and power results are explicitly not claimed.

## 2. Introduction

Neural-network inference is dominated by multiply-accumulate (MAC) operations. CPUs execute them largely sequentially, and GPUs need large batches and high power to be efficient. FPGAs allow a datapath tailored to the workload: many narrow integer MACs operating in parallel, fed from on-chip memory with data reuse, at a few watts. Quantizing networks from 32-bit floating point to 8-bit integers reduces multiplier area, memory size and bandwidth by about 4× and, with careful calibration, costs little accuracy [3, 6].

This project builds such an accelerator from the RTL up, following practices used in industry hardware teams: parameterized modules, synthesizable coding rules, self-checking verification against a golden model, automated regression, and honest separation of measured, estimated and unavailable results.

## 3. Problem statement

Design a parameterized FPGA accelerator that executes INT8-quantized neural-network inference with:

* a systolic array of signed INT8 MAC processing elements (4 × 4 initially), with at least 32-bit accumulation, saturation, synchronous reset, clock enable and proper pipeline control;
* on-chip input, weight, bias and output memories with clearly defined interfaces;
* bias addition, requantization, ReLU and output classification in hardware;
* a host control interface with configuration registers, completion status/interrupt and performance counters.

Then demonstrate, with reproducible automation, that the hardware produces exactly the results of a fixed-point software reference on a real workload, and characterize its performance and cost.

## 4. Project objectives

1. Architecture: a complete accelerator with the 15 blocks listed in the brief, parameterized in data width, accumulator width and array dimensions.
2. Workload: train and quantize a small but real network; export hardware memory images and expected outputs.
3. RTL: 16 required modules plus any architecturally necessary ones, lint-clean and latch-free.
4. Verification: unit and integration testbenches covering the 15 required test categories, bit-exact end-to-end comparison, regression with nonzero exit on failure.
5. Synthesis readiness: scripts and timing constraints for Yosys, Vivado and Quartus.
6. Optimization: implement and measure baseline versus optimized scheduling; evaluate clock-enable gating and operand isolation.
7. Documentation and a reproducible one-command flow.

## 5. Literature and technology background

**Systolic arrays.** Kung [1] introduced systolic architectures: regular arrays of simple processing elements through which data pulses rhythmically, so that each operand fetched from memory is used many times. Google's TPU [2] applied a 256 × 256 weight-stationary systolic array to datacenter inference. Dataflow taxonomies (weight-, output-, row-stationary) are surveyed by Chen et al. [4] and Sze et al. [5]. In an **output-stationary** array, each PE keeps its partial sum while weights and activations stream through. No partial sums move, and the reduction length is not limited by the array size.

**Quantization.** Jacob et al. [3] define integer-only inference: a real value r is represented as r = S·(q − Z), and the rescaling between layers by the real factor S_in·S_w / S_out is implemented as an integer multiplier M0 and a right shift. Krishnamoorthi [6] shows that per-tensor symmetric INT8 weights and post-training calibration preserve accuracy for many networks.

**FPGA accelerators.** Zhang et al. [7] showed that FPGA CNN accelerators are bounded by either compute or memory bandwidth (roofline analysis), motivating on-chip data reuse. 7-series FPGAs provide DSP48E1 slices (25 × 18 multipliers with a 48-bit accumulator) [8] and 36 Kb block RAMs [9]; the design's arithmetic and memories are sized with these primitives in mind.

**Interfaces and languages.** AXI4-Lite [10] is the standard memory-mapped control interface in FPGA SoCs. The RTL uses the synthesizable subset of SystemVerilog [11]. The dataset is the UCI optical handwritten digits set [12] as distributed with scikit-learn [13].

## 6. Proposed architecture

(Details: SYSTEM_ARCHITECTURE.md.)

![architecture](diagrams/system_architecture.png)

One accelerator run executes one fully-connected layer Y = act(requant(W·X + b)) on a batch of NB·COLS samples. The array processes a **tile** (ROWS output neurons × COLS samples) over K beats. Each beat reads one weight word (ROWS INT8 weights) and one activation word (COLS INT8 activations), and skew registers align them so that PE(i, j) accumulates W[i]·X[j]. Each fetched weight is reused COLS times and each activation ROWS times.

When a tile finishes, every accumulator copies its result into a holding register, so the next tile starts the next cycle. Finished rows leave the array on consecutive cycles into a row-serial post-processor with COLS lanes. Each lane performs a 32-bit saturating bias add, a 32 × 17 requantization multiply, a round-half-up arithmetic shift, a zero-point add, INT8 saturation and activation (identity, ReLU or ReLU-clip). Results go to the output memory, or back into the input memory so the next layer can use them without host involvement. An optional argmax unit writes the class index per sample.

The controller FSM (IDLE → CHECK → RUN → DRAIN → DONE) snapshots the configuration, validates it in hardware (11 error classes), schedules tiles in pipelined or serial (baseline) mode, and raises DONE/interrupt.

## 7. RTL implementation

(Details: RTL_DESIGN.md.) 21 modules: the 16 required by the brief plus `axi_lite_slave`, `postprocess_unit`, `argmax_unit`, `sdp_ram` and `sync_fifo`. Key implementation choices:

* explicit widths and `signed` operands everywhere; 33-bit intermediate sums with two-bit overflow detection for saturation; full-precision 49-bit requantization product;
* synchronous active-high reset internally, with a 2-flop synchronizer for the external active-low reset and a software core reset;
* every core register has a clock enable (`ce & CORE_CFG.CLK_EN`) for stall-free freezing and power reduction;
* simple-dual-port RAM inference template with registered, enable-held read data;
* a project lint script enforces seven rules, including a definite-assignment analysis that proves no `always_comb` block infers a latch.

## 8. AI quantization methodology

**Dataset:** scikit-learn *digits*, 1,797 real 8 × 8 grayscale images (16 levels), split 1,437 train / 360 test with seed 2026. MNIST was not accessible offline. Digits is real handwritten data but much smaller and easier than MNIST.

**Training:** a 64-32-10 MLP with ReLU, trained in float32 with NumPy mini-batch SGD (60 epochs, learning rate 0.05, batch 32, fixed seed). Float accuracy: 98.9 % train, 95.83 % test.

**Quantization (post-training, per-tensor):**

| Tensor | Scheme | Value |
|---|---|---|
| input x | pixels scaled to [0, 1], symmetric INT8, zero point 0 | S_x = 1/127 |
| weights W1, W2 | symmetric INT8 from max \|w\| | S_w1 = 0.00902, S_w2 = 0.01099 |
| biases | INT32 with scale S_in·S_w of their layer | ranges [−859, 4324], [−665, 345] |
| hidden h | calibrated at the 99.9th percentile of training activations | S_h = 0.0400 |
| logits | calibrated on training data | S_o = 0.1319 |
| requantization | M = S_in·S_w / S_out ≈ M0 · 2^−shift, M0 16-bit | layer 1: M0 = 59,583, shift 25; layer 2: M0 = 55,898, shift 24 |

The hardware computes `y = sat8(((acc + b) · M0 + 2^(shift−1)) >> shift + zp)`, followed by the activation. The golden model `hw_layer()` implements exactly this with Python integers.

**Result:** the INT8 model reaches 95.83 % on the test split and agrees with the float model on 100 % of test predictions, so quantization caused no measurable accuracy loss on this dataset. The 32-bit accumulators never saturated for this network (|acc| ≤ 64·128·128 = 2^20 plus bias).

## 9. Verification methodology

(Details: VERIFICATION_PLAN.md, VERIFICATION_RESULTS.md.)

* 10 self-checking unit testbenches, with exhaustive testing where feasible (all 65,536 INT8 products, all activation inputs), seeded random stimulus with scoreboards elsewhere, and immediate assertions on protocol invariants.
* An integration testbench with 12 tests: reset and discovery, register access and SLVERR, memory loading via `$readmemh` *and* via AXI4-Lite, both layers against the golden model, serial baseline, random clock enable, invalid configurations, start-while-busy, access-while-busy, soft reset mid-run and bias saturation.
* End-to-end inference of all 360 test images, compared bit-exactly and by accuracy.
* Every unit and integration test is also run with **random initial register and RAM state**, to expose missing resets in the two-state simulator.
* **Mutation testing:** 17 realistic bugs injected one at a time; all 17 detected.
* **Tooling constraint:** no HDL simulator was installed and package installation was blocked. A SystemVerilog-subset event-driven simulator (`tools/pyvsim`, about 2,900 lines of Python, with a semantic self-test) was written to execute the testbenches. Its results should be confirmed on Icarus Verilog or Verilator; the regression supports both.

A testbench weakness was found and fixed during the project. When the memory-image files were missing, the integration testbench compared an all-zero network against all-zero expectations and passed vacuously. The automated flow was already protected by its accuracy cross-check. Even so, the testbenches now check that their data is non-empty, and the harness fails any run that reports a missing input file.

## 10. Synthesis results

No synthesis tool was available, so **no synthesis, utilization, timing or implementation results exist** (SYNTHESIS_REPORT.md). Delivered instead: Yosys scripts (generic, Xilinx 7-series, iCE40), a Vivado out-of-context synthesis + implementation script for an Artix-7 35T, a Quartus script for a Cyclone V, and XDC/SDC constraints for 100 MHz.

A pre-synthesis inventory of the 4 × 4 configuration from RTL elaboration shows 3,651 register bits, 108,544 RAM bits, sixteen 8 × 8 multipliers, four 32 × 17 multipliers and one 16 × 16 multiplier. An analytic 7-series mapping estimates about 3.5 RAMB36 and about 25 DSP48E1, well within an Artix-7 35T (50 RAMB36, 90 DSP). This is an estimate, not a tool result.

## 11. Performance analysis

(Details: PERFORMANCE_ANALYSIS.md. All values measured in simulation with the on-chip counters.)

| Configuration | Cycles / image | MAC / cycle | PE utilization | Speed-up vs serial |
|---|---|---|---|---|
| 2 × 2, 32 images | 593.0 | 3.99 | 99.8 % | 1.16× |
| 4 × 4, 32 images | 153.2 | 15.46 | 96.6 % | 1.23× |
| 4 × 8, 32 images | 77.5 | 30.57 | 95.5 % | 1.29× |
| 8 × 4, 32 images | 81.5 | 29.07 | 90.8 % | 1.30× |
| 8 × 8, 32 images | 41.7 | 56.76 | 88.7 % | 1.35× |
| 4 × 4, 64 images | 152.6 | 15.52 | 97.0 % | 1.23× |

Latency of the smallest batch (4 images, 4 × 4) is 647 cycles for both layers. At an assumed 100 MHz clock (not timing-verified), the 4 × 4 design would process about 655,000 images/s (3.1 GOPS).

Utilization losses come from layer-level fill and drain (about 20 cycles per layer) and from padding when the number of neurons is not a multiple of ROWS (layer 2 has 10 neurons). For this network, a 4 × 8 array is therefore more efficient than 8 × 4.

## 12. Power considerations

(Details: POWER_ANALYSIS.md.) No power was measured or estimated by a tool. Two RTL-level experiments were run:

* **Clock enable:** gating the core freezes every core register (zero register switching). The workload's active-cycle count is unchanged, and gated cycles are counted in `PERF_CE_OFF` (e.g. 323 of 1,111 layer-2 cycles in the random-enable test).
* **Operand isolation:** counting every bit toggle in the 4 × 4 array, forcing idle multiplier inputs to zero changed nothing when the array was busy, and *increased* total switching by 1.0 % (+6.1 % at the multiplier inputs) with 50 % bubbles. The operands are already held by data-gated registers, so isolation only adds transitions. The negative result is reported and `OPERAND_ISOLATION = 0` is recommended.

## 13. Results and discussion

All acceptance criteria that could be executed in the environment were met: all RTL compiles, all unit and integration tests pass (with zero and random initial state), the RTL is bit-exact with the fixed-point model on the full test split, and the regression and `run_all` automation work and exit nonzero on failure (verified with injected faults). The design reaches 97 % PE utilization at moderate batch sizes, and the measured scaling with array size is close to linear.

The most important qualification is tooling. Results come from a simulator written within the project, and the design has never been through synthesis. The verification evidence (independent reference models, exhaustive unit tests, mutation testing, random initialization) makes a functional error unlikely, but cross-simulation and synthesis remain the first steps of any continuation.

Lessons learned:

1. Hardware-level configuration checking catches host mistakes that would otherwise silently corrupt memory.
2. Measured "optimizations" must actually be measured: operand isolation, a textbook power technique, did not help this dataflow.
3. A testbench can pass for the wrong reason, which is why the flow checks results against an independent model, injects faults, and rejects empty inputs.

## 14. Limitations

(Full list: KNOWN_LIMITATIONS.md.)

* simulation on a project-written, two-state simulator only;
* no synthesis, timing, power or board results;
* fully-connected layers only, per-tensor quantization;
* small dataset;
* AXI4-Lite only, without a bulk data port.

## 15. Future scope

* Cross-verify on Icarus Verilog / Verilator; add formal property checks (SymbiYosys) for the FIFO, AXI slave and controller.
* Synthesize with Yosys and Vivado, close timing at 100 MHz or higher (pipelining the requantizer multiply if needed), and report utilization and vectorless power.
* Board bring-up on an Artix-7 board with a UART- or PCIe-to-AXI bridge; measure throughput and power.
* Add an AXI-Stream/DMA data port and double-buffered activation memories to overlap loading with computation.
* Support convolution (im2col address generation), per-channel quantization and larger arrays; evaluate MNIST and CIFAR-10.

## 16. Conclusion

A complete, parameterized INT8 systolic-array accelerator was designed in synthesizable SystemVerilog, together with a quantized workload, a bit-exact reference model, a thorough self-checking verification environment and a one-command reproducible flow. On real handwritten-digit data the hardware matches the software model exactly and achieves 95.83 % accuracy. The 4 × 4 array sustains 97 % utilization, and pipelined scheduling improves throughput by up to 1.35× over the baseline. The project documents precisely which results were executed and which require tools that were unavailable, and it provides the scripts to complete those steps.

## 17. References

1. H. T. Kung, "Why systolic architectures?", *IEEE Computer*, vol. 15, no. 1, pp. 37–46, 1982.
2. N. P. Jouppi et al., "In-datacenter performance analysis of a tensor processing unit," *Proc. 44th Int. Symp. Computer Architecture (ISCA)*, 2017.
3. B. Jacob et al., "Quantization and training of neural networks for efficient integer-arithmetic-only inference," *Proc. IEEE CVPR*, 2018.
4. Y.-H. Chen, T. Krishna, J. Emer, V. Sze, "Eyeriss: An energy-efficient reconfigurable accelerator for deep convolutional neural networks," *IEEE J. Solid-State Circuits*, vol. 52, no. 1, pp. 127–138, 2017.
5. V. Sze, Y.-H. Chen, T.-J. Yang, J. Emer, "Efficient processing of deep neural networks: A tutorial and survey," *Proc. IEEE*, vol. 105, no. 12, pp. 2295–2329, 2017.
6. R. Krishnamoorthi, "Quantizing deep convolutional networks for efficient inference: A whitepaper," arXiv:1806.08342, 2018.
7. C. Zhang et al., "Optimizing FPGA-based accelerator design for deep convolutional neural networks," *Proc. ACM/SIGDA FPGA*, 2015.
8. Xilinx (AMD), *7 Series DSP48E1 Slice User Guide*, UG479.
9. Xilinx (AMD), *7 Series FPGAs Memory Resources User Guide*, UG473.
10. Arm, *AMBA AXI and ACE Protocol Specification*, IHI 0022.
11. IEEE Std 1800-2017, *IEEE Standard for SystemVerilog — Unified Hardware Design, Specification, and Verification Language*.
12. E. Alpaydin, C. Kaynak, "Optical Recognition of Handwritten Digits," UCI Machine Learning Repository, 1998.
13. F. Pedregosa et al., "Scikit-learn: Machine learning in Python," *J. Machine Learning Research*, vol. 12, pp. 2825–2830, 2011.
