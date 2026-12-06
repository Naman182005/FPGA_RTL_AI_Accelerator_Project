# Verification Results

Produced by `python scripts/run_all.py` on 2026-12-05 (Linux, Python 3.13, NumPy 2.5, scikit-learn 1.9). Simulator: **pyvsim** (project simulator; Icarus/Verilator not installed). Raw evidence: `reports/*.json`, logs in `reports/logs/`, consolidated tables in `reports/RESULTS_SUMMARY.md`.

## 1. Overall

| Stage | Result |
|---|---|
| Environment + structure check (incl. pyvsim semantic self-test) | PASS |
| Model training, quantization, vector export | PASS |
| RTL lint (L1–L7) + elaboration of top + 12 testbenches | PASS |
| Unit tests | **10 / 10 PASS, 344,706 checks, 0 errors** |
| Integration tests | **2 / 2 PASS** (back-door 64 images, AXI front-door 32 images) |
| Unit + integration tests with **random initial register/RAM state** (`--init random`) | **10 / 10 and 2 / 2 PASS** |
| Mutation tests | **17 / 17 injected bugs detected** |
| End-to-end inference | **PASS**: 360 images, 42,840 values, 0 mismatches |
| Performance sweep | PASS (8 configurations, every run also passes T1–T12) |
| Switching-activity experiment | PASS (identical checksums) |
| Synthesis step | inventory PASS; Yosys / Vivado / Quartus **NOT AVAILABLE** |
| **Failed tests** | **none** |

## 2. Unit tests

| Testbench | Checks | Result | Covers |
|---|---|---|---|
| tb_mac_unit | 65,796 | PASS | exhaustive 8×8 signed products, operand isolation |
| tb_accumulator | 11,775 | PASS | signed accumulation, overflow saturation, first/last, ce, reset |
| tb_processing_element | 6,920 | PASS | forwarding, latency, back-to-back dot products, ce |
| tb_systolic_array | 1,564 | PASS | 4×4 / 2×3 / 17-bit-acc arrays vs matmul, back-to-back tiles, saturation |
| tb_activation_relu | 6,147 | PASS | identity / ReLU / ReLU-clip over all inputs, zero points |
| tb_quantization_unit | 6,006 | PASS | 3,000 Python bit-exact vectors, 2-cycle latency, ce bubbles, vector file non-empty |
| tb_memory_buffers | 817 | PASS | IFM/WGT/BIAS/OFM, lanes, ownership switch, init files (non-empty) |
| tb_address_generator | 10,196 | PASS | random tiles, strides, flag alignment, issue interval, ce |
| tb_accelerator_controller | 222,594 | PASS | FSM transitions, tile order, serial mode, 13 invalid configs, start-busy |
| tb_infrastructure | 12,891 | PASS | reset controller, counter saturation, FIFO vs model, argmax ties |
| **total** | **344,706** | **10 PASS / 0 FAIL** | |

Log excerpt (`reports/logs/tb_mac_unit.log`):

```
TEST_RESULT: PASS tb_mac_unit (65796 checks)
```

## 3. Integration tests (`tb_accelerator_top`, 4×4)

| Run | Images | Output values compared | Mismatches | RTL correct | Python INT8 correct |
|---|---|---|---|---|---|
| back-door (`$readmemh`) | 64 | 7,616 | 0 | 63 / 64 | 63 |
| front-door (all data over AXI4-Lite) | 32 | 3,808 | 0 | 32 / 32 | 32 |

All of T1–T12 pass in both runs. Log excerpt (`reports/logs/integration/integ_4x4_backdoor.log`):

```
CHECK T12 bias-add saturation: +2^31 and -2^31 clamp correctly (8 values)
TEST_RESULT: PASS tb_accelerator_top
pyvsim: simulation ended at time 683136 (8.10s wall, errors=0, warnings=0)
```

Every configuration of the performance sweep (2×2, 4×4, 4×8, 8×4, 8×8 at 32 images; 4×4 at 4/16/64 images) also runs the complete T1–T12 suite and passes.

## 4. End-to-end inference vs the Python fixed-point model

Dataset: scikit-learn *digits*, **real** handwritten 8×8 images (not synthetic). Test split: 360 images never used in training.

| Model | Correct | Accuracy |
|---|---|---|
| Python float32 MLP | 345 / 360 | 95.83 % |
| Python INT8 bit-exact model | 345 / 360 | 95.83 % |
| **RTL (pyvsim), 4×4 array** | **345 / 360** | **95.83 %** |

* **Numerical deviation RTL vs fixed-point model:** 42,840 values compared (hidden activations of layer 1, logits of layer 2, class indices), **0 mismatches, maximum absolute error 0 LSB.**
* **INT8 vs float32:** the quantized model agrees with the float model on 100 % of test predictions (`int8_vs_float_prediction_agreement = 1.0`). The quantization loss on this network and dataset is 0 percentage points.

Per batch (6 × 60 images): 59, 56, 57, 59, 59, 55 correct, identical to the Python model in every batch (`reports/inference.json`).

Caveat: digits is a small, easy dataset (8×8 pixels, 1,797 images). This accuracy says nothing about MNIST-scale or harder tasks.

## 5. Mutation testing (do the tests catch bugs?)

Each mutant is applied to a copy of the RTL and the owning testbench is re-run. "Killed" means the testbench reported FAIL.

| Id | File | Injected bug | Detected by | Errors reported |
|---|---|---|---|---|
| M01 | mac_unit | unsigned instead of signed multiplication | tb_mac_unit | 49,072 |
| M02 | accumulator | accumulator wraps instead of saturating | tb_accumulator | 205 |
| M03 | activation_relu | ReLU ignores the zero point | tb_activation_relu | 562 |
| M04 | quantization_unit | requantisation truncates instead of rounding | tb_quantization_unit | 1,206 |
| M05 | quantization_unit | shift parameter not pipelined with the data (bug fixed in this project) | tb_quantization_unit | 2,410 |
| M06 | systolic_array | wrong activation skew for columns >= 2 | tb_systolic_array | 590 |
| M07 | processing_element | PE forwards the wrong end-of-tile flag | tb_processing_element | 388 |
| M08 | address_generator | activation stride ignored | tb_address_generator | 4,440 |
| M09 | accelerator_controller | SERIAL (baseline) mode does not wait for the pipeline | tb_accelerator_controller | 759 |
| M10 | accelerator_controller | argmax slot extension missing (write-port collision hazard) | tb_accelerator_controller | 49 |
| M11 | argmax_unit | argmax tie picks the highest index | tb_infrastructure | 398 |
| M12 | performance_counter | performance counter wraps instead of saturating | tb_infrastructure | 552 |
| M13 | reset_controller | soft reset pulse too short | tb_infrastructure | 1 |
| M14 | postprocess_unit | every neuron uses the first bias | integration | 13 |
| M15 | postprocess_unit | bias addition wraps instead of saturating | integration | 1 |
| M16 | axi_lite_slave | AXI write response never signals SLVERR | integration | 3 |
| M17 | sdp_ram | RAM read register ignores the read enable (breaks clock-enable stalls) | integration | 2 |

(Descriptions and error counts copied from `reports/mutation_tests.json` and the latest run log.) **Score: 17 / 17.**

## 6. Random initial state and input-data checks

pyvsim is a two-state simulator, so an unreset register starts at 0 instead of X. To expose missing resets, every unit and integration test is run a second time with `--init random` (random initial values for all registers and RAMs). All pass. A deliberately removed reset (accumulator `result`) was detected with 8 errors.

The testbenches that load `.hex` files check that the loaded data is non-empty, and the harness fails any run whose log reports a missing `$readmem` file. A wrong-directory run that previously passed vacuously now fails (DEVELOPMENT_LOG #10).

## 7. Regression failure behavior (checked)

The regression's pass/fail logic was checked by negative tests: an injected RTL bug makes `run_unit_tests.py` exit 1, and a syntax error makes `compile_rtl.py` exit 1 (see DEVELOPMENT_LOG). The mutation run itself demonstrates detection of simulation failures 17 times. A missing `TEST_RESULT` line or a timeout is treated as FAIL by `scripts/common.py`.

## 8. Test coverage summary

All 15 test categories of the project brief are covered; the mapping is in VERIFICATION_PLAN §3. Code coverage was not measured (pyvsim has no coverage database); mutation testing is used as the evidence of check strength. Not covered: formal proofs, gate-level simulation, cross-simulator runs (see KNOWN_LIMITATIONS).
