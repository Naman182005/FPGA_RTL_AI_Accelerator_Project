# Synthesis Report

## 1. Status: be precise about what exists

| Result category | Status | Evidence |
|---|---|---|
| RTL simulation results | **Executed** (project simulator pyvsim) | `reports/*.json`, `reports/logs/` |
| Generic synthesis results (Yosys `synth`) | **NOT AVAILABLE**: Yosys not installed, package installation blocked | `reports/synthesis.json` → `"yosys": "NOT AVAILABLE"` |
| FPGA-specific synthesis / implementation (Vivado, Quartus, Yosys `synth_xilinx`) | **NOT AVAILABLE** | same |
| Timing closure / critical path from a tool | **NOT AVAILABLE** | — |
| Estimated power (tool) | **NOT AVAILABLE** | see POWER_ANALYSIS |
| Measured power / board test | **NOT AVAILABLE**: no board | — |
| Pre-synthesis RTL inventory | **Executed**: elaboration statistics, *not* synthesis | `reports/synthesis.json` → `rtl_inventory` |

No LUT count, no Fmax and no utilization percentage of any FPGA is claimed.

## 2. Provided synthesis collateral (ready to run, unexecuted)

| File | Purpose |
|---|---|
| `syn/yosys/synth_generic.ys` | technology-independent `synth`, `stat`, `check -assert` |
| `syn/yosys/synth_xilinx.ys` | `synth_xilinx -family xc7`, `stat -tech xilinx` (LUT/FF/BRAM/DSP counts), netlist |
| `syn/yosys/synth_ice40.ys` | iCE40 statistics (informational; the design needs more DSPs than an UP5K has) |
| `syn/vivado/build.tcl` | out-of-context synthesis + place & route for xc7a35tcpg236-1: utilization, timing summary, clock utilization, vectorless power |
| `syn/quartus/build.tcl` | Cyclone V 5CSEMA5F31C6 compile with virtual pins |
| `constraints/accelerator_top.xdc` / `.sdc` | 100 MHz clock (10 ns), 0.2 ns uncertainty, I/O delays (40 % budget), false path on asynchronous `rst_n` |
| `scripts/run_synthesis.py` | runs whichever tool is installed, parses Yosys `stat`, counts warnings; converts with `sv2v` first if available |

The RTL follows FPGA inference templates: simple-dual-port RAM with registered read, synchronous reset, flip-flop clock enables, `*` operators for DSP inference, and no latches (checked by `rtl_lint.py` L7). It has **not** been run through a synthesis front end. In particular, Yosys's native SystemVerilog parser supports only a subset of SV, so `sv2v` or the yosys-slang plugin may be needed. This is listed in KNOWN_LIMITATIONS.

## 3. Pre-synthesis RTL inventory (executed)

`run_synthesis.py` elaborates `accelerator_top` at five array sizes and counts what the RTL **declares**: every flip-flop bit (scalar registers + register arrays such as skew lines and FIFO), every RAM bit, and every multiplier with its operand widths. Synthesis may remove constant or unused registers, or duplicate logic, so treat these as an RTL-level inventory, not a utilization report.

| Array | Register bits | RAM bits (4 buffers) | INT8 multipliers | All multipliers | Module instances |
|---|---|---|---|---|---|
| 2×2 | 2,238 | 55,296 | 4 | 8 | see `reports/synthesis.json` |
| **4×4** | **3,651** | **108,544** | **16** | **22** | |
| 4×8 | 5,759 | 182,272 | 32 | 42 | |
| 8×4 | 5,269 | 141,312 | 32 | 38 | |
| 8×8 | 8,721 | 215,040 | 64 | 74 | |

4×4 multiplier inventory: 16 × (8×8) in the PEs, 4 × (32×17) requantizers, 1 × (16×16) shared range-check multiplier in the controller, 1 × (11×2) narrow index multiply in `postprocess_unit` (maps to LUTs).

### Analytic Xilinx 7-series mapping (estimate, labeled)

Derived by `run_synthesis.py` from the inventory using 7-series primitive aspect ratios. This is **not** tool output.

| 4×4 memory | Size | Estimated primitive |
|---|---|---|
| IFM | 2048 × 32 | 2 × RAMB36 |
| WGT | 1024 × 32 | 1 × RAMB36 |
| BIAS | 64 × 32 | LUTRAM / FF (2,048 bits) |
| OFM | 256 × 32 | 1 × RAMB18 |
| **total** | | **3.5 RAMB36 equivalents** |

DSP48E1 estimate: 16 (8×8, if mapped to DSPs) + 4 × 2 (32×17 needs a 2-DSP cascade) + 1 (16×16) = **25**. Vivado commonly implements 8×8 products in LUTs or packs two into one DSP, so the real number may be lower. An Artix-7 35T has 50 RAMB36 and 90 DSP48E1, so the 4×4 configuration is expected to fit comfortably; this remains a projection until a tool run confirms it.

## 4. Expected critical paths (design analysis, not timing results)

Without a timing tool, the following are the longest register-to-register paths **by inspection**. They are the first places to look when timing is run:

1. **Requantizer multiply** (`quantization_unit` stage 1): 32 × 17 signed multiply. It needs a 2-DSP cascade on 7-series. If 100 MHz is not met, add the DSP's internal M/P register (one extra pipeline stage; the post-processor is valid-tagged so latency can be increased locally).
2. **Requantizer round/shift/saturate** (stage 2): 49-bit add, variable arithmetic barrel shift (0–47), add, compare.
3. **PE accumulate + saturate**: 8×8 multiply → 33-bit add → overflow detect → mux, all in one cycle. On an FPGA, the multiply-add maps to the DSP48 (A·B+P), but saturation logic follows it.
4. **Controller CHECK arithmetic**: shared 16×16 multiply + compare; already spread over 3 cycles.

## 5. Warnings

The project lint (`reports/rtl_lint.json`) passes rules L1–L7 on all 21 files (11 `always_comb` blocks latch-checked). The pyvsim elaboration of `accelerator_top` reports no width or connection warnings. Synthesis-tool warnings (e.g. Vivado unused-signal or DSP-packing messages) are unknown until a tool is run. `run_synthesis.py` stores the first 20 Yosys warnings and the warning count in `reports/synthesis.json` when Yosys is present.

## 6. Commands to complete synthesis locally

```bash
# open source
sudo apt install yosys            # or the OSS CAD Suite
python scripts/run_synthesis.py   # runs the three Yosys flows, parses stat
# AMD/Xilinx
vivado -mode batch -source syn/vivado/build.tcl          # reports in build/vivado/
# Intel
mkdir -p build/quartus && cd build/quartus && quartus_sh -t ../../syn/quartus/build.tcl
```
