`timescale 1ns/1ps

// Master-only boundary tests. The TB acts as a deliberately slow slave.
// Unlike the UART slave, it can accept W before AW and delay AR arbitrarily.
module axi_master_boundary_cases(input logic clk, output logic done = 0);
    logic rst_n = 0;
    logic cpu_req = 0, cpu_we = 0;
    logic [31:0] cpu_addr = 0, cpu_wdata = 0, cpu_rdata;
    logic [3:0] cpu_wstrb = 0;
    logic stall, error;
    integer checks = 0, fails = 0;
    axi_lite_if bus(clk, rst_n);
    axi_lite_master dut(
        .clk(clk), .rst_n(rst_n), .cpu_req(cpu_req), .cpu_we(cpu_we),
        .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_wstrb(cpu_wstrb),
        .cpu_rdata(cpu_rdata), .axi_stall(stall), .axi_error(error),
        .axi_error_is_handled(1'b0), .axi(bus)
    );

    task automatic check(input logic condition, input string message);
        checks++;
        if (condition !== 1'b1) begin
            fails++;
            $display("FAIL master-only: %s time=%0t", message, $time);
        end
    endtask

    // Store the previous edge's blocked condition, not the current READY.
    // A VALID must survive the edge at which READY finally rises too.
    logic aw_wait = 0, w_wait = 0, ar_wait = 0;
    logic [34:0] saved_aw, saved_ar;
    logic [35:0] saved_w;
    integer aw_count = 0, w_count = 0, b_count = 0, ar_count = 0, r_count = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            aw_wait = 0; w_wait = 0; ar_wait = 0;
        end else begin
            if (aw_wait) check(bus.aw_valid && {bus.aw_addr,bus.aw_prot} === saved_aw,
                               "AWVALID/address/protection held until handshake");
            if (w_wait) check(bus.w_valid && {bus.w_data,bus.w_strb} === saved_w,
                              "WVALID/data/strobes held until handshake");
            if (ar_wait) check(bus.ar_valid && {bus.ar_addr,bus.ar_prot} === saved_ar,
                               "ARVALID/address/protection held until handshake");
            aw_wait = bus.aw_valid && !bus.aw_ready;
            w_wait = bus.w_valid && !bus.w_ready;
            ar_wait = bus.ar_valid && !bus.ar_ready;
            saved_aw = {bus.aw_addr,bus.aw_prot};
            saved_ar = {bus.ar_addr,bus.ar_prot};
            saved_w = {bus.w_data,bus.w_strb};
            if(bus.aw_valid && bus.aw_ready) aw_count++;
            if(bus.w_valid && bus.w_ready) w_count++;
            if(bus.b_valid && bus.b_ready) b_count++;
            if(bus.ar_valid && bus.ar_ready) ar_count++;
            if(bus.r_valid && bus.r_ready) r_count++;
        end
    end

    task automatic idle_slave;
        bus.aw_ready = 0; bus.w_ready = 0; bus.b_valid = 0; bus.b_resp = 0;
        bus.ar_ready = 0; bus.r_valid = 0; bus.r_data = 0; bus.r_resp = 0;
    endtask

    task automatic reset_bus;
        @(negedge clk); rst_n = 0; cpu_req = 0; idle_slave();
        repeat(2) @(posedge clk);
        @(negedge clk);
        check(!bus.aw_valid && !bus.w_valid && !bus.ar_valid && !bus.b_ready && !bus.r_ready,
              "reset clears pending master channel state");
        rst_n = 1;
    endtask

    // order=0: AW first, order=1: W first, order=2: same edge.
    task automatic write_case(input integer order, input logic [1:0] response);
        integer a0, w0, b0;
        a0 = aw_count; w0 = w_count; b0 = b_count;
        @(negedge clk);
        cpu_req = 1; cpu_we = 1; cpu_addr = 32'h0001_0000;
        cpu_wdata = 32'h1234_abcd; cpu_wstrb = 4'b0101;
        do @(posedge clk); while (!(bus.aw_valid && bus.w_valid));
        check(bus.aw_addr == cpu_addr && bus.w_data == cpu_wdata && bus.w_strb == cpu_wstrb,
              "CPU write payload captured correctly");
        // Hold both address and data off for several cycles.
        repeat(3) begin @(posedge clk); check(stall && !error, "stall stays high before response"); end
        fork
            begin
                repeat(order == 1 ? 4 : 1) @(negedge clk);
                bus.aw_ready = 1;
                do @(posedge clk); while (!bus.aw_valid);
                @(negedge clk); bus.aw_ready = 0;
            end
            begin
                repeat(order == 0 ? 4 : 1) @(negedge clk);
                bus.w_ready = 1;
                do @(posedge clk); while (!bus.w_valid);
                @(negedge clk); bus.w_ready = 0;
            end
        join
        repeat(3) begin @(posedge clk); check(stall && !error, "stall survives delayed B response"); end
        @(negedge clk); bus.b_valid = 1; bus.b_resp = response;
        do @(posedge clk); while (!bus.b_ready);
        check(!stall && error == (response != 0), "B handshake releases stall and reports error correctly");
        @(negedge clk); bus.b_valid = 0; cpu_req = 0;
        repeat(2) @(posedge clk);
        @(negedge clk);
        check(aw_count == a0+1 && w_count == w0+1 && b_count == b0+1,
              "exactly one AW/W/B handshake, no duplicated transaction");
        check(!bus.aw_valid && !bus.w_valid && !error, "master returns idle after write");
    endtask

    task automatic read_case(input logic [1:0] response, input logic [31:0] data);
        integer a0, r0;
        a0 = ar_count; r0 = r_count;
        @(negedge clk); cpu_req = 1; cpu_we = 0; cpu_addr = 32'h0001_0004;
        do @(posedge clk); while (!bus.ar_valid);
        check(bus.ar_addr == cpu_addr, "CPU read address captured correctly");
        repeat(4) begin @(posedge clk); check(stall && !error, "AR backpressure stalls CPU"); end
        @(negedge clk); bus.ar_ready = 1;
        @(posedge clk);
        @(negedge clk); bus.ar_ready = 0;
        repeat(3) begin @(posedge clk); check(stall && !error, "delayed R response stalls CPU"); end
        @(negedge clk); bus.r_valid = 1; bus.r_data = data; bus.r_resp = response;
        do @(posedge clk); while (!bus.r_ready);
        check(!stall && error == (response != 0), "R handshake releases stall and reports error correctly");
        check(cpu_rdata === data, "read data visible on handshake edge");
        @(negedge clk); bus.r_valid = 0; bus.r_data = ~data; cpu_req = 0;
        repeat(2) @(posedge clk);
        @(negedge clk);
        check(cpu_rdata === data, "read buffer survives changes to external RDATA");
        check(ar_count == a0+1 && r_count == r0+1, "exactly one AR/R handshake");
    endtask

    // Reset with an incomplete write address/data pair, or an outstanding read.
    // The TB slave also resets: reset is allowed to cancel these transactions.
    task automatic interrupted_transaction(input integer phase);
        @(negedge clk); idle_slave(); cpu_req = 1; cpu_we = (phase < 3);
        if(phase < 3) begin
            do @(posedge clk); while (!(bus.aw_valid && bus.w_valid));
            if(phase > 0) begin
                @(negedge clk); bus.aw_ready = 1;
                @(posedge clk);
                @(negedge clk); bus.aw_ready = 0;
            end
            if(phase == 2) begin
                @(negedge clk); bus.w_ready = 1;
                @(posedge clk);
                @(negedge clk); bus.w_ready = 0;
                repeat(2) @(posedge clk);
            end
        end else begin
            do @(posedge clk); while (!bus.ar_valid);
            if(phase == 4) begin
                @(negedge clk); bus.ar_ready = 1;
                @(posedge clk);
                @(negedge clk); bus.ar_ready = 0;
                repeat(2) @(posedge clk);
            end
        end
        reset_bus();
        repeat(2) @(posedge clk);
        @(negedge clk);
        check(!bus.aw_valid && !bus.w_valid && !bus.ar_valid && !stall,
              "no cancelled request reappears after reset");
    endtask

    initial begin
        idle_slave(); reset_bus();
        write_case(0, 2'b00); write_case(1, 2'b10); write_case(2, 2'b11);
        read_case(2'b00, 32'h89ab_cdef); read_case(2'b10, 32'h1357_2468);
        read_case(2'b11, 32'hffff_0000);
        for(integer i=0; i<5; i++) interrupted_transaction(i);
        // A successful transaction after all resets verifies recovery too.
        write_case(1, 2'b00); read_case(2'b00, 32'hface_cafe);
        $display("Master boundary cases: %0d checks, %0d failures", checks, fails);
        done = 1;
    end
endmodule
