# RTL Design

All RTL is synthesizable SystemVerilog-2012 in `rtl/`, one module per file. Each file starts with `` `default_nettype none `` and ends by restoring `wire`.

## 1. Coding rules (enforced by `scripts/rtl_lint.py`, run in every regression)

| Rule | Check |
|---|---|
| L1 | `` `default_nettype none `` at the top, restored at the end of every file |
| L2 | no `#` delays in RTL |
| L3 | `initial` only inside `` `ifndef SYNTHESIS `` (parameter checks) or for `$readmemh` RAM initialization |
| L4 | no `always_latch`, no `always @(*)`; combinational logic uses `always_comb` |
| L5 | every `always_ff` is `@(posedge clk)` only, with synchronous reset |
| L6 | `$display`/`$fatal` only inside `` `ifndef SYNTHESIS `` |
| L7 | **latch check**: every variable assigned in an `always_comb` is assigned on every path (definite-assignment analysis on the parsed AST) |

Result: 21 files, 11 `always_comb` blocks analyzed, **0 errors**. Limitation: a part-select assignment counts as a whole-variable assignment, so a partial-width latch would not be detected. Only Yosys or Vivado would catch that, and neither was available.

Other conventions: explicit widths on every signal and parameter-derived localparam; `signed` declared on every arithmetic operand; reset value for every control register; clock enable (`ce`) on every pipeline register of the core; parameter range checks with `$fatal` in simulation-only blocks.

## 2. Arithmetic and width analysis

| Point | Width | Why no unintended truncation |
|---|---|---|
| `mac_unit` product | 2·DATA_W = 16 signed | \|a·b\| ≤ 2^(2·DATA_W−2) for signed operands. Both operands are declared signed, so the multiply is signed |
| `accumulator` sum | ACC_W+1 = 33 formed, then saturated to 32 | overflow ⇔ the two top bits differ → clamp to INT32 min/max, `sat_o` pulses |
| K = 64 worst case | 64 · 128 · 128 = 2²⁰ ≪ 2³¹ | 32-bit accumulators never saturate for this network (`accumulator_saturation_seen: false`); the saturation path is exercised by the unit tests with a 17-bit accumulator and forced inputs |
| bias add (`postprocess_unit`) | 33-bit sum, saturated to 32 | a dedicated test (T12) drives ±2³¹ biases |
| requant multiply | 32 × 17 (M0 zero-extended to signed) = 49 bits | full-precision product |
| rounding | + 2^(shift−1) before `>>>` | round-half-up; `shift` ≤ 47 is validated by the controller |
| output | + zp, saturate to [−128, 127] | `clip` flag → STATUS.CLIP / PERF_CLIP |

The Python golden model (`model/qnn_model.py`) implements the same operations on Python big integers (no NumPy overflow), so any width bug in the RTL shows up as a mismatch.

## 3. Module descriptions

### `mac_unit`
Signed DATA_W × DATA_W multiplier, combinational. With `OPERAND_ISOLATION=1` both inputs are forced to zero when `en=0`. Accumulation is kept in a separate module so the PE can register and saturate it independently.

### `accumulator`
`valid & first`: acc ← sat(in); `valid & !first`: acc ← sat(acc + in); `valid & last`: the finished value is copied into `result`, which holds it while the next tile accumulates. Synchronous reset, clock enable, one-cycle `sat_o` pulse.

### `processing_element`
Output-stationary PE: weight `a` comes in from the left and is forwarded right, activation `b` comes from the top and is forwarded down, and `valid/first/last` travel with `a`. One register stage per PE. The forwarding registers load only when `valid_in=1` (data gating).

### `systolic_array`
ROWS × COLS PEs generated with nested `generate for`, input skew delay lines (row *i*: *i* registers; column *j*: *j* registers), flattened result bus (`res_flat[(i·COLS+j)·ACC_W +: ACC_W]`), `row_valid[i]` when row *i* has finished, a `pe_valid` mask for the performance counter, an OR of all saturation flags, and `busy`.

### `quantization_unit`
Two-stage pipeline: S1 multiply (shift and zero point registered alongside, which matters when the parameters change between layers; mutant M05 shows the test detects a missing register), S2 round, shift, offset, saturate. `out_valid` and `sat_o` are aligned.

### `activation_relu`
Registered. Mode 0 identity, 1 ReLU (`max(x, zp)`: the floor is the quantized real zero, not 0), 2 ReLU-clip (`min(max(x, zp), clip)`, e.g. ReLU6), 3 reserved → identity (rejected by the controller).

### `argmax_unit`
Per-lane streaming argmax over the neurons of a batch tile. Strict `>` keeps the lowest index on ties, matching `numpy.argmax`. Emits one write of COLS class indices after the last row.

### `postprocess_unit`
Row-serial pipeline S0–S5 (row select + bias read → bias add → requant multiply → requant shift → activation → write / argmax). Pops the tile descriptor (output base, neuron index, argmax base) from the FIFO on the last row of a tile. Rows with neuron index ≥ M are processed but not written. `wr_collision` would flag a row write and class write in the same cycle; the controller's issue interval rule (ROWS+1 with argmax) prevents it, and mutant M10 shows the test catches the hazard when that rule is removed.

### `sdp_ram`
Simple dual-port RAM in the standard inference template: write port with per-lane enables, registered read port (`if (re) rdata <= mem[raddr]`, so the output holds when `re=0`; required for clock-enable stalls, see mutant M17), optional `$readmemh` init.

### `input_buffer`, `weight_buffer`, `bias_buffer`, `output_buffer`
Thin wrappers around `sdp_ram` that implement the memory word formats and the port ownership switch: `core_sel=1` (core busy) gives both ports to the datapath, otherwise the register interface owns them. The register file refuses memory accesses while busy (SLVERR), so the mux can never be switched mid-access.

### `address_generator`
For each tile: K beats with `w_addr = w_base + k` and `i_addr = i_base + k·stride`. The stride multiplication is done incrementally (adder only). It occupies a slot of `slot_len ≥ K` cycles, and `ready` is high in the last slot cycle, so consecutive tiles have zero dead cycles. Stream flags are delayed one cycle to align with RAM read data.

### `accelerator_controller`
FSM IDLE/CHECK/RUN/DRAIN/DONE (see SYSTEM_ARCHITECTURE §4). CHECK uses **one** shared 16×16 multiplier over three cycles for the range checks (K·NB, ⌈M/ROWS⌉·K, M·NB), so validation costs one DSP. Tile bases are updated with adders only. SERIAL mode makes the controller wait for `pipe_empty` before every tile.

### `sync_fifo`
Register-based, first-word-fall-through, ignores push when full and pop when empty (error flags are asserted low by the testbench).

### `control_registers`
CSR decode, W1C status with event priority over clear, START held pending until the core clock enable is high, memory window with element/lane addressing and sign extension, SLVERR generation, and `irq = IRQ_EN & (DONE | ERROR)`.

### `axi_lite_slave`
AXI4-Lite → single-outstanding internal register bus. Write accepted when AWVALID & WVALID (AWREADY = WREADY in that cycle, which the AXI spec permits); B/R channels hold until ready; write has priority over read.

### `performance_counter`
Saturating counter with synchronous clear, enable and variable increment (popcount of active PEs).

### `reset_controller`
2-flop synchronizer for `rst_n`, stretch to HOLD_CYCLES, plus a software reset that resets only the core (controller, datapath, counters) and keeps the host configuration.

### `accelerator_top`
Instantiates and connects everything. Parameter-derived address widths, `core_ce = ce & CLK_EN`, eight performance counters. The `PERF_CE_OFF` counter is the only one clocked with `ce=1`, so it can count gated cycles.

## 4. Module list vs. the project brief

| Required by the brief | File | Notes |
|---|---|---|
| accelerator_top.sv | ✓ | |
| accelerator_controller.sv | ✓ | |
| processing_element.sv | ✓ | |
| systolic_array.sv | ✓ | |
| mac_unit.sv | ✓ | |
| input_buffer.sv / weight_buffer.sv / bias_buffer.sv / output_buffer.sv | ✓ | |
| address_generator.sv | ✓ | |
| activation_relu.sv | ✓ | configurable, 3 modes |
| quantization_unit.sv | ✓ | |
| accumulator.sv | ✓ | |
| control_registers.sv | ✓ | |
| performance_counter.sv | ✓ | 8 instances |
| reset_controller.sv | ✓ | |
| *added*: axi_lite_slave.sv | | AXI protocol separated from register decode |
| *added*: postprocess_unit.sv | | bias/requant/activation/argmax pipeline |
| *added*: argmax_unit.sv | | output classification in hardware |
| *added*: sdp_ram.sv | | single RAM inference template shared by the four buffers |
| *added*: sync_fifo.sv | | tile descriptor queue for pipelined tile issue |

## 5. Bugs and hazards

| Item | Description | Status |
|---|---|---|
| Requant parameter pipelining | `shift` must be registered with the data in stage 1, otherwise a parameter change between layers corrupts the first rows | recorded in the code as a bug fixed during development; kept as mutant M05 so a regression would catch it |
| Argmax write collision | with issue interval S = ROWS, the class-index write of one batch tile collides with the first row write of the next | prevented by S = ROWS + 1 when argmax is enabled; mutant M10 shows the controller test detects removal of the rule |
| RAM read during clock-enable stall | the RAM read register must hold when `re=0` | `if (re)` in `sdp_ram`; mutant M17 shows integration test T7 (random `ce`) detects removal |
| Integration T8 at batch size 4 (found this session) | **testbench bug**: the "overlap" invalid-configuration tests used fixed addresses (10, 100) that only overlap the real regions for large batches, so a legal configuration was expected to be rejected | addresses now derived from the generated layout (`NET_L2_OUT`, `NET_L1_IFM`); the RTL behaviour was correct |
