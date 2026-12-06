

localparam logic [19:0] R_CTRL      = 20'h00000;
localparam logic [19:0] R_STATUS    = 20'h00004;
localparam logic [19:0] R_ERR_CODE  = 20'h00008;
localparam logic [19:0] R_M         = 20'h0000C;
localparam logic [19:0] R_K         = 20'h00010;
localparam logic [19:0] R_NB        = 20'h00014;
localparam logic [19:0] R_IFM_BASE  = 20'h00018;
localparam logic [19:0] R_WGT_BASE  = 20'h0001C;
localparam logic [19:0] R_BIAS_BASE = 20'h00020;
localparam logic [19:0] R_OUT_BASE  = 20'h00024;
localparam logic [19:0] R_AM_BASE   = 20'h00028;
localparam logic [19:0] R_MULT      = 20'h0002C;
localparam logic [19:0] R_SHIFT     = 20'h00030;
localparam logic [19:0] R_ZP        = 20'h00034;
localparam logic [19:0] R_ACT_CFG   = 20'h00038;
localparam logic [19:0] R_LAYER_CFG = 20'h0003C;
localparam logic [19:0] R_SLOT_MIN  = 20'h00040;
localparam logic [19:0] R_CORE_CFG  = 20'h00044;
localparam logic [19:0] R_P_CYCLES  = 20'h00050;
localparam logic [19:0] R_P_PE_ACT  = 20'h00054;
localparam logic [19:0] R_P_TILES   = 20'h00058;
localparam logic [19:0] R_P_ROWS    = 20'h0005C;
localparam logic [19:0] R_P_SAT     = 20'h00060;
localparam logic [19:0] R_P_CLIP    = 20'h00064;
localparam logic [19:0] R_P_STALL   = 20'h00068;
localparam logic [19:0] R_P_CE_OFF  = 20'h0006C;
localparam logic [19:0] R_HW_CFG    = 20'h00070;
localparam logic [19:0] R_HW_MEM    = 20'h00074;
localparam logic [19:0] R_VERSION   = 20'h00078;
localparam logic [19:0] MEM_IFM     = 20'h10000;
localparam logic [19:0] MEM_WGT     = 20'h20000;
localparam logic [19:0] MEM_BIAS    = 20'h30000;
localparam logic [19:0] MEM_OFM     = 20'h40000;

int bus_cycles_guard = 1000;

function automatic logic [19:0] ea(input logic [19:0] region, input int idx);
    ea = region + idx * 4;
endfunction

task automatic axil_write(input logic [19:0] addr, input logic [31:0] data, output logic [1:0] resp);
    int guard;
    #1;
    awvalid = 1'b1; awaddr = addr; wvalid = 1'b1; wdata = data; bready = 1'b1;
    guard = 0;
    @(negedge clk);
    while ((!(awready && wready)) && guard <= bus_cycles_guard) begin
        @(negedge clk);
        guard = guard + 1;
    end
    if (guard > bus_cycles_guard) begin
        $display("FAIL axil_write timeout (awready) addr=%h", addr);
        errors = errors + 1;
    end
    @(posedge clk); #1;
    awvalid = 1'b0; wvalid = 1'b0;
    guard = 0;
    @(negedge clk);
    while ((!bvalid) && guard <= bus_cycles_guard) begin
        @(negedge clk);
        guard = guard + 1;
    end
    if (guard > bus_cycles_guard) begin
        $display("FAIL axil_write timeout (bvalid) addr=%h", addr);
        errors = errors + 1;
    end
    resp = bresp;
    @(posedge clk); #1;
    bready = 1'b0;
endtask

task automatic axil_read(input logic [19:0] addr, output logic [31:0] data, output logic [1:0] resp);
    int guard;
    #1;
    arvalid = 1'b1; araddr = addr; rready = 1'b1;
    guard = 0;
    @(negedge clk);
    while ((!arready) && guard <= bus_cycles_guard) begin
        @(negedge clk);
        guard = guard + 1;
    end
    if (guard > bus_cycles_guard) begin
        $display("FAIL axil_read timeout (arready) addr=%h", addr);
        errors = errors + 1;
    end
    @(posedge clk); #1;
    arvalid = 1'b0;
    guard = 0;
    @(negedge clk);
    while ((!rvalid) && guard <= bus_cycles_guard) begin
        @(negedge clk);
        guard = guard + 1;
    end
    if (guard > bus_cycles_guard) begin
        $display("FAIL axil_read timeout (rvalid) addr=%h", addr);
        errors = errors + 1;
    end
    data = rdata;
    resp = rresp;
    @(posedge clk); #1;
    rready = 1'b0;
endtask

task automatic wr(input logic [19:0] addr, input logic [31:0] data);
    logic [1:0] r;
    axil_write(addr, data, r);
    if (r !== 2'b00) begin
        $display("FAIL write %h <= %h returned resp %0d", addr, data, r);
        errors = errors + 1;
    end
endtask

task automatic rd(input logic [19:0] addr, output logic [31:0] data);
    logic [1:0] r;
    axil_read(addr, data, r);
    if (r !== 2'b00) begin
        $display("FAIL read %h returned resp %0d", addr, r);
        errors = errors + 1;
    end
endtask

task automatic check32(input logic [8*40-1:0] what, input logic [31:0] got, input logic [31:0] exp);
    if (got !== exp) begin
        $display("FAIL %s: got %h expected %h", what, got, exp);
        errors = errors + 1;
    end
endtask

task automatic wait_irq(input int max_cycles, output int cycles);
    cycles = 0;
    while (!irq && cycles < max_cycles) begin
        @(posedge clk);
        cycles = cycles + 1;
    end
    if (!irq) begin
        $display("FAIL timeout waiting for irq after %0d cycles", max_cycles);
        errors = errors + 1;
    end
    #1;
endtask
