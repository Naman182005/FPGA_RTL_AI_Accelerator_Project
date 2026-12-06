

logic [31:0] rng_state = 32'h2026_1203;
int          checks = 0;

task automatic rng_seed(input logic [31:0] s);
    rng_state = (s == 32'd0) ? 32'h1 : s;
endtask

task automatic rnd32(output logic [31:0] r);
    logic [31:0] x;
    x = rng_state;
    x = x ^ (x << 13);
    x = x ^ (x >> 17);
    x = x ^ (x << 5);
    rng_state = x;
    r = x;
endtask

task automatic rnd_range(input int lo, input int hi, output int r);
    logic [31:0] x;
    rnd32(x);
    r = lo + (x % (hi - lo + 1));
endtask

task automatic fail(input logic [8*64-1:0] msg);
    errors = errors + 1;
    if (errors <= 20) $display("FAIL %0s (time %0t)", msg, $time);
endtask

task automatic chk(input logic cond, input logic [8*64-1:0] msg);
    checks = checks + 1;
    if (!cond) fail(msg);
endtask

task automatic finish_test(input logic [8*40-1:0] name);
    if (errors == 0) $display("TEST_RESULT: PASS %0s (%0d checks)", name, checks);
    else             $display("TEST_RESULT: FAIL %0s (%0d errors / %0d checks)", name, errors, checks);
    $finish;
endtask
