import os

import common as C

INC = [C.TB_COMMON, C.DATA_DIR]

UNIT_TESTS = [
    ('tb_mac_unit', 'tb_mac_unit', 'tb/unit/tb_mac_unit.sv',
     'exhaustive 8x8 signed products, operand isolation'),
    ('tb_accumulator', 'tb_accumulator', 'tb/unit/tb_accumulator.sv',
     'signed accumulation, overflow saturation, first/last, ce, reset'),
    ('tb_processing_element', 'tb_processing_element', 'tb/unit/tb_processing_element.sv',
     'PE forwarding, latency, back-to-back dot products, ce'),
    ('tb_systolic_array', 'tb_systolic_array', 'tb/unit/tb_systolic_array.sv',
     '4x4 / 2x3 / 17-bit-acc arrays vs reference matmul, back-to-back tiles, saturation'),
    ('tb_activation_relu', 'tb_activation_relu', 'tb/unit/tb_activation_relu.sv',
     'identity / ReLU / ReLU-clip over all inputs, zero points'),
    ('tb_quantization_unit', 'tb_quantization_unit', 'tb/unit/tb_quantization_unit.sv',
     '3000 Python bit-exact requant vectors, 2-cycle latency, ce bubbles'),
    ('tb_memory_buffers', 'tb_memory_buffers', 'tb/unit/tb_memory_buffers.sv',
     'IFM/WGT/BIAS/OFM read/write, lanes, ownership switch, init files'),
    ('tb_address_generator', 'tb_address_generator', 'tb/unit/tb_address_generator.sv',
     'random tiles, strided addresses, stream flag alignment, issue interval, ce'),
    ('tb_accelerator_controller', 'tb_accelerator_controller', 'tb/unit/tb_accelerator_controller.sv',
     'FSM transitions, tile order, serial mode, 13 invalid configs, start-busy'),
    ('tb_infrastructure', 'tb_infrastructure', 'tb/unit/tb_infrastructure.sv',
     'reset controller, perf counter saturation, FIFO vs model, argmax ties'),
]

SWEEP = [(2, 2, 2048, 32), (4, 4, 1024, 32), (4, 8, 1024, 32), (8, 4, 1024, 32), (8, 8, 1024, 32)]

def unit_sources(tb_rel):
    return C.rtl_sources() + [os.path.join(C.ROOT, tb_rel)]

def integration_sources():
    return C.rtl_sources() + [os.path.join(C.TB_DIR, 'integration', 'tb_accelerator_top.sv')]
