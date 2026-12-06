# Development Log

Entries describe what was done and found, in order. Earlier sessions are summarized from the code, comments and reports they left; this session (2026-12-05) is logged in detail.

## Phase 0: environment (earlier session)

* Tools found: Python 3.13, NumPy, scikit-learn, Matplotlib, Mermaid CLI. **Not found:** Icarus Verilog, Verilator, GTKWave, Yosys, Vivado, Quartus, cocotb. Package installation blocked (no network).
* Decision: since no HDL simulator could be installed, write a SystemVerilog-subset simulator (`tools/pyvsim`) with a semantic self-test, rather than ship unexecuted RTL. Keep the flow simulator-agnostic (`--sim icarus|verilator` supported) so results can be cross-checked elsewhere.
* Decision: dataset = scikit-learn *digits* (real data, bundled offline). MNIST not accessible.

## Phases 1–4: architecture, model, RTL, unit verification (earlier sessions)

* Output-stationary 4×4 systolic array, parameterized; 21 RTL modules; AXI4-Lite; controller with hardware configuration checking; row-serial post-processing; 8 performance counters.
* 64-32-10 MLP trained with NumPy, post-training INT8 quantization, bit-exact golden model, hex export.
* 10 unit testbenches; integration testbench T1–T12 with back-door and front-door loading.
* Bug fixed (recorded in code): requantizer `shift` not pipelined with its data (kept as mutant M05).
* `rtl_lint.py` (7 rules, latch analysis) and mutation suite (17 mutants) created.
* Array-size sweep and activity experiment run by hand; their driver scripts were not yet written.

## This session (2026-12-05)

1. **Re-baselined**: unit tests 10/10 PASS, integration PASS at 2×2…8×8 from previous logs.
2. Wrote `compile_rtl.py` (lint + elaboration of top and 12 testbenches, optional Icarus/Verilator), `run_integration_tests.py`, `run_inference.py` (whole 360-image test split), `run_performance.py`.
3. **Inference**: RTL 345/360 = 95.83 %, identical to the Python INT8 model; 42,840 values, 0 mismatches.
4. **Failure found** in the performance sweep at batch size 4 (NB = 1): T8 "argmax overlaps output" and "in-place IFM overlap" expected configuration errors, but the controller accepted the configurations and started a run.
   * Root cause: **testbench bug**. The tests used fixed addresses (10, 100) that only overlap the real regions when the batch is large. With NB = 1 the configurations were legal, and the RTL was right to accept them.
   * Fix: addresses derived from the generated layout (`NET_L2_OUT`, `NET_L1_IFM`). All 8 sweep configurations pass. Mutation suite re-run (17/17).
5. Wrote `run_power_proxy.py` (VCD bit-toggle counting). **Finding:** operand isolation does not reduce switching in this dataflow (+1.0 % total, +6.1 % on multiplier inputs with 50 % bubbles). Documented as a negative result; default unchanged to keep the verified baseline.
6. Wrote `run_synthesis.py` (Yosys/Vivado/Quartus when present, NOT AVAILABLE otherwise), Yosys scripts, Vivado/Quartus Tcl, XDC/SDC, plus a pre-synthesis RTL inventory across 5 array sizes. The first analytic BRAM mapping ignored narrow aspect ratios (2K×18); corrected.
7. Wrote `generate_reports.py` (figures, waveform image from VCD, `RESULTS_SUMMARY.md`), `run_regression.py`, `run_all.py`, `stages.py`, and `.sh`/`.ps1` wrappers for every script. First full `run_all`: all stages PASS.
8. Rendered Mermaid diagrams (architecture, hierarchy, dataflow, FSM, control flow).
9. **Negative tests of the automation**: an injected accumulator bug makes `run_unit_tests.py` exit 1; a syntax error makes `compile_rtl.py` exit 1.
10. **Weakness found while checking a documented manual command**: running the integration testbench from the wrong directory, the `.hex` files were not found, all memories stayed zero, and the testbench printed PASS (zero network vs zero expectations). The automated flow was not affected, because it requires the RTL's correct count to equal the model's (64/64 vs 63 would fail).
    * Fix: non-empty data checks in `tb_accelerator_top`, `tb_quantization_unit` and `tb_memory_buffers`; `run_sim` fails any run whose log reports a missing `$readmem` file. Verified: the wrong-directory run now FAILs.
11. **Two-state risk mitigation**: added `--init random` to unit and integration runners (pyvsim random initial register/RAM state) and made both regression stages. All pass. Negative test: removing the accumulator `result` reset is detected (8 errors with random init).
12. Final `run_all` from a clean `build/`; documentation written from the generated JSON; ZIP packaged and test-unzipped.
13. **Strict no-comment policy applied**: all comments, docstrings, shebang lines and commented-out text were removed from every `.sv`, `.svh`, `.py`, `.sh`, `.ps1`, `.tcl`, `.ys`, `.xdc`, `.sdc`, `requirements.txt` and `.gitignore` file, and the header lines written by the generators (`qnn_model.py`, `gen_test_vectors.py`, `run_synthesis.py`) were dropped. No logic was changed. `scripts/check_no_comments.py` reports 0 comments in 97 source files. `run_all` was re-run from a clean `build/`: 13/13 stages PASS, with the same results as before (17/17 mutants killed, RTL 345/360, 0 mismatches). Documentation under `docs/` keeps its descriptive text.
