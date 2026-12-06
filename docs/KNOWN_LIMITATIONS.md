# Known Limitations

Ordered by importance. Each item says what was not done and how to close it.

## 1. All simulation used the project's own simulator (pyvsim)

The build environment had no Icarus Verilog, Verilator or other HDL simulator, and no network access for installing one. `tools/pyvsim` (~2,900 lines of Python) was written for this project. It parses, elaborates and simulates the synthesizable SystemVerilog subset used here.

* It is **two-state** (0/1). Uninitialized registers and X-propagation are **not** modeled, so a missing reset that a four-state simulator would show as `X` could go unnoticed. The RTL resets every control register, and the regression includes reset tests, but this class of bug is not fully excluded.
* It has a semantic self-test (`tools/pyvsim/selftest/semantics_tb.sv`: nonblocking ordering, signed arithmetic, shifts, generate, functions, etc.), and every DUT is checked against independent reference models. Still, a bug that affects pyvsim *and* the reference in the same way cannot be ruled out.
* Parse error messages are sometimes poorly located (`<eof>:0`).

**To close:** `python scripts/run_unit_tests.py --sim icarus` (or `--sim verilator`), then the integration test as in USER_GUIDE §4. The Icarus/Verilator command lines are implemented in `scripts/common.py` but **have never been executed**. The RTL may need small adjustments if those tools reject a construct pyvsim accepts.

## 2. No synthesis, timing, implementation or power results

No Yosys/Vivado/Quartus was available (SYNTHESIS_REPORT). Unknown until a tool runs:

* whether every SystemVerilog construct is accepted by Yosys's front end (`sv2v` fallback provided);
* LUT count, real BRAM/DSP mapping, Fmax. The 100 MHz constraint is a target, not a result. The 32×17 requantizer multiply is the likely critical path;
* tool-estimated and measured power.

## 3. No hardware (board) validation

The design was never programmed into an FPGA. There is no board wrapper (pin constraints, host bridge).

## 4. Workload scope

* Only **fully-connected** layers. Convolution would need an im2col address mode or a line buffer. The address generator's activation stride is the starting point.
* Per-tensor quantization only (one M0/shift per layer), not per-channel.
* The dataset is scikit-learn *digits* (8×8, 1,797 images). It is real data, but small and easy; 95.83 % on it says nothing about MNIST or harder tasks. MNIST was not accessible offline.
* Batch granularity is COLS images. A single image uses 1/COLS of the array.

## 5. Interface scope

* AXI4-Lite only, 32-bit, no WSTRB, one outstanding transaction. There is no DMA or AXI-Stream data port, so front-door loading is slow (element per transaction).
* Host memory access is refused (SLVERR) while the core runs. There is no double-buffering of activations across runs.

## 6. Verification scope

* No formal verification. No functional/code coverage database (pyvsim has none); mutation testing (17/17) is the evidence instead.
* No gate-level simulation. No third-party AXI protocol checker.
* The lint latch check treats part-select assignments as whole-variable assignments.

## 7. Design observations

* `OPERAND_ISOLATION = 1` (default) slightly *increases* switching activity in this dataflow (POWER_ANALYSIS §3). Setting the default to 0 is recommended, and that configuration is verified at unit level; the default was kept to avoid re-baselining the mutation suite.
* `ROWS` must be a power of two (shift-based tile count in the controller); `COLS` is free.

## Exact commands to complete the untested parts locally

```bash
python scripts/run_unit_tests.py --sim icarus       # cross-simulator check (Icarus 12+)
python scripts/run_unit_tests.py --sim verilator    # Verilator 5+
python scripts/run_synthesis.py                     # with yosys (and sv2v) on PATH
vivado -mode batch -source syn/vivado/build.tcl     # utilization, timing, vectorless power
```
