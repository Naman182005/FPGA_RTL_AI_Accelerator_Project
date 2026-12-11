# Parameterized FPGA-Based AI Accelerator (RTL, INT8 Quantized Neural Network)

**Design and Implementation of a Parameterized FPGA-Based AI Accelerator Using RTL with Quantized Neural Network Processing**: internship project.

This is a synthesizable SystemVerilog accelerator for quantized neural-network inference. It is built around a parameterized **ROWS × COLS output-stationary systolic array** of INT8 MAC processing elements (default 4×4), with on-chip feature/weight/bias memories, a bias / requantization / activation / argmax post-processing pipeline, an AXI4-Lite control interface, a layer-level control FSM, an interrupt, and eight hardware performance counters.

The workload is a 64-32-10 MLP trained on the real **scikit-learn "digits"** dataset (8×8 handwritten digits). It runs on the RTL and is compared **bit-exactly** against a Python fixed-point reference model.

## Headline results (all from RTL simulation, see `reports/RESULTS_SUMMARY.md`)

| What | Result |
|---|---|
| RTL modules | 21 synthesizable modules (16 required + 5 supporting), lint-clean, latch-free |
| Unit tests | 10 self-checking testbenches, **344,706 checks, all PASS** |
| Integration tests | AXI front-door and `$readmemh` back-door runs, T1–T12, **PASS**; unit + integration also PASS with random initial register/RAM state |
| Mutation tests | 17 deliberately injected RTL bugs, every one detected by the testbenches |
| End-to-end inference | whole test split (360 images): **RTL 345/360 = 95.83 %**, identical to the Python INT8 model; **42,840 output values, 0 mismatches** |
| Performance (4×4, measured) | 152.6 cycles/image, 15.5 useful MAC/cycle, **97.0 % PE utilization** (64-image batch); pipelined tile issue is **1.23×** faster than the serial baseline |
| Array sweep | 2×2 … 8×8 all pass; 8×8 reaches 56.8 MAC/cycle (41.7 cycles/image) |
| Synthesis | Yosys / Vivado / Quartus **NOT AVAILABLE** in the build environment. Scripts and constraints are provided; only a pre-synthesis RTL inventory is reported |
| Power | No measured or tool-estimated power. A switching-activity proxy (bit toggles) is reported instead |

## Quick start

```bash
python scripts/run_all.py            # everything, in order, PASS/FAIL summary, exit code
```

Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\run_all.ps1
```

Requirements: Python ≥ 3.8 with NumPy and scikit-learn (Matplotlib for figures); see `requirements.txt`. No HDL simulator needs to be installed: the flow uses the project's own SystemVerilog simulator `tools/pyvsim` (pure Python, see below). Icarus Verilog / Verilator are used automatically by `--sim icarus|verilator` if installed.

Individual steps: see [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md).

| Script (`scripts/`, also `.sh` / `.ps1`) | Does |
|---|---|
| `setup_environment.py` | tool inventory (NOT AVAILABLE for missing optional tools), structure check, simulator self-test |
| `compile_rtl.py` | RTL lint (synthesis hygiene + latch analysis), elaborate the top level and all 12 testbenches |
| `run_unit_tests.py` | 10 unit testbenches |
| `run_integration_tests.py` | top-level tests (back-door and AXI front-door loading) |
| `run_mutation_tests.py` | injects 17 bugs, each must be caught |
| `run_regression.py` | environment → model → compile → unit (zero + random initial state) → integration (zero + random) → mutation |
| `run_inference.py` | 360-image inference on the RTL vs the Python model |
| `run_performance.py` | array-size and batch-size sweep, baseline vs optimized |
| `run_power_proxy.py` | switching-activity experiment (operand isolation on/off) |
| `run_synthesis.py` | Yosys / Vivado / Quartus if installed + pre-synthesis inventory |
| `generate_reports.py` | figures + `reports/RESULTS_SUMMARY.md` |
| `run_all.py` | all of the above |
| `check_no_comments.py` | verifies that no source file contains a comment or docstring |

## Important: how the results were produced (read this)

The build environment had **no Icarus Verilog, Verilator, Yosys, Vivado or Quartus**, and package installation was blocked. Rather than stop at unexecuted source code, the project includes **`tools/pyvsim`**, a small event-driven simulator for the synthesizable SystemVerilog subset used here, written for this project. Every simulation result in this repository comes from pyvsim. Consequences:

* pyvsim has a semantic self-test (`tools/pyvsim/selftest/semantics_tb.sv`), and the testbenches compare against an independent Python model. Mutation testing shows the checks catch real bugs. pyvsim is still **not** a qualified commercial simulator. Re-running the regression on Icarus/Verilator (`python scripts/run_unit_tests.py --sim icarus`) is the first recommended step on a machine that has them; see `docs/KNOWN_LIMITATIONS.md`.
* **No gate-level synthesis, timing analysis, FPGA implementation, board test or power measurement was performed.** The synthesis scripts (`syn/`) and constraints (`constraints/`) are provided but unexecuted. Frequencies used for "per second" figures are labeled **assumed (100 MHz)**.

## Source-code comment policy

Source files (`.sv`, `.svh`, `.py`, `.sh`, `.ps1`, `.tcl`, `.ys`, `.xdc`, `.sdc`, `requirements.txt`, `.gitignore`) contain no comments, docstrings, shebang lines or commented-out code; names carry the meaning, and this documentation set describes the design. `python scripts/check_no_comments.py` verifies the rule (97 files checked, 0 comments). Shell wrappers are started with `sh scripts/<name>.sh`. The generated `data/generated/net_config.svh` is also comment-free.

## Repository layout

```
rtl/            21 synthesizable SystemVerilog modules
tb/unit/        10 unit testbenches          tb/integration/  top-level testbench
tb/perf/        switching-activity testbench tb/common/       AXI-Lite BFM, helpers
model/          Python training, quantization, bit-exact golden model, vector export
data/generated/ hex memory images, expected outputs, net_config.svh (generated)
scripts/        automation (Python + .sh + .ps1 wrappers)
syn/            Yosys (.ys), Vivado (build.tcl), Quartus (build.tcl) scripts
constraints/    accelerator_top.xdc / .sdc (100 MHz)
tools/pyvsim/   project SystemVerilog simulator (pure Python)
reports/        JSON results, RESULTS_SUMMARY.md, simulation logs
docs/           documentation, diagrams/, figures/
build/          scratch outputs (regenerated, not needed in version control)
```

## Documentation

[Project overview](docs/PROJECT_OVERVIEW.md) · [System architecture & register map](docs/SYSTEM_ARCHITECTURE.md) · [RTL design](docs/RTL_DESIGN.md) · [Verification plan](docs/VERIFICATION_PLAN.md) · [Verification results](docs/VERIFICATION_RESULTS.md) · [Synthesis report](docs/SYNTHESIS_REPORT.md) · [Performance analysis](docs/PERFORMANCE_ANALYSIS.md) · [Power analysis](docs/POWER_ANALYSIS.md) · [User guide](docs/USER_GUIDE.md) · [Internship report](docs/INTERNSHIP_PROJECT_REPORT.md) · [Interview questions](docs/INTERVIEW_QUESTIONS.md) · [Known limitations](docs/KNOWN_LIMITATIONS.md) · [Development log](DEVELOPMENT_LOG.md) · [Completion checklist](PROJECT_COMPLETION_CHECKLIST.md)

## System Architecture & Control Flow Diagrams

### Top-Level Hardware Architecture
![System Architecture](docs/diagrams/system_architecture.png)

### Systolic Array & Post-Processing Dataflow
![Hardware Dataflow](docs/diagrams/dataflow.png)

### Accelerator Controller FSM (`IDLE ? CHECK ? RUN ? DRAIN ? DONE`)
![Controller FSM](docs/diagrams/controller_fsm.png)

### AXI4-Lite Host-to-Core Transaction Sequence
![Control Flow Sequence](docs/diagrams/control_flow.png)

### RTL Module Hierarchy (21 Synthesizable SystemVerilog Modules)
![RTL Module Hierarchy](docs/diagrams/module_hierarchy.png)

## System Architecture & Execution Diagrams

### Top-Level System Architecture
![System Architecture](docs/diagrams/system_architecture.png)

### RTL Module Hierarchy
![Module Hierarchy](docs/diagrams/module_hierarchy.png)

### Systolic Array Dataflow
![Dataflow](docs/diagrams/dataflow.png)

### Control Flow & Controller FSM
![Control Flow](docs/diagrams/control_flow.png)
![Controller FSM](docs/diagrams/controller_fsm.png)

---

## Simulation Waveforms, Performance & Power Results

### Systolic Array Simulation Waveform
![Systolic Array Waveform](docs/figures/waveform_systolic_array.png)

### Throughput & Utilization Benchmarks
| Cycles per Image | MACs per Cycle | Utilization vs. Batch Size |
| :---: | :---: | :---: |
| ![Cycles per Image](docs/figures/perf_cycles_per_image.png) | ![MAC per Cycle](docs/figures/perf_mac_per_cycle.png) | ![Utilisation vs Batch](docs/figures/perf_utilisation_vs_batch.png) |

### Operand Isolation Power Toggle Activity
![Power Toggle Activity](docs/figures/power_toggle_activity.png)

## System Architecture & Execution Diagrams

### Top-Level System Architecture
![System Architecture](docs/diagrams/system_architecture.png)

### RTL Module Hierarchy
![Module Hierarchy](docs/diagrams/module_hierarchy.png)

### Systolic Array Dataflow
![Dataflow](docs/diagrams/dataflow.png)

### Control Flow & Controller FSM
![Control Flow](docs/diagrams/control_flow.png)
![Controller FSM](docs/diagrams/controller_fsm.png)

---

## Simulation Waveforms, Performance & Power Results

### Systolic Array Simulation Waveform
![Systolic Array Waveform](docs/figures/waveform_systolic_array.png)

### Throughput & Utilization Benchmarks
| Cycles per Image | MACs per Cycle | Utilization vs. Batch Size |
| :---: | :---: | :---: |
| ![Cycles per Image](docs/figures/perf_cycles_per_image.png) | ![MAC per Cycle](docs/figures/perf_mac_per_cycle.png) | ![Utilisation vs Batch](docs/figures/perf_utilisation_vs_batch.png) |

### Operand Isolation Power Toggle Activity
![Power Toggle Activity](docs/figures/power_toggle_activity.png)

## System Architecture & Execution Diagrams

### Top-Level System Architecture
![System Architecture](docs/diagrams/system_architecture.png)

### RTL Module Hierarchy
![Module Hierarchy](docs/diagrams/module_hierarchy.png)

### Systolic Array Dataflow
![Dataflow](docs/diagrams/dataflow.png)

### Control Flow & Controller FSM
![Control Flow](docs/diagrams/control_flow.png)
![Controller FSM](docs/diagrams/controller_fsm.png)

---

## Simulation Waveforms, Performance & Power Results

### Systolic Array Simulation Waveform
![Systolic Array Waveform](docs/figures/waveform_systolic_array.png)

### Throughput & Utilization Benchmarks
| Cycles per Image | MACs per Cycle | Utilization vs. Batch Size |
| :---: | :---: | :---: |
| ![Cycles per Image](docs/figures/perf_cycles_per_image.png) | ![MAC per Cycle](docs/figures/perf_mac_per_cycle.png) | ![Utilisation vs Batch](docs/figures/perf_utilisation_vs_batch.png) |

### Operand Isolation Power Toggle Activity
![Power Toggle Activity](docs/figures/power_toggle_activity.png)
