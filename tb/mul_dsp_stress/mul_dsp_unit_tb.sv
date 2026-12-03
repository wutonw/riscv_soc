`timescale 1ns/1ps
module mul_dsp_unit_tb;
    reg clk = 0, rst_n = 0, valid = 0, active = 0;
    reg [2:0] m_op;
    reg [31:0] op1, op2;
    wire [31:0] result;
    wire stall;
    reg [98:0] vectors [0:199999];
    reg [1023:0] vector_file;
    integer count, i, latency, stage, failures, cycles, op, phase;
    // Multiplier latency comes from the actual IP; division is variable latency.
    m_ext #(.PIPELINE_STAGE(`MUL_IP_LATENCY)) dut(.clk(clk), .rst_n(rst_n), .id_ex_valid(valid), .id_ex_is_m_ext(active),
              .m_op(m_op), .op1(op1), .op2(op2), .m_ext_result(result), .m_ext_stall(stall));
    always #5 clk = ~clk;
    initial begin
        if (!$value$plusargs("VECTORS=%s", vector_file) || !$value$plusargs("COUNT=%d", count) ||
            !$value$plusargs("LATENCY=%d", latency)) $fatal(1, "missing unit arguments");
        if (count < 1 || count > 200000) $fatal(1, "invalid vector count");
        $readmemh(vector_file, vectors, 0, count-1);
        failures = 0;
        repeat (4) @(posedge clk);
        @(negedge clk) rst_n = 1;
        for (i = 0; i < count; i = i + 1) begin
            @(negedge clk);
            {m_op, op1, op2} = vectors[i][98:32];
            valid = 1; active = 1;
            #1;
            if (stall !== 1'b1) $fatal(1, "unit did not stall at M request");
            if (m_op[2]) begin
                @(posedge clk);
                #1;
                // A forwarding producer may disappear while division holds EX.
                @(negedge clk);
                op1 = ~op1;
                op2 = ~op2;
                cycles = 1;
                while (stall === 1'b1 && cycles < 40) begin
                    @(posedge clk); #1;
                    cycles = cycles + 1;
                end
                if (stall !== 1'b0) $fatal(1, "division timeout/unknown stall vector %0d", i);
            end else begin
                for (stage = 0; stage < latency; stage = stage + 1) begin
                    @(posedge clk);
                    #1;
                    if (stall !== (stage < latency-1))
                        $fatal(1, "wrong multiply handshake at stage %0d latency %0d", stage, latency);
                end
            end
            #1;
            if (result !== vectors[i][31:0]) begin
                if (failures < 12) $display("FAIL unit op=%0d a=%08x b=%08x got=%08x expected=%08x",
                    m_op, vectors[i][95:64], vectors[i][63:32], result, vectors[i][31:0]);
                failures = failures + 1;
            end
            // Consume this result, then issue the next vector without a bubble.
            @(posedge clk); #1;
        end
        @(negedge clk); valid = 0; active = 0; m_op = 4;
        #1;
        if (stall !== 0) $fatal(1, "invalid M instruction still stalls");
        repeat (3) @(posedge clk);
        @(negedge clk); valid = 1;
        #1;
        if (stall !== 0) $fatal(1, "non-M instruction with stale division op stalls");
        // Cancel all four division operations during preparation, calculation,
        // and completion. A fresh request must then produce the correct result.
        for (op = 4; op < 8; op = op + 1) begin
            for (phase = 0; phase < 3; phase = phase + 1) begin
                @(negedge clk); valid = 1; active = 1; m_op = op;
                op1 = 32'h80000000; op2 = 7;
                @(posedge clk); #1;
                if (phase == 1) repeat (10) begin @(posedge clk); #1; end
                if (phase == 2) begin
                    cycles = 0;
                    while (stall === 1 && cycles < 40) begin
                        @(posedge clk); #1; cycles = cycles + 1;
                    end
                    if (stall !== 0) $fatal(1, "cancel completion timeout");
                end
                @(negedge clk); valid = 0;
                #1;
                if (stall !== 0) $fatal(1, "canceled division still stalls");
                @(posedge clk); #1;
                @(negedge clk); valid = 1; m_op = 4; op1 = 7; op2 = 3;
                #1; cycles = 0;
                while (stall === 1 && cycles < 40) begin
                    @(posedge clk); #1; cycles = cycles + 1;
                end
                if (stall !== 0 || result !== 2) $fatal(1, "division after cancel failed");
                @(posedge clk); #1;
                @(negedge clk); valid = 0;
                @(posedge clk); #1;
            end
        end
        @(negedge clk); valid = 1; m_op = 7; op1 = 32'hffffffff; op2 = 3;
        repeat (8) @(posedge clk);
        @(negedge clk); rst_n = 0; valid = 0;
        #1;
        if (stall !== 0) $fatal(1, "reset did not release division stall");
        @(posedge clk); #1;
        @(negedge clk); rst_n = 1; valid = 1; m_op = 6; op1 = -7; op2 = 3;
        #1; cycles = 0;
        while (stall === 1 && cycles < 40) begin
            @(posedge clk); #1; cycles = cycles + 1;
        end
        if (stall !== 0 || result !== 32'hffffffff) $fatal(1, "division after reset failed");
        if (failures) $fatal(1, "%0d unit errors", failures);
        $display("PASS: RV32M actual multiplier IP/divider, %0d golden vectors, back-to-back, changed inputs, cancel/reset", count);
        $finish;
    end
endmodule
