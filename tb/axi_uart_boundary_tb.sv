`timescale 1ns/1ps

// AXI-Lite master + UART slave boundary test.
//
// Coverage:
//   1) master/slave normal write and invalid write response
//   2) master invalid read response
//   3) slave AW-first and W-first arrival
//   4) BVALID/RVALID held while READY is low
//   5) FIFO-full backpressure on WREADY
//   6) protocol assertions: VALID payload must not change before handshake
//
// This testbench does not change RTL.  It uses hierarchical force only to
// make the RX-data and TX-full boundary conditions deterministic.
module axi_uart_boundary_tb;
    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    integer fails = 0;
    integer checks = 0;
    wire master_cases_done;
    axi_master_boundary_cases u_master_cases(.clk(clk), .done(master_cases_done));

    // A missing response must fail the test, rather than hang run-all forever.
    initial begin
        #2_000_000;
        $fatal(1, "TIMEOUT: AXI boundary test did not finish");
    end

    task automatic check(input logic condition, input string message);
        begin
            checks = checks + 1;
            if (condition) $display("OK   %s", message);
            else begin
                fails = fails + 1;
                $display("FAIL %s", message);
            end
        end
    endtask

    // ------------------------------------------------------------------
    // Real master -> UART slave path
    // ------------------------------------------------------------------
    axi_lite_if master_axi(.aclk(clk), .aresetn(rst_n));
    logic cpu_req, cpu_we;
    logic [31:0] cpu_addr, cpu_wdata;
    logic [3:0] cpu_wstrb;
    logic [31:0] cpu_rdata;
    logic axi_stall, axi_error;
    logic axi_error_is_handled = 1'b0;
    logic master_uart_tx;

    axi_lite_master u_master (
        .clk(clk), .rst_n(rst_n),
        .axi_stall(axi_stall), .axi_error(axi_error),
        .axi_error_is_handled(axi_error_is_handled),
        .cpu_req(cpu_req), .cpu_we(cpu_we), .cpu_addr(cpu_addr),
        .cpu_wdata(cpu_wdata), .cpu_wstrb(cpu_wstrb), .cpu_rdata(cpu_rdata),
        .axi(master_axi)
    );

    uart_axi_slave #(.UART_BASE(32'h0001_0000)) u_master_slave (
        .axi(master_axi), .uart_tx(master_uart_tx), .uart_rx(1'b1)
    );

    // Hold a CPU request until the AXI response handshake.  This matches the
    // core's ex_mem request lifetime while axi_stall is asserted.
    task automatic master_write(
        input logic [31:0] addr,
        input logic [31:0] data,
        input logic [3:0]  strb,
        input logic [1:0]  expected_resp
    );
        integer timeout;
        begin
            @(negedge clk);
            cpu_addr = addr; cpu_wdata = data; cpu_wstrb = strb;
            cpu_we = 1'b1; cpu_req = 1'b1;
            timeout = 0;
            while (!(master_axi.b_valid && master_axi.b_ready) && timeout < 200000) begin
                @(posedge clk); timeout = timeout + 1;
            end
            check(timeout < 200000, "master write reaches B handshake");
            if (timeout < 200000) begin
                check(master_axi.b_resp == expected_resp, "master write BRESP matches");
                check(!axi_stall, "master releases stall on B handshake");
            end
            @(negedge clk); cpu_req = 1'b0; cpu_we = 1'b0;
        end
    endtask

    task automatic master_read_error(input logic [31:0] addr);
        integer timeout;
        begin
            @(negedge clk);
            cpu_addr = addr; cpu_we = 1'b0; cpu_req = 1'b1;
            timeout = 0;
            while (!(master_axi.r_valid && master_axi.r_ready) && timeout < 200000) begin
                @(posedge clk); timeout = timeout + 1;
            end
            check(timeout < 200000, "master read reaches R handshake");
            if (timeout < 200000) begin
                check(master_axi.r_resp == 2'b10, "invalid read returns SLVERR");
                // AXI does not require RDATA=0 when RRESP reports an error.
                check(axi_error, "master reports error on R handshake");
            end
            @(negedge clk); cpu_req = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------
    // Directly driven UART slave path.  This exposes AW/W skew and response
    // backpressure cases which the current master normally does not create.
    // ------------------------------------------------------------------
    axi_lite_if direct_axi(.aclk(clk), .aresetn(rst_n));
    logic direct_uart_tx;
    logic direct_uart_rx = 1'b1;

    uart_axi_slave #(.UART_BASE(32'h0001_0000)) u_direct_slave (
        .axi(direct_axi), .uart_tx(direct_uart_tx), .uart_rx(direct_uart_rx)
    );

    task automatic direct_idle;
        begin
            direct_axi.ar_valid = 1'b0;
            direct_axi.r_ready = 1'b0;
            direct_axi.aw_valid = 1'b0;
            direct_axi.w_valid = 1'b0;
            direct_axi.b_ready = 1'b0;
            direct_axi.ar_addr = '0;
            direct_axi.aw_addr = '0;
            direct_axi.w_data = '0;
            direct_axi.w_strb = '0;
        end
    endtask

    task automatic direct_write_aw_first(
        input logic [31:0] addr,
        input logic [31:0] data,
        input logic [3:0] strb,
        input logic [1:0] expected_resp
    );
        integer timeout;
        begin
            @(negedge clk);
            direct_axi.aw_addr = addr; direct_axi.aw_valid = 1'b1;
            timeout = 0;
            do begin @(posedge clk); timeout = timeout + 1; end
            while (!direct_axi.aw_ready && timeout < 100);
            check(timeout < 100, "slave accepts AW-first address");
            @(negedge clk); direct_axi.aw_valid = 1'b0;
            direct_axi.w_data = data; direct_axi.w_strb = strb; direct_axi.w_valid = 1'b1;
            timeout = 0;
            do begin @(posedge clk); timeout = timeout + 1; end
            while (!(direct_axi.w_valid && direct_axi.w_ready) && timeout < 200000);
            check(timeout < 200000, "slave accepts AW-first data");
            @(negedge clk); direct_axi.w_valid = 1'b0;
            timeout = 0;
            while (!direct_axi.b_valid && timeout < 200000) begin @(posedge clk); timeout = timeout + 1; end
            check(timeout < 200000, "slave produces BVALID");
            if (timeout < 200000) begin
                check(direct_axi.b_resp == expected_resp, "AW-first BRESP matches");
                repeat (2) begin
                    @(posedge clk);
                    check(direct_axi.b_valid && direct_axi.b_resp == expected_resp,
                          "BVALID/BRESP held under backpressure");
                end
            end
            @(negedge clk); direct_axi.b_ready = 1'b1;
            @(posedge clk); @(negedge clk); direct_axi.b_ready = 1'b0;
            check(!direct_axi.b_valid, "BVALID clears after B handshake");
        end
    endtask

    task automatic direct_write_w_first;
        integer timeout;
        begin
            @(negedge clk);
            direct_axi.w_data = 32'h0000005a; direct_axi.w_strb = 4'b0001;
            direct_axi.w_valid = 1'b1;
            repeat (2) begin
                @(posedge clk);
                check(!direct_axi.w_ready && direct_axi.w_data == 32'h0000005a,
                      "W waits and payload stays stable before AW");
            end
            @(negedge clk); direct_axi.aw_addr = 32'h0001_0000; direct_axi.aw_valid = 1'b1;
            timeout = 0;
            do begin @(posedge clk); timeout = timeout + 1; end
            while (!direct_axi.aw_ready && timeout < 100);
            check(timeout < 100, "slave accepts AW after W was presented");
            @(negedge clk); direct_axi.aw_valid = 1'b0;
            timeout = 0;
            do begin @(posedge clk); timeout = timeout + 1; end
            while (!(direct_axi.w_valid && direct_axi.w_ready) && timeout < 100);
            check(timeout < 100, "delayed W eventually handshakes");
            @(negedge clk); direct_axi.w_valid = 1'b0;
            while (!direct_axi.b_valid) @(posedge clk);
            @(negedge clk); direct_axi.b_ready = 1'b1;
            @(posedge clk); @(negedge clk); direct_axi.b_ready = 1'b0;
            check(!direct_axi.b_valid, "W-first response completes");
        end
    endtask

    task automatic direct_fifo_full_backpressure;
        integer timeout;
        begin
            force u_direct_slave.tx_full = 1'b1;
            @(negedge clk);
            direct_axi.aw_addr = 32'h0001_0000; direct_axi.aw_valid = 1'b1;
            do @(posedge clk); while (!direct_axi.aw_ready);
            @(negedge clk); direct_axi.aw_valid = 1'b0;
            direct_axi.w_data = 32'h00000066; direct_axi.w_strb = 4'b0001; direct_axi.w_valid = 1'b1;
            repeat (3) begin
                @(posedge clk);
                check(!direct_axi.w_ready && direct_axi.w_valid && direct_axi.w_data == 32'h66,
                      "FIFO full applies W-channel backpressure");
            end
            // Change the boundary condition away from the sampling edge.
            // Force low explicitly: release alone may leave a forced variable
            // high until its RTL driver next updates.
            @(negedge clk); force u_direct_slave.tx_full = 1'b0;
            timeout = 0;
            do begin @(posedge clk); timeout = timeout + 1; end
            while (!(direct_axi.w_valid && direct_axi.w_ready) && timeout < 200000);
            check(timeout < 200000, "W proceeds after FIFO backpressure clears");
            @(negedge clk); direct_axi.w_valid = 1'b0;
            while (!direct_axi.b_valid) @(posedge clk);
            @(negedge clk); direct_axi.b_ready = 1'b1;
            @(posedge clk); @(negedge clk); direct_axi.b_ready = 1'b0;
            release u_direct_slave.tx_full;
        end
    endtask

    task automatic direct_read_invalid_and_valid;
        integer timeout;
        begin
            // Invalid read must respond; an empty valid RX FIFO intentionally waits.
            @(negedge clk); direct_axi.ar_addr = 32'h0001_0008; direct_axi.ar_valid = 1'b1;
            do @(posedge clk); while (!direct_axi.ar_ready);
            @(negedge clk); direct_axi.ar_valid = 1'b0;
            while (!direct_axi.r_valid) @(posedge clk);
            check(direct_axi.r_resp == 2'b10, "invalid read returns SLVERR");
            repeat (2) begin
                @(posedge clk); check(direct_axi.r_valid && direct_axi.r_resp == 2'b10,
                                      "RVALID/RRESP held under backpressure");
            end
            @(negedge clk); direct_axi.r_ready = 1'b1;
            @(posedge clk); @(negedge clk); direct_axi.r_ready = 1'b0;
            check(!direct_axi.r_valid, "RVALID clears after R handshake");

            force u_direct_slave.rx_empty = 1'b0;
            force u_direct_slave.rx_rd_data = 8'ha5;
            @(negedge clk); direct_axi.ar_addr = 32'h0001_0004; direct_axi.ar_valid = 1'b1;
            do @(posedge clk); while (!direct_axi.ar_ready);
            @(negedge clk); direct_axi.ar_valid = 1'b0;
            while (!direct_axi.r_valid) @(posedge clk);
            check(direct_axi.r_resp == 2'b00 && direct_axi.r_data == 32'ha5,
                  "valid RX read returns data and OKAY");
            @(negedge clk); direct_axi.r_ready = 1'b1;
            @(posedge clk); @(negedge clk); direct_axi.r_ready = 1'b0;
            release u_direct_slave.rx_empty;
            release u_direct_slave.rx_rd_data;
        end
    endtask

    // Protocol assertions: remember LAST cycle's VALID && !READY.
    // Even if READY rises now, VALID/payload must survive until this edge.
    // Sample before NBA; drivers change only on negedge to avoid races.
    logic m_aw_v, m_w_v, m_ar_v, m_b_v, m_r_v;
    logic [31:0] m_aw_addr, m_w_data, m_ar_addr, m_r_data;
    logic [3:0] m_w_strb;
    logic [1:0] m_b_resp, m_r_resp;
    logic d_aw_v, d_w_v, d_ar_v, d_b_v, d_r_v;
    logic [31:0] d_aw_addr, d_w_data, d_ar_addr, d_r_data;
    logic [3:0] d_w_strb;
    logic [1:0] d_b_resp, d_r_resp;

    always @(posedge clk) begin
        if (!rst_n) begin
            m_aw_v = 0; m_w_v = 0; m_ar_v = 0; m_b_v = 0; m_r_v = 0;
            d_aw_v = 0; d_w_v = 0; d_ar_v = 0; d_b_v = 0; d_r_v = 0;
        end else begin
            if (m_aw_v) check(master_axi.aw_valid && master_axi.aw_addr === m_aw_addr, "master AW held under backpressure");
            if (m_w_v) check(master_axi.w_valid && {master_axi.w_data,master_axi.w_strb} === {m_w_data,m_w_strb}, "master W held under backpressure");
            if (m_ar_v) check(master_axi.ar_valid && master_axi.ar_addr === m_ar_addr, "master AR held under backpressure");
            if (m_b_v) check(master_axi.b_valid && master_axi.b_resp === m_b_resp, "master B held under backpressure");
            if (m_r_v) check(master_axi.r_valid && {master_axi.r_data,master_axi.r_resp} === {m_r_data,m_r_resp}, "master R held under backpressure");
            if (d_aw_v) check(direct_axi.aw_valid && direct_axi.aw_addr === d_aw_addr, "slave AW held under backpressure");
            if (d_w_v) check(direct_axi.w_valid && {direct_axi.w_data,direct_axi.w_strb} === {d_w_data,d_w_strb}, "slave W held under backpressure");
            if (d_ar_v) check(direct_axi.ar_valid && direct_axi.ar_addr === d_ar_addr, "slave AR held under backpressure");
            if (d_b_v) check(direct_axi.b_valid && direct_axi.b_resp === d_b_resp, "slave B held under backpressure");
            if (d_r_v) check(direct_axi.r_valid && {direct_axi.r_data,direct_axi.r_resp} === {d_r_data,d_r_resp}, "slave R held under backpressure");
            m_aw_v = master_axi.aw_valid && !master_axi.aw_ready; m_aw_addr = master_axi.aw_addr;
            m_w_v = master_axi.w_valid && !master_axi.w_ready; m_w_data = master_axi.w_data; m_w_strb = master_axi.w_strb;
            m_ar_v = master_axi.ar_valid && !master_axi.ar_ready; m_ar_addr = master_axi.ar_addr;
            m_b_v = master_axi.b_valid && !master_axi.b_ready; m_b_resp = master_axi.b_resp;
            m_r_v = master_axi.r_valid && !master_axi.r_ready; m_r_data = master_axi.r_data; m_r_resp = master_axi.r_resp;
            d_aw_v = direct_axi.aw_valid && !direct_axi.aw_ready; d_aw_addr = direct_axi.aw_addr;
            d_w_v = direct_axi.w_valid && !direct_axi.w_ready; d_w_data = direct_axi.w_data; d_w_strb = direct_axi.w_strb;
            d_ar_v = direct_axi.ar_valid && !direct_axi.ar_ready; d_ar_addr = direct_axi.ar_addr;
            d_b_v = direct_axi.b_valid && !direct_axi.b_ready; d_b_resp = direct_axi.b_resp;
            d_r_v = direct_axi.r_valid && !direct_axi.r_ready; d_r_data = direct_axi.r_data; d_r_resp = direct_axi.r_resp;
        end
    end

    initial begin
        $dumpfile("tb/axi_uart_boundary_tb.vcd");
        $dumpvars(0, axi_uart_boundary_tb);
        cpu_req = 1'b0; cpu_we = 1'b0; cpu_addr = '0; cpu_wdata = '0; cpu_wstrb = '0;
        direct_idle();
        repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;
        repeat (2) @(posedge clk);

        master_write(32'h0001_0000, 32'h00000041, 4'b0001, 2'b00);
        master_write(32'h0001_0004, 32'h00000042, 4'b1111, 2'b10);
        master_read_error(32'h0001_0008);

        direct_write_aw_first(32'h0001_0000, 32'h00000043, 4'b0001, 2'b00);
        direct_write_aw_first(32'h0001_0004, 32'h00000044, 4'b1111, 2'b10);
        direct_write_w_first();
        direct_fifo_full_backpressure();
        direct_read_invalid_and_valid();

        wait(master_cases_done);
        @(negedge clk);
        if (fails + u_master_cases.fails == 0)
            $display("PASS: AXI-Lite UART boundary test (%0d checks)", checks + u_master_cases.checks);
        else $fatal(1, "FAIL: %0d checks failed", fails + u_master_cases.fails);
        $finish;
    end
endmodule
