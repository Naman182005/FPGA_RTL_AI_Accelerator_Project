# Power Analysis

## 1. What can and cannot be claimed

| Category | Status in this project |
|---|---|
| **Measured power** (board, current sensor) | **NOT AVAILABLE**: no FPGA board |
| **Tool-estimated power** (Vivado `report_power`, Quartus Power Analyzer) | **NOT AVAILABLE**: tools not installed. `syn/vivado/build.tcl` already runs `report_power` (vectorless) when Vivado is present |
| **RTL switching activity (relative proxy)** | **Done**: bit-toggle counts from simulation, `reports/power_proxy.json` |
| **Clock-enable gating effectiveness** | **Done**: counted cycles in which the core is frozen, `PERF_CE_OFF` |

No number in watts appears anywhere in this project.

## 2. Why toggle counts are a defensible proxy

Dynamic power is P_dyn = Σ α_i · C_i · V² · f. At RTL, the capacitances C_i are unknown. The activity α_i is exactly what simulation measures. Comparing **two variants of the same netlist structure** on the **same stimulus**, where only activity differs, gives a sound relative comparison. It does not give absolute power, and it ignores glitching, clock-tree power, routing capacitance and static power.

## 3. Experiment: operand isolation (`scripts/run_power_proxy.py`)

`tb/perf/tb_activity.sv` drives a 4×4 `systolic_array` with 48 tiles of K = 16 random INT8 operands, in two phases:

* **dense**: a new tile every 16 cycles (array 100 % busy)
* **sparse**: a new tile every 32 cycles (50 % bubbles). During bubbles the operands hold their last value, as the block-RAM read registers do in the real accelerator.

It is built twice, `OPERAND_ISOLATION = 0` and `= 1`. Both builds produce the identical result checksum (`1d76a191`), so the arithmetic is unchanged. Every bit toggle of every signal under `tb_activity.dut` in the VCD is counted.

![toggle activity](figures/power_toggle_activity.png)

| Phase | Signal group | Toggles OPISO=0 | Toggles OPISO=1 | Change |
|---|---|---|---|---|
| dense | multiplier operands | 98,092 | 98,208 | +0.1 % |
| dense | PE pipeline registers | 419,828 | 419,940 | +0.0 % |
| dense | accumulators | 542,571 | 542,649 | +0.0 % |
| dense | **total** | 1,188,156 | 1,188,462 | **+0.0 %** |
| sparse | multiplier operands | 97,944 | 103,872 | +6.1 % |
| sparse | PE pipeline registers | 424,531 | 429,864 | +1.3 % |
| sparse | accumulators | 563,200 | 564,694 | +0.3 % |
| sparse | **total** | 1,215,881 | 1,228,636 | **+1.0 %** |

### Finding: operand isolation does not help here. It slightly increases activity

Operand isolation pays off when a multiplier's inputs keep changing while its result is unused, for example operands driven from a shared bus. In this design the operands come from registers that **already hold** during idle cycles: the PE forwarding registers load only on `valid` (data gating), and the RAM read registers load only on `re`. Forcing the operands to zero during a bubble therefore *adds* two transitions per bubble (value → 0 → next value) instead of removing any.

The experiment shows +6.1 % toggles on the multiplier operands and +1.0 % overall in the sparse phase, and no difference when the array is fully busy.

**Recommendation:** use `OPERAND_ISOLATION = 0` for this dataflow. It also saves 16 AND-gate arrays. The default was left at 1 because that configuration is the one the full regression and mutation suite were developed against (M01 targets it). The parameter is verified both ways (`tb_mac_unit` covers both settings; `tb_activity` checks identical results). This is a deliberate, documented negative result.

## 4. Clock enable (configurable, implemented)

`core_ce = ce & CORE_CFG.CLK_EN` is the enable of **every** register in the compute core: controller, address generator, array, post-processor, FIFO, RAM read ports, and all counters except `PERF_CE_OFF`. When it is low, no core register changes, so core register switching is zero. On an FPGA this maps to the flip-flop CE pins (no gated clock and no new clock domain). For larger savings, the same signal could drive a BUFGCE on a dedicated core clock; that is a future extension and was not implemented.

Measured in integration test T7 (random `ce`, layer 2 of the MLP), from `reports/performance.json`:

| Array | Active cycles with random `ce` | Active cycles without gating | Gated cycles (`PERF_CE_OFF`) |
|---|---|---|---|
| 2×2 | 2,576 | 2,576 | 1,140 |
| 4×4 | 788 | 788 | 323 |
| 8×8 | 284 | 284 | 126 |

The amount of work is unchanged, results are bit-identical, and every gated cycle is a cycle with zero core register toggles. This gives the host a software-controlled way to idle the core without resetting it.

## 5. Other power-relevant design choices

* **Data gating** in the PEs (forwarding registers load only on valid) and RAM read enables: idle operands do not toggle. This is the reason operand isolation has nothing left to save.
* **Row-serial requantization**: 4 instead of 16 32×17 multipliers. That means less area, and roughly a quarter of the switched multiplier capacitance for the same work.
* **Padding rows are not written** to memory, which saves RAM write energy.
* **Hidden activations stay on chip** (written back into the IFM), with no external memory traffic between layers.

## 6. How to obtain a real power estimate

1. Install Vivado and run `vivado -mode batch -source syn/vivado/build.tcl`. It writes `build/vivado/power_estimate.rpt` (vectorless, default toggle rates).
2. For an activity-based estimate, simulate the post-synthesis netlist with the integration testbench, write a SAIF file, then `read_saif` before `report_power`.
3. For measured power, wrap the core for a board (e.g. a UART-to-AXI bridge on an Arty A7), and read the board's current sense or an external meter with the core idle versus running.
