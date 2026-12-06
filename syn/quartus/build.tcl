package require ::quartus::project
package require ::quartus::flow
set device 5CSEMA5F31C6
if {[llength $argv] > 0} { set device [lindex $argv 0] }
set root ../..

project_new accelerator_top -overwrite
set_global_assignment -name FAMILY "Cyclone V"
set_global_assignment -name DEVICE $device
set_global_assignment -name TOP_LEVEL_ENTITY accelerator_top
set_global_assignment -name VERILOG_MACRO "SYNTHESIS=1"
set_global_assignment -name SDC_FILE $root/constraints/accelerator_top.sdc
set_global_assignment -name NUM_PARALLEL_PROCESSORS ALL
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
foreach f $rtl_files { set_global_assignment -name SYSTEMVERILOG_FILE $root/$f }
set_instance_assignment -name VIRTUAL_PIN ON -to *
set_instance_assignment -name VIRTUAL_PIN OFF -to clk

execute_flow -compile
project_close
puts "QUARTUS_FLOW_DONE device=$device"
