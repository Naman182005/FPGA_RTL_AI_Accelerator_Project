# User Guide

## 1. Requirements

| Needed | Version | Notes |
|---|---|---|
| Python | ≥ 3.8 (tested 3.13) | |
| NumPy | ≥ 1.20 (tested 2.5) | |
| scikit-learn | ≥ 1.0 (tested 1.9) | bundled *digits* dataset, no download |
| Matplotlib | ≥ 3.3 (tested 3.11) | figures only |
| HDL simulator | none required | the project simulator `tools/pyvsim` is pure Python |
| Optional | Icarus Verilog ≥ 12, Verilator ≥ 5, Yosys, sv2v, Vivado, Quartus, GTKWave | detected automatically, reported as NOT AVAILABLE if missing |

```bash
python -m pip install -r requirements.txt
python scripts/setup_environment.py            # inventory + structure check + simulator self-test
```

## 2. Run everything

```bash
python scripts/run_all.py          # Linux / macOS / Windows
./scripts/run_all.sh               # Linux / macOS shell wrapper
```
```powershell
powershell -ExecutionPolicy Bypass -File scripts\run_all.ps1
```

About 3 minutes on one core. The final summary lists every stage with PASS/FAIL, then the optional tools with NOT AVAILABLE where applicable. The exit code is 0 only if all stages pass. Each `.py` script has `.sh` and `.ps1` wrappers with the same name; set `PYTHON` to choose the interpreter.

## 3. Individual steps

| Command | Output |
|---|---|
| `python model/qnn_model.py [--n-batch 64 --batch-index 0 --rows 4 --cols 4]` | trains, quantizes, writes `data/generated/*.hex`, `net_config.svh`, `model_report.json` |
| `python model/gen_test_vectors.py` | 3,000 requantization vectors for `tb_quantization_unit` |
| `python scripts/compile_rtl.py` | `reports/compile.json`, `rtl_lint.json`, `rtl_elab_stats.json` |
| `python scripts/run_unit_tests.py [--only tb_mac_unit] [--sim icarus]` | `reports/unit_tests.json`, `reports/logs/tb_*.log` |
| `python scripts/run_integration_tests.py` | `reports/integration_tests.json`, `reports/logs/integration/` |
| `python scripts/run_mutation_tests.py [--only M05]` | `reports/mutation_tests.json` |
| `python scripts/run_regression.py` | the six verification stages, `reports/regression.json` |
| `python scripts/run_inference.py [--n-batch 60]` | `reports/inference.json` |
| `python scripts/run_performance.py` | `reports/performance.json` |
| `python scripts/run_power_proxy.py` | `reports/power_proxy.json`, VCDs in `build/power/*/activity.vcd` |
| `python scripts/run_synthesis.py` | `reports/synthesis.json` (+ `build/yosys/`, `build/vivado/` if tools exist) |
| `python scripts/generate_reports.py` | `docs/figures/*.png`, `reports/RESULTS_SUMMARY.md` |

Shell wrappers have no shebang line; start them with `sh scripts/<name>.sh`. `python scripts/check_no_comments.py` confirms that source files carry no comments.

## 4. Running one simulation by hand

```bash
# unit test with pyvsim
PYTHONPATH=tools python -m pyvsim -s tb_mac_unit -I tb/common rtl/*.sv tb/unit/tb_mac_unit.sv

# the same with Icarus Verilog (if installed)
iverilog -g2012 -s tb_mac_unit -I tb/common -o build/tb_mac_unit.vvp rtl/*.sv tb/unit/tb_mac_unit.sv
vvp build/tb_mac_unit.vvp

# integration test on generated data (run from the data directory so the .hex paths resolve)
python model/qnn_model.py
cd data/generated
PYTHONPATH=../../tools python -m pyvsim -s tb_accelerator_top -I ../../tb/common -I . \
    ../../rtl/*.sv ../../tb/integration/tb_accelerator_top.sv            # add -D FRONTDOOR for AXI loading
```

pyvsim options: `-s top`, `-I dir`, `-D NAME[=val]`, `--lint` (elaborate only), `--stats file.json`. Testbenches print `TEST_RESULT: PASS|FAIL <name>`.

## 5. Waveforms

`$dumpfile/$dumpvars` are supported by pyvsim. `run_power_proxy.py` writes `build/power/opiso_on/activity.vcd`; open it with GTKWave (`gtkwave build/power/opiso_on/activity.vcd`). A rendered excerpt is `docs/figures/waveform_systolic_array.png`. To dump the integration testbench, add `$dumpfile("top.vcd"); $dumpvars(0, tb_accelerator_top);` to its initial block. The file will be large.

## 6. Using the accelerator from software (driver sequence)

For each layer (see SYSTEM_ARCHITECTURE §5 for the register map):

```c
// load memories once (or initialize with $readmemh / IFM_INIT ... parameters)
for (e = 0; e < n_w; e++)  wr(0x20000 + 4*e, w[e]);      // INT8 weights, WGT layout
for (o = 0; o < M;   o++)  wr(0x30000 + 4*(bias_base+o), b[o]);
for (e = 0; e < n_x; e++)  wr(0x10000 + 4*e, x[e]);      // INT8 activations, IFM layout
// configure
wr(M_REG, M); wr(K_REG, K); wr(NB_REG, NB);
wr(IFM_BASE, ...); wr(WGT_BASE, ...); wr(BIAS_BASE, ...); wr(OUT_BASE, ...); wr(AM_BASE, ...);
wr(MULT, m0); wr(SHIFT, s); wr(ZP, zp);
wr(ACT_CFG, (clip << 8) | mode);                // 1 = ReLU
wr(LAYER_CFG, argmax<<2 | dst_ifm<<1 | bias_en);
wr(CORE_CFG, 0b011);                             // IRQ_EN | CLK_EN (SERIAL = bit 2)
wr(CTRL, 1);                                     // START
wait_irq();
st = rd(STATUS); if (st & 4) error(rd(ERR_CODE));
cycles = rd(PERF_CYCLES);
wr(STATUS, 0x1E);                                // W1C: DONE, ERROR, SAT, CLIP
```

The model's `net_config.svh` and `model_report.json` contain the exact values for the MLP.

## 7. Changing parameters

* **Array size:** `python model/qnn_model.py --rows 8 --cols 8` generates matching data. Instantiate `accelerator_top #(.ROWS(8), .COLS(8))`; the integration testbench takes them from `net_config.svh`. ROWS must be a power of two. The batch must be a multiple of COLS.
* **Network:** any chain of fully-connected layers fits if its regions fit the memory depths (the controller rejects layouts that do not; error codes 4–9).
* **Quantization:** MULT, SHIFT, ZP and ACT_CFG are run-time registers. `model/qnn_model.py` shows how they are derived from float scales.

## 8. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `TEST_RESULT` missing → FAIL | simulation crashed or timed out; see `reports/logs/<test>.log` |
| `ModuleNotFoundError: sklearn` | `pip install -r requirements.txt` |
| STATUS.ERROR after START | read ERR_CODE (SYSTEM_ARCHITECTURE §4) |
| SLVERR on memory access | core busy, or address outside the memory |
| Icarus/Verilator differ from pyvsim | please report the test; see KNOWN_LIMITATIONS §1 |
