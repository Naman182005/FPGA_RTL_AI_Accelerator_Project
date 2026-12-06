# Interview Questions (with answers grounded in this project)

## Architecture

**1. Why a systolic array for neural-network inference?**
Fully-connected and convolution layers are matrix multiplies dominated by MACs. A systolic array reuses every fetched operand across a whole row or column of PEs, so 2 memory words per cycle feed ROWS·COLS MACs. Here that is 0.5 byte/MAC from memory on 4×4 versus 2 bytes/MAC for a scalar MAC. The structure is regular, local and easy to pipeline and parameterize.

**2. Output-stationary vs weight-stationary: why output-stationary here?**
Partial sums stay in the PE accumulators, so no 32-bit partial sums move between PEs, there is no weight-preload phase, and the reduction length K is unlimited by the array size. Weight-stationary (TPU) reuses weights across a very large batch but needs preload and partial-sum shifting. For small FC layers and modest batches, output-stationary was simpler and kept utilization at 97 %.

**3. Why are inputs skewed?**
So that beat k of row i and column j meet in PE(i,j) at the same cycle k+i+j. Without skew, PE(i,j) would multiply operands from different k. Mutant M06 (wrong column skew) is caught by `tb_systolic_array`.

**4. How do you avoid a bubble between consecutive tiles?**
The accumulator copies its final value into a holding register on the `last` beat and restarts on `first`, so the next tile accumulates the very next cycle. The address generator signals `ready` in the last cycle of a tile slot, and the controller queues tile descriptors in a FIFO for the post-processor.

**5. What limits the minimum issue interval?**
S = max(K, COLS, ROWS + argmax_en, SLOT_MIN). K is the beats, COLS avoids result overwrite in the holding registers, ROWS is the rows leaving one per cycle into the row-serial post-processor, and +1 prevents the argmax class write colliding with a row write (mutant M10).

**6. Why only COLS requantizers instead of one per PE?**
Rows of the array finish on consecutive cycles, so a row-serial post-processor with COLS lanes keeps up whenever S ≥ ROWS. That is 4 instead of 16 32×17 multipliers, with no throughput loss.

**7. Why did 4×8 beat 8×4 with the same number of PEs?**
Layer 2 has 10 neurons. With ROWS = 8 it needs 2 tiles (16 rows, 6 wasted); with ROWS = 4 it needs 3 tiles (12 rows, 2 wasted). Utilization: 95.5 % vs 90.8 %.

## Arithmetic and quantization

**8. Explain the requantization formula.**
Real value r = S·(q − Z). An accumulator in scale S_x·S_w is converted to output scale S_y with the factor M = S_x·S_w/S_y < 1, represented as M0·2^−shift (M0 a 16-bit integer). Hardware: `sat8(((acc + b)·M0 + 2^(shift−1)) >> shift + Z_y)`. It is integer-only and needs one multiplier.

**9. Why is the accumulator 32 bits? Can it overflow?**
Each product is at most 2^14 in magnitude, and 64 products sum to at most 2^20, far below 2^31. The design still saturates instead of wrapping, because a configurable K or other networks could overflow. Saturation is tested with a 17-bit accumulator instance and with forced ±2^31 biases.

**10. Why saturate rather than wrap?**
Wrapping turns a large positive value into a large negative one, a catastrophic error for classification. Saturation gives the nearest representable value, and the event is counted (`PERF_SAT`, `STATUS.SAT`).

**11. Why does ReLU compare against the zero point instead of 0?**
In asymmetric quantization the real value 0 is represented by Z. `max(q, Z)` is the correct quantized ReLU (mutant M03).

**12. How was the model quantized, and what was the accuracy loss?**
Per-tensor symmetric INT8 weights, inputs scaled to [0,1] with scale 1/127, and hidden/output scales calibrated at the 99.9th percentile of training activations. INT8 and float agree on 100 % of the 360 test predictions (95.83 % both).

**13. How do you prove the hardware matches the model?**
The Python golden model computes every layer with Python integers in exactly the hardware's operation order. The testbench compares every hidden activation, logit and class (42,840 values over the test set) with 0 mismatches allowed, and the harness also requires the RTL's correct-classification count to equal the model's.

## RTL and design practice

**14. Synchronous or asynchronous reset? Why?**
Synchronous active-high reset internally, as required by the brief. The external active-low reset passes through a 2-flop synchronizer and a stretcher. FPGAs handle synchronous resets well, and they avoid reset-recovery/removal timing problems.

**15. Clock gating vs clock enable on an FPGA?**
Gating the clock with logic creates skew and a new clock domain. FPGAs provide flip-flop CE pins and BUFGCE buffers. The design uses a clock enable on every core register; the measured effect is zero core register switching during gated cycles with identical results.

**16. How do you guarantee no latches?**
`always_comb` with default assignments, plus a lint rule that performs definite-assignment analysis on every `always_comb` block. Its limitation: part-select assignments are treated as full assignments.

**17. Why register the RAM read data with `if (re)`?**
So the output holds while the core is stalled by the clock enable or between reads. Mutant M17 (read register reloads every cycle) breaks the random clock-enable integration test.

**18. What happens if the host writes START while busy, or programs a bad configuration?**
START while busy sets ERR_CODE 10 and the running layer continues unaffected. In the CHECK state the controller validates dimensions, activation mode, shift range, all memory regions and overlaps, and returns an error code without issuing a tile.

## Verification

**19. How do you know your testbenches can actually find bugs?**
Mutation testing: 17 realistic bugs were injected (unsigned multiply, wrap instead of saturate, wrong skew, missing pipeline register, wrong AXI response, ...) and every one made a test fail.

**20. Tell us about a bug in your verification environment.**
With missing memory-image files, the integration testbench compared an all-zero network against all-zero expectations and passed. The automated flow already caught it through the accuracy cross-check (64/64 vs the model's 63). The fix was a non-empty-data check in the testbenches plus a harness rule that a "file not found" from `$readmemh` fails the run.

**21. What is the risk of a two-state simulator and how did you mitigate it?**
Uninitialized registers start at 0 instead of X, which can hide a missing reset. Every unit and integration test is also run with random initial register and RAM contents; a test with a deliberately removed reset fails.

**22. Why build your own simulator?**
No HDL simulator was available and installs were blocked. Rather than deliver unexecuted code, a SystemVerilog-subset simulator was written and validated with a semantic self-test and independent reference models. The results still need cross-checking on Icarus or Verilator, and the regression supports both.

## Performance and power

**23. What is the difference between measured and peak throughput here?**
Peak (4×4) is 16 MAC/cycle. Measured is 15.52 MAC/cycle (97.0 %) at 64 images and 14.64 at 4 images, read from hardware cycle counters in simulation. "Per second" numbers are only projections at an assumed 100 MHz.

**24. Why didn't operand isolation reduce power?**
Isolation helps when multiplier inputs keep toggling while their result is unused. Here the inputs come from data-gated registers that already hold, so forcing them to zero adds toggles (+1.0 % total, +6.1 % at the multiplier inputs with 50 % bubbles).

**25. What would you do next to reach a real FPGA result?**
Cross-simulate on Icarus/Verilator, synthesize with Yosys/Vivado, pipeline the 32×17 requantizer if 100 MHz is not met, add a DMA/AXI-Stream port, then bring the design up on an Artix-7 board and measure throughput and power.
