set part xc7a35tcpg236-1
if {[llength $argv] > 0} { set part [lindex $argv 0] }
set out build/vivado
file mkdir $out

set rtl_files {
    rtl/mac_unit.sv
    rtl/accumulator.sv
    rtl/processing_element.sv
    rtl/systolic_array.sv
    rtl/activation_relu.sv
    rtl/quantization_unit.sv
    rtl/argmax_unit.sv
    rtl/postprocess_unit.sv
    rtl/sdp_ram.sv
    rtl/input_buffer.sv
    rtl/weight_buffer.sv
    rtl/bias_buffer.sv
    rtl/output_buffer.sv
    rtl/address_generator.sv
    rtl/sync_fifo.sv
    rtl/accelerator_controller.sv
    rtl/performance_counter.sv
    rtl/reset_controller.sv
    rtl/axi_lite_slave.sv
    rtl/control_registers.sv
    rtl/accelerator_top.sv
}
foreach f $rtl_files { read_verilog -sv $f }
read_xdc -mode out_of_context constraints/accelerator_top.xdc

synth_design -top accelerator_top -part $part -mode out_of_context -flatten_hierarchy rebuilt \
    -verilog_define SYNTHESIS
write_checkpoint -force $out/post_synth.dcp
report_utilization       -file $out/utilization_synth.rpt
report_utilization -hierarchical -file $out/utilization_synth_hier.rpt
report_timing_summary    -file $out/timing_synth.rpt
report_drc               -file $out/drc_synth.rpt

opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force $out/post_route.dcp
report_utilization       -file $out/utilization_impl.rpt
report_timing_summary -max_paths 20 -file $out/timing_impl.rpt
report_clock_utilization -file $out/clock_util.rpt
report_power             -file $out/power_estimate.rpt
puts "VIVADO_FLOW_DONE part=$part"
