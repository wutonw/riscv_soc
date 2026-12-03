`timescale 1ns/1ps
module square_anim_top_tb;
    reg clk = 0;
    reg raw_rst_n = 1;
    wire led, tx;
    integer cycles = 0;
    integer bit_index;
    integer rows = 0;
    integer frames = 0;
    integer hash_count = 0;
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
        if (cycles > 4000000) $fatal(1, "Square timeout pc=%08x rows=%0d", dut.pc, rows);
        if (dut.cpu_rst_n) begin
            if (!dut.clk_locked) $fatal(1, "CPU released before PLL lock");
            if (last_cpu_edge != 0 &&
                (($realtime - last_cpu_edge) < 9.99 || ($realtime - last_cpu_edge) > 10.01))
                $fatal(1, "CPU clock period is not 10ns");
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
                if (tx !== 0 && tx !== 1) $fatal(1, "unknown UART data bit");
                received[bit_index] = tx;
            end
            #BIT_NS;
            if (tx !== 1) $fatal(1, "UART framing error");
            if (received == 10) begin
                if (line == "SQUARE FRAME 0") begin
                    frames = frames + 1;
                    $display("UART: %s", line);
                end else if (line == "SQUARE END 0") begin
                    $display("UART: %s rows=%0d", line, rows);
                    if (frames != 1 || rows != `TB_HEIGHT || hash_count < 10) $fatal(1, "incomplete Square frame");
                    $display("PASS: Square frame, UART and LED at 100MHz");
                    $finish;
                end else if (frames == 1 && line.len() == `TB_WIDTH) begin
                    rows = rows + 1;
                    for (integer j = 0; j < line.len(); j = j + 1)
                        if (line[j] == 35) hash_count = hash_count + 1;
                    $display("ROW[%0d]: %s", rows, line);
                end else if (line.len() != 0) begin
                    $display("UART: %s", line);
                end
                line = "";
            end else if (received != 13) line = {line, received};
        end
    end
    initial begin
        force dut.rst_n = 0;
        repeat (8) @(posedge clk);
        @(negedge clk);
        force dut.rst_n = 1;
    end
endmodule

