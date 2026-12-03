`timescale 1ns/1ps
module pi_stream_top_tb;
    reg clk = 0;
    reg raw_rst_n = 1;
    wire led, tx;
    integer cycles = 0;
    integer bit_index;
    integer reports = 0;
    reg [7:0] received;
    string line = "";
    localparam integer BIT_NS = (1000000000 + `TB_UART_BAUD / 2) / `TB_UART_BAUD;
    realtime last_cpu_edge = 0;
    top #(.ROM_FILE(`TB_ROM_FILE), .FAIL_PC(`TB_FAIL_PC)) dut (
        .clk(clk), .raw_rst_n(raw_rst_n), .led(led), .tx(tx)
    );
    defparam dut.u_cpu_core.u_mmio_decode.u_uart_top.u_uart_tx.BAUD_RATE = `TB_UART_BAUD;
    always #10 clk = ~clk;
    always @(posedge dut.cpu_clk) begin
        cycles = cycles + 1;
        if (cycles > 3500000) $fatal(1, "TIMEOUT pc=%08x", dut.pc);
        if (dut.cpu_rst_n) begin
            if (!dut.clk_locked) $fatal(1, "CPU released before PLL lock");
            if (last_cpu_edge != 0 &&
                (($realtime - last_cpu_edge) < 9.99 || ($realtime - last_cpu_edge) > 10.01))
                $fatal(1, "CPU clock period is not 10 ns");
            last_cpu_edge = $realtime;
            if (led !== 0) $fatal(1, "failure LED lit at pc=%08x", dut.pc);
        end else last_cpu_edge = 0;
    end
    initial begin
        wait (dut.cpu_rst_n === 1'b1);
        forever begin
            @(negedge tx);
            #(BIT_NS / 2);
            if (tx !== 0) $fatal(1, "false UART start bit");
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                #BIT_NS;
                received[bit_index] = tx;
            end
            #BIT_NS;
            if (tx !== 1) $fatal(1, "UART framing error");
            if (received == 10) begin
                $display("UART: %s", line);
                if (line.substr(0, 14) == "window_samples=") reports = reports + 1;
                line = "";
            end else if (received != 13) line = {line, received};
        end
    end
    initial begin
        force dut.rst_n = 0;
        repeat (8) @(posedge clk);
        @(negedge clk);
        force dut.rst_n = 1;
        wait (reports >= 2);
        if (dut.u_cpu_core.u_mmio_decode.u_ram.ram[32'h7ff8 >> 2] !== 0)
            $fatal(1, "firmware trap signature set");
        $display("PASS: pi stream produced two UART reports at 100 MHz; LED dark");
        $finish;
    end
endmodule
