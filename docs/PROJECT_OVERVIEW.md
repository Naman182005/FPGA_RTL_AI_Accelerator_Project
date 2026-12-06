# Project Overview

**Title:** Design and Implementation of a Parameterized FPGA-Based AI Accelerator Using RTL with Quantized Neural Network Processing

## Goal

Build, verify and characterize a synthesizable, parameterized accelerator that runs INT8-quantized neural-network inference, from a trained model to bit-exact hardware results, with an automated, reproducible flow and honest reporting of what was and was not executed.

## What was built

| Area | Deliverable |
|---|---|
| Architecture | output-stationary ROWS×COLS systolic array (default 4×4) with INT8 MACs and 32-bit saturating accumulators; four on-chip memories; bias / requantization / activation / argmax pipeline; AXI4-Lite register interface; control FSM with hardware configuration checking; interrupt; 8 performance counters; clock enable; soft reset |
| RTL | 21 SystemVerilog modules (`rtl/`) |
| AI model | 64-32-10 MLP trained with NumPy on scikit-learn *digits* (real handwritten digits), quantized to INT8 with fixed-point requantization, bit-exact Python golden model, hex export (`model/`) |
| Verification | 10 unit testbenches + integration testbench (12 tests, back-door and AXI front-door), 17-mutant mutation suite, 360-image inference comparison |
| Performance | measured cycles for 5 array sizes and 3 batch sizes, baseline (serial) vs optimized (pipelined) |
| Power | switching-activity experiment (operand isolation), clock-enable gating measurement |
| Synthesis | Yosys / Vivado / Quartus scripts, XDC/SDC constraints, pre-synthesis RTL inventory |
| Automation | 12 Python scripts with `.sh` and `.ps1` wrappers; `python scripts/run_all.py` runs everything |
| Docs | this folder, diagrams, figures, internship report |

## Key results

| | |
|---|---|
| Functional | all unit (344,706 checks), integration, mutation (17/17) tests pass |
| Accuracy | RTL 345/360 = 95.83 % on the digits test split, identical to the Python INT8 and float models |
| Bit-exactness | 42,840 output values, 0 mismatches |
| Throughput (4×4) | 152.6 cycles/image, 15.5 MAC/cycle, 97.0 % PE utilization (measured) |
| Optimization | pipelined tile issue 1.16×–1.35× faster than the serial baseline |
| Scaling | 2×2 → 8×8: 14.2× fewer cycles per image |

## Toolchain reality

Icarus, Verilator, Yosys, Vivado and Quartus were all unavailable, and installs were blocked. All simulation ran on a project-written simulator (`tools/pyvsim`). Synthesis, timing and power were **not** executed; scripts and constraints are provided. See KNOWN_LIMITATIONS.

## Feature status

| Feature (brief Phase 7) | Status |
|---|---|
| Programmable array dimensions | **implemented** as synthesis parameters (ROWS, COLS), verified 2×2…8×8 |
| Configurable activation functions | **implemented**: identity, ReLU, ReLU-clip (run-time ACT_CFG) |
| Programmable quantization parameters | **implemented**: MULT, SHIFT, ZP registers per layer |
| Multiple inference configurations | **implemented**: any FC layer shape within memory limits; layer chaining via DST_SEL; serial/pipelined mode |
| Performance monitoring registers | **implemented**: 8 saturating counters |
| Configurable clock enable | **implemented**: `ce` pin & CORE_CFG.CLK_EN |
| Memory initialization from Python files | **implemented**: `*_INIT` parameters, `$readmemh` |
| Modular interface for AXI integration | **implemented**: AXI4-Lite slave separated from register decode |
| Convolution layers, per-channel quantization, DMA / AXI-Stream, run-time array reconfiguration, board wrapper | **future extensions, not implemented** |
