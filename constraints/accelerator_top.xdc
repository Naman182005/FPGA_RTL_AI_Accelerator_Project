create_clock -name clk -period 10.000 [get_ports clk]
set_clock_uncertainty 0.200 [get_clocks clk]

set_input_delay  -clock clk -max 4.000 [get_ports {s_axil_* ce}]
set_input_delay  -clock clk -min 0.500 [get_ports {s_axil_* ce}]
set_output_delay -clock clk -max 4.000 [get_ports {s_axil_* irq busy}]
set_output_delay -clock clk -min 0.000 [get_ports {s_axil_* irq busy}]

set_false_path -from [get_ports rst_n]
