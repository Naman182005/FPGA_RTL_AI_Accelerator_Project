# Verification Plan

## 1. Strategy

* **Self-checking SystemVerilog testbenches**: no waveform inspection is needed to decide PASS/FAIL. Each testbench counts errors and prints exactly one `TEST_RESULT: PASS|FAIL <name>` line (`tb/common/tb_util.svh`).
* **Independent reference models**: the expected values come from code that does not share logic with the RTL. That means behavioral SystemVerilog models (64-bit accumulator, matrix multiply, shadow memories, reference FIFO, tile-order model) at unit level, and the Python fixed-point model (`model/qnn_model.py`, Python big integers) for requantization vectors and end-to-end inference.
* **Scoreboards**: address generator (expected address sequence), memories (shadow memory), FIFO (queue model), controller (expected tile order/addresses), integration (expected memory images).
* **Deterministic randomization**: an xorshift32 PRNG with fixed seeds, identical on every simulator (does not depend on `$urandom`).
* **Assertions**: immediate assertions on protocol invariants (e.g. `rd_en` never while `ce=0`, `s_first`/`s_last` only with `s_valid`), and error flags (FIFO overflow/underflow, write collision) asserted low throughout.
* **Random initial state**: every unit and integration test also runs with random initial register and RAM contents (`--init random`) to expose missing resets in the two-state simulator.
* **Input-data guard**: testbenches check that loaded `.hex` data is non-empty, and the harness fails any run that reports a missing `$readmem` file.
* **Mutation testing**: 17 realistic bugs are injected into copies of the RTL, one at a time. The responsible testbench must fail for each one. This measures whether the checks can detect bugs, which line coverage alone cannot show.
* **Regression pass rule**: the simulator exits 0, the testbench prints `TEST_RESULT: PASS`, and (integration/inference) every CHECK line shows 0 mismatches *and* the RTL's number of correct classifications equals the Python model's. A missing result line, timeout, compile error or nonzero exit is a FAIL. The scripts exit nonzero on any FAIL.

## 2. Testbenches

| Testbench | DUT | Method |
|---|---|---|
| `tb_mac_unit` | mac_unit | exhaustive: all 65,536 INT8 × INT8 pairs, with and without operand isolation, `en` gating |
| `tb_accumulator` | accumulator (ACC_W 32 and 17) | random dot-product streams vs 64-bit model, positive/negative saturation, first/last framing, result hold, `ce`, reset |
| `tb_processing_element` | processing_element | forwarding latency, data gating, back-to-back dot products, flags, `ce`, reset |
| `tb_systolic_array` | systolic_array 4×4, 2×3, 4×4 with 17-bit acc | random tiles at the minimum legal issue interval vs matrix-multiply reference (with per-step saturation), latency |
| `tb_activation_relu` | activation_relu | exhaustive over all inputs × modes × zero point / clip set |
| `tb_quantization_unit` | quantization_unit | 3,000 Python-generated bit-exact vectors (extremes, all shifts 0–47, zero points, clipping both ways), back-to-back, random `ce` bubbles |
| `tb_memory_buffers` | sdp_ram + 4 buffers | `$readmemh` init, lane vs word writes, ownership switch, read latency and hold, random traffic vs shadow memory |
| `tb_address_generator` | address_generator | random tiles (K 1–40, slot slack, wrap, strides), scoreboard, flag alignment, zero-dead-cycle issue, random `ce`, mid-tile reset, assertions |
| `tb_accelerator_controller` | controller + real address generator, modeled FIFO/pipeline with random back-pressure | random legal configurations incl. SERIAL and random `ce`: legal transitions, CHECK length, tile order/addresses, tile count, issue interval, shadow registers; 13 invalid configurations; START while busy; internal error |
| `tb_infrastructure` | reset_controller, performance_counter, sync_fifo, argmax_unit | synchronizer/stretch/soft reset; counter increment, clear priority, saturation; FIFO vs model; argmax ties/padding/extremes |
| `tb_accelerator_top` | accelerator_top | T1–T12 below, whole MLP on real digits data |
| `tb_activity` | systolic_array | switching-activity experiment (checksum must match across builds) |

### Integration tests (`tb_accelerator_top`)

| # | Test |
|---|---|
| T1 | reset values, VERSION / HW_CFG / HW_MEM discovery |
| T2 | CSR write/read-back, SLVERR on unmapped / out-of-range addresses |
| T3 | memory load via `$readmemh` (default) **or** through AXI4-Lite (`+define+FRONTDOOR`) |
| T4 | layer 1 (64→32, ReLU, written back into the IFM) vs fixed-point model |
| T5 | layer 2 (32→10, identity, argmax) vs model + accuracy vs labels |
| T6 | baseline SERIAL mode: identical results, more cycles |
| T7 | random clock enable: identical results, active-cycle count unchanged, gated cycles counted |
| T8 | invalid configurations → ERR_CODE, no tiles issued |
| T9 | START while busy → ERR_CODE 10, running layer unaffected |
| T10 | memory access while busy → SLVERR |
| T11 | soft reset mid-run aborts, the next run is correct |
| T12 | bias-add saturation at ±2³¹ |

## 3. Coverage of the brief's test list

| Brief item | Where |
|---|---|
| 1 basic multiplication | tb_mac_unit (exhaustive) |
| 2 signed multiplication | tb_mac_unit (all sign combinations), mutant M01 (unsigned multiply) killed |
| 3 positive and negative accumulation | tb_accumulator, tb_processing_element, tb_systolic_array |
| 4 max/min INT8 values | tb_mac_unit (−128 × −128 = 16384 etc.), tb_quantization_unit extremes |
| 5 accumulator overflow | tb_accumulator (ACC_W 17), tb_systolic_array (u44s), T12 (bias add) |
| 6 saturation | accumulator, bias add, requant output (clip both ways), perf counters; mutants M02, M12, M15 |
| 7 reset behaviour | every unit TB; tb_infrastructure (synchronizer, stretch, soft reset); T1, T11 |
| 8 clock enable | accumulator, PE, quant, address generator, controller (random `ce`), T7 |
| 9 back-to-back transactions | back-to-back tiles (array, PE, address generator), back-to-back quant vectors, back-to-back AXI accesses, back-to-back layers |
| 10 pipeline latency | PE forwarding, array row latency, quant 2-cycle latency, address generator flag alignment |
| 11 control FSM transitions | tb_accelerator_controller (legal transitions only, CHECK = 4 cycles, DONE once) |
| 12 memory read/write correctness | tb_memory_buffers, T2/T3 front door, T10 |
| 13 end-to-end NN inference | T4/T5, `run_inference.py` (all 360 test images) |
| 14 randomized input vectors | address generator, controller, accumulator, array, FIFO, memories (seeded PRNG) |
| 15 invalid configuration handling | 13 classes in the controller TB, 10 at top level (T8), START-busy (T9), busy SLVERR (T10) |

## 4. Not covered (see KNOWN_LIMITATIONS)

* Formal verification (no SymbiYosys available).
* Simulator cross-check on Icarus/Verilator (not installed). The regression supports `--sim icarus|verilator`.
* Gate-level / post-synthesis simulation, timing simulation.
* Functional coverage collection (covergroups are not supported by the project simulator). Coverage is argued by the table above and by mutation testing.
* Concurrent AXI read and write in the same cycle is tested only for the documented write-wins rule; no third-party AXI protocol checker was used.
