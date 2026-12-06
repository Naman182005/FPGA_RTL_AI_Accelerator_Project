# System Architecture

## 1. Overview

![System architecture](diagrams/system_architecture.png)

One `START` executes one **fully-connected (matrix-multiply) layer**

```
Y[M][N] = act( requant( W[M][K] · X[K][N] + b[M] ) )        N = NB · COLS samples
```

entirely on chip. The output can be written to the output memory (OFM), or back into the input memory (IFM) as the input of the next layer. So a multi-layer network runs as a chain of `START`s without the host touching intermediate activations. The 64-32-10 MLP used in this project is two such layers: layer 1 writes its hidden activations into the IFM, and layer 2 writes logits plus an argmax class index per image into the OFM.

| Block | Module(s) | Role |
|---|---|---|
| Host interface | `axi_lite_slave` | AXI4-Lite slave (5 channels, 32-bit), single outstanding transaction |
| Register file | `control_registers` | CSRs, configuration, status/W1C, interrupt, memory window, SLVERR generation |
| Control | `accelerator_controller` | IDLE → CHECK → RUN → DRAIN → DONE FSM, config validation, tile scheduling |
| Address generation | `address_generator` | per-tile weight / activation read stream, strided activation addressing |
| Memories | `input_buffer`, `weight_buffer`, `bias_buffer`, `output_buffer` (each wraps `sdp_ram`) | simple dual-port block RAM, 1-cycle read latency, `$readmemh` init |
| Compute | `systolic_array` → `processing_element` → `mac_unit` + `accumulator` | ROWS × COLS INT8 MACs with 32-bit saturating accumulators |
| Post-processing | `postprocess_unit` → `quantization_unit`, `activation_relu`, `argmax_unit` | bias add, requantization, activation, classification, write-back |
| Tile bookkeeping | `sync_fifo` | carries tile descriptors from controller to post-processor |
| Monitoring | `performance_counter` × 8 | cycles, PE activity, tiles, rows, saturations, clips, stalls, gated cycles |
| Reset | `reset_controller` | 2-flop synchronizer, reset stretch, software core reset |

Module hierarchy:

![Module hierarchy](diagrams/module_hierarchy.png)

## 2. Parameters

| Parameter (`accelerator_top`) | Default | Meaning / constraint |
|---|---|---|
| `ROWS` | 4 | array rows = output neurons per tile; **power of two** (controller uses a shift for ⌈M/ROWS⌉) |
| `COLS` | 4 | array columns = samples per tile |
| `DATA_W` | 8 | operand width (signed INT8); `mac_unit` accepts 2…16 |
| `ACC_W` | 32 | accumulator width (≥ 2·DATA_W + log2 K needed for no saturation) |
| `IFM_DEPTH` / `WGT_DEPTH` / `BIAS_DEPTH` / `OFM_DEPTH` | 2048 / 1024 / 64 / 256 | memory depths in words |
| `OPERAND_ISOLATION` | 1 | gate multiplier inputs to 0 on idle cycles (see POWER_ANALYSIS) |
| `FIFO_DEPTH` | 8 | tile descriptor FIFO |
| `IFM_INIT` … `OFM_INIT` | "" | optional `$readmemh` files (Python generated) |

Verified array sizes: 2×2, 4×4, 4×8, 8×4, 8×8 (integration level), plus 2×3 and a 17-bit-accumulator array at unit level.

## 3. Dataflow

![Dataflow](diagrams/dataflow.png)

**Output-stationary systolic array.** One *beat* presents ROWS weights (one per array row = one output neuron) and COLS activations (one per column = one sample) for the same reduction index *k*. Row *i* is delayed *i* cycles and column *j* by *j* cycles, so beat *k* meets in PE(*i*,*j*) at cycle *k+i+j*. Weights flow right, activations flow down, and each PE accumulates its own C[*i*][*j*]. A *tile* is K beats and produces a ROWS × COLS block of results.

**Data reuse.** Each weight fetched from memory is used COLS times (once per sample column), and each activation is used ROWS times. One memory word read per operand per cycle feeds ROWS·COLS MACs.

**Back-to-back tiles.** The accumulator latches the finished dot product into a holding register when the `last` beat passes, so the next tile can start accumulating immediately. The hazard-free issue interval is

```
S = max(K, COLS, ROWS + argmax_en, SLOT_MIN)
```

For the MLP layers K = 64 and K = 32, so S = K: the array is fed every cycle.

**Row-serial post-processing.** `row_valid[i]` pulses when row *i* is complete, and rows finish on consecutive cycles. The post-processor handles one row (COLS values) per cycle: bias add (32-bit, saturating) → multiply by M0 → round-half-up arithmetic shift → + zero point → saturate to INT8 → activation → write. Padding rows (neuron index ≥ M in the last output tile) are computed but never written.

### Memory layouts (host view)

| Memory | Word contents | Address of element |
|---|---|---|
| IFM | COLS activations of one reduction index k, samples b·COLS … b·COLS+COLS−1 | word = `IFM_BASE + k·NB + b` |
| WGT | ROWS weights of one index k for neurons ot·ROWS … ot·ROWS+ROWS−1 | word = `WGT_BASE + ot·K + k` |
| BIAS | one signed 32-bit bias | word = `BIAS_BASE + o` |
| OFM / IFM (output) | COLS results of neuron o for batch tile b | word = `OUT_BASE + o·NB + b` |
| OFM (argmax) | COLS class indices of batch tile b | word = `AM_BASE + b` |

The output layout equals the IFM layout with *o* in place of *k*, which is what makes layer chaining through the IFM work.

## 4. Control flow

![Controller FSM](diagrams/controller_fsm.png)

* **IDLE → CHECK**: on `START` the configuration is copied into shadow registers, so the host may reprogram the CSRs for the next layer while this one runs.
* **CHECK** (4 cycles): validates the configuration with one shared 16×16 multiplier and computes the issue interval S. Invalid configurations return to IDLE with `STATUS.ERROR` and an error code. No tile is issued.
* **RUN**: walks the tile space (batch tile outer, output tile inner, so argmax sees all neurons of a batch tile consecutively). A tile is issued when the address generator is ready and the descriptor FIFO has room. In **SERIAL** mode (the baseline) it also waits for the whole pipeline to drain.
* **DRAIN → DONE → IDLE**: waits until the address generator, array, post-processor and FIFO are idle, then raises `done_evt` (STATUS.DONE, IRQ).

Host programming sequence:

![Control flow](diagrams/control_flow.png)

### Error codes (`ERR_CODE`)

| Code | Name | Condition |
|---|---|---|
| 0 | NONE | |
| 1 | ZERO_DIM | M, K or NB is zero |
| 2 | ACT_MODE | activation mode 3 (reserved) |
| 3 | SHIFT | SHIFT > ACC_W + MULT_W − 1 (47) |
| 4 | IFM_RANGE | input region exceeds IFM |
| 5 | WGT_RANGE | weight region exceeds WGT |
| 6 | BIAS_RANGE | bias region exceeds BIAS (when bias enabled) |
| 7 | OUT_RANGE | output region exceeds destination memory |
| 8 | ARGMAX | argmax enabled with destination = IFM, or argmax region out of range |
| 9 | OVERLAP | in-place write over the layer's own input, or argmax region overlaps output region |
| 10 | START_BUSY | START written while a layer is running (running layer continues unaffected) |
| 11 | INTERNAL | descriptor FIFO / post-processor consistency error (never observed) |

## 5. Register map

Byte addresses, 32-bit accesses only (no WSTRB). The address space is 20 bits.

| Region | Address | Contents |
|---|---|---|
| CSR | `0x0_0000`–`0x0_00FF` | registers below |
| IFM | `0x1_0000 + 4·e` | IFM element e (word e/COLS, lane e%COLS), INT8 in WDATA[7:0], read back sign-extended |
| WGT | `0x2_0000 + 4·e` | WGT element e (word e/ROWS, lane e%ROWS) |
| BIAS | `0x3_0000 + 4·w` | BIAS word w, signed 32-bit |
| OFM | `0x4_0000 + 4·e` | OFM element e (word e/COLS, lane e%COLS) |

Memory accesses while the core is busy, unmapped CSR offsets, out-of-range indices and unmapped regions return **SLVERR** (`xRESP = 2'b10`).

| Offset | Name | Access | Bits | Reset |
|---|---|---|---|---|
| 0x00 | CTRL | W / R | [0] START (write 1; reads 1 while pending), [1] SOFT_RESET (self-clearing core reset) | 0 |
| 0x04 | STATUS | R / W1C | [0] BUSY, [1] DONE, [2] ERROR, [3] SAT (accumulator/bias saturation seen), [4] CLIP (requant clipped), [5] IRQ, [8:6] FSM state (0 IDLE, 1 CHECK, 2 RUN, 3 DRAIN, 4 DONE). Write 1 to bits 1–4 to clear | 0 |
| 0x08 | ERR_CODE | R | [3:0] last error (table above) | 0 |
| 0x0C | M | RW | [15:0] output neurons | 0 |
| 0x10 | K | RW | [15:0] reduction length (inputs per neuron) | 0 |
| 0x14 | NB | RW | [15:0] batch tiles (N = NB·COLS samples) | 0 |
| 0x18 | IFM_BASE | RW | [15:0] word address of X | 0 |
| 0x1C | WGT_BASE | RW | [15:0] word address of W | 0 |
| 0x20 | BIAS_BASE | RW | [15:0] word address of b | 0 |
| 0x24 | OUT_BASE | RW | [15:0] word address of Y (in OFM or IFM) | 0 |
| 0x28 | AM_BASE | RW | [15:0] OFM word address of argmax classes | 0 |
| 0x2C | MULT | RW | [15:0] requant multiplier M0 (unsigned) | 0 |
| 0x30 | SHIFT | RW | [5:0] requant right shift | 0 |
| 0x34 | ZP | RW | [7:0] output zero point (signed) | 0 |
| 0x38 | ACT_CFG | RW | [1:0] mode (0 identity, 1 ReLU, 2 ReLU-clip, 3 invalid), [15:8] clip value | clip = 0x7F |
| 0x3C | LAYER_CFG | RW | [0] BIAS_EN, [1] DST_SEL (0 OFM, 1 IFM), [2] ARGMAX_EN | 0 |
| 0x40 | SLOT_MIN | RW | [15:0] minimum tile issue interval (throttling / debug) | 0 |
| 0x44 | CORE_CFG | RW | [0] IRQ_EN, [1] CLK_EN (core clock enable), [2] SERIAL_MODE (baseline scheduling) | 0b010 |
| 0x50 | PERF_CYCLES | R | busy cycles of the last run (core clock enabled) | 0 |
| 0x54 | PERF_PE_ACTIVE | R | Σ active PEs per cycle (valid MACs, including padding rows) | 0 |
| 0x58 | PERF_TILES | R | tiles issued | 0 |
| 0x5C | PERF_ROWS | R | result rows written | 0 |
| 0x60 | PERF_SAT | R | cycles with accumulator or bias-add saturation | 0 |
| 0x64 | PERF_CLIP | R | rows with requantization clipping | 0 |
| 0x68 | PERF_STALL | R | cycles a ready tile was held back (FIFO full / serial mode) | 0 |
| 0x6C | PERF_CE_OFF | R | busy cycles with the core clock enable low | 0 |
| 0x70 | HW_CFG | R | {ACC_W, DATA_W, COLS, ROWS} (8 bits each) | params |
| 0x74 | HW_MEM | R | {log2 OFM, log2 BIAS, log2 WGT, log2 IFM depth} | params |
| 0x78 | VERSION | R | 0x0001_0000 | |

Writing START also clears STATUS.DONE, and clears ERROR / ERR_CODE when the core is idle. Counters are cleared at `START` and saturate at 2³²−1 (never wrap). `irq = IRQ_EN & (DONE | ERROR)` is level-sensitive and cleared by W1C to STATUS.

## 6. Interface specification

| Port | Dir | Width | Description |
|---|---|---|---|
| `clk` | in | 1 | single clock domain |
| `rst_n` | in | 1 | active-low reset, may be asynchronous; 2-flop synchronized, stretched 4 cycles. All flops use synchronous active-high reset internally |
| `ce` | in | 1 | global clock enable for the compute core (AND-ed with CORE_CFG.CLK_EN); the register interface keeps running |
| `s_axil_aw*`, `w*`, `b*`, `ar*`, `r*` | | 20-bit addr, 32-bit data | AXI4-Lite slave; AWREADY/WREADY asserted together when both AWVALID and WVALID are high; responses OKAY / SLVERR; writes win over a simultaneous read |
| `irq` | out | 1 | level interrupt |
| `busy` | out | 1 | core not idle |

Internal handshakes: memories use request/enable with fixed 1-cycle latency. The address generator exposes `ready` (accepts a new tile in its last slot cycle, so there are zero dead cycles). The descriptor FIFO uses push/pop with full/empty. All valid signals travel with their data through the pipeline (`valid/first/last` move with the weights through each PE), so a stalled clock enable freezes everything consistently.

## 7. Timing

Waveform from the activity testbench (pyvsim VCD): tiles of K = 16 beats issued back-to-back, `in_first`/`in_last` framing each tile, `pe_valid` all ones once the skew has filled, `row_valid` pulsing on four consecutive cycles per tile:

![Waveform](figures/waveform_systolic_array.png)

Latency per tile (from the first operand beat); the array timing is checked cycle-exactly by `tb_systolic_array` / `tb_processing_element`:

| Event | Cycle |
|---|---|
| beat k reaches PE(i,j) | k + i + j |
| `row_valid[i]` (row i complete) | K + COLS − 1 + i cycles after the first beat (checked by `tb_systolic_array`) |
| post-processor stages S1 bias add, S2 requant multiply, S3 round/shift/saturate, S4 activation, then the memory write | one stage per cycle after the row is selected (S0) |
| RAM read latency | 1 cycle (address generator pre-aligns its stream flags) |

## 8. Design decisions and trade-offs

| Decision | Alternatives considered | Reason |
|---|---|---|
| Output-stationary systolic array | weight-stationary (TPU-style) | Accumulators stay in place, so only one 32-bit result per PE leaves per tile. There is no partial-sum traffic and no weight preload phase, and K is unbounded by the array size |
| Skew registers inside `systolic_array` | skew in memory layout | Memory words stay natural (one k per word). Skew costs ROWS(ROWS−1)/2 + COLS(COLS−1)/2 byte registers |
| Row-serial post-processing (COLS requantizers, not ROWS·COLS) | one requantizer per PE | 4 instead of 16 32×17 multipliers. Rows leave the array on consecutive cycles anyway, so there is no throughput loss as long as S ≥ ROWS |
| Fixed-point requantization M0·2^−shift, round-half-up | float scale, per-channel scales | Standard integer-only inference (Jacob et al., 2018). One 32×17 multiply plus shift. Per-tensor scale was enough for this network (INT8 = float accuracy) |
| Saturating accumulators and bias add | wrapping | Overflow gives the nearest representable value instead of a sign-flipped garbage value, and PERF_SAT records it |
| Configuration validation in hardware (CHECK state) | trust the host | A wrong base address cannot corrupt memories. 13 invalid configurations are tested |
| Shadow configuration registers | stall writes while busy | Host can program layer n+1 while layer n runs |
| Pipelined tile issue + descriptor FIFO | serial (wait for drain) | Hides the skew/drain/post-processing latency of every tile. Measured 1.16×–1.35× faster; the serial mode is kept as the baseline |
| Synchronous reset everywhere, synchronizer at the input | asynchronous reset | Brief requirement. Easier timing analysis and FPGA-friendly (no reset-recovery paths) |
| Clock enable (`ce` & CLK_EN) instead of clock gating | gated clock | Clock gating on FPGAs needs dedicated buffers (BUFGCE). A CE is portable, safe, and still stops all core register toggling |
| Single-port-per-direction block RAM, host access only while idle | true dual-port host access during runs | Keeps the RAMs in the simple-dual-port inference template. Busy accesses return SLVERR instead of corrupting a run |
| AXI4-Lite without WSTRB, single outstanding | full AXI4 / bursts | Smallest correct control interface. Bulk data loading is via `$readmemh` or element-wise writes; a DMA/AXI-Stream port is listed as future work |
