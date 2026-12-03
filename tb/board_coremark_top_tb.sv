`timescale 1ns/1ps
// Configuration macros are supplied by run_board_coremark.py's generated wrapper.
module board_coremark_top_tb;
    reg clk = 0;
    reg raw_rst_n = 1;
    wire led, tx;
    integer cycles = 0;
    integer bit_index;
    reg [7:0] received;
    reg [31:0] signature;
    string transcript = "";
    string line = "";
    bit done = 0;
    bit injecting = 0;
    bit injected = 0;
    localparam integer BIT_NS = (1000000000 + `TB_UART_BAUD / 2) / `TB_UART_BAUD;
    realtime last_cpu_edge = 0;
    top #(.ROM_FILE(`TB_ROM_FILE), .FAIL_PC(`TB_FAIL_PC),
          .TRAP_FAIL_PC(`TB_TRAP_PC)) dut(
        .clk(clk), .raw_rst_n(raw_rst_n), .led(led), .tx(tx)
    );
    // Short tests speed up only console traffic; CPU/PLL and benchmark stay 100MHz.
    // The production RTL parameter remains 115200 baud.
    defparam dut.u_cpu_core.u_mmio_decode.u_uart_top.u_uart_tx.BAUD_RATE = `TB_UART_BAUD;
    always #10 clk = ~clk; // 50MHz oscillator; the actual PLL produces 100MHz.

    // The CPU must stay reset until lock, then run with a 10ns clock period.
    always @(posedge dut.cpu_clk) begin
        if (dut.cpu_rst_n) begin
            if (!dut.clk_locked) $fatal(1, "CPU released before PLL lock");
            if (last_cpu_edge != 0 &&
                (($realtime - last_cpu_edge) < 9.99 || ($realtime - last_cpu_edge) > 10.01))
                $fatal(1, "CPU clock is not 100MHz: period=%0f ns", $realtime - last_cpu_edge);
            last_cpu_edge = $realtime;
        end else last_cpu_edge = 0;
    end

    function automatic bit contains(input string haystack, input string needle);
        integer i;
        contains = 0;
        for (i = 0; i + needle.len() <= haystack.len(); i = i + 1)
            if (haystack.substr(i, i + needle.len() - 1) == needle)
                contains = 1;
    endfunction

    // Decode the physical UART output, not just MMIO stores.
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
            if (received != 13) begin
                if (received == 10) begin
                    $display("UART: %s", line);
                    transcript = {transcript, line, "\n"};
                    if (contains(line, "TRAP") || contains(line, "FAIL")) begin
                        if (!injecting) $fatal(1, "firmware reported failure");
                        done = 1;
                    end
                    if (contains(line, "SMOKE CRC PASS")) done = 1;
                    line = "";
                end else line = {line, received};
            end
        end
    end

    always @(posedge dut.cpu_clk) begin
        cycles = cycles + 1;
        if (cycles > 12000000) $fatal(1, "TIMEOUT pc=%08x", dut.pc);
        if (cycles % 1000000 == 0) $display("PROGRESS cycle=%0d pc=%08x", cycles, dut.pc);
    end

    initial begin
        injecting = $test$plusargs("inject");
        force dut.rst_n = 0;
        repeat (8) @(posedge clk);
        @(negedge clk);
        force dut.rst_n = 1;
        if (injecting) begin
            // Modify one instruction, preserving the rest of the workload.
            dut.u_instruction_rom.words[`TB_ALU_CORRUPT_PC >> 2] = 32'h00100393; // li t2,1
            injected = 1;
        end
        wait (dut.cpu_rst_n === 1'b1);
        if (!dut.clk_locked) $fatal(1, "PLL not locked at reset release");
        $display("PASS: PLL locked, CPU reset released at 100MHz");
        wait (done);
        repeat (1000) @(posedge clk);
        signature = dut.u_cpu_core.u_mmio_decode.u_ram.ram[32'h7ff8 >> 2];
        if (injecting) begin
            if (signature !== 32'hdead0001 || led !== 1)
                $fatal(1, "error signature / LED missing: signature=%08x led=%b", signature, led);
            $display("PASS: board CoreMark injected error reached UART, signature and LED");
        end else begin
            if (!contains(transcript, "Clock Hz: 100000000") ||
                !contains(transcript, "SELFTEST PASS") || !contains(transcript, "SMOKE CRC PASS") ||
                !contains(transcript, "CoreMark/MHz") || !contains(transcript, "0xe9f5") ||
                !contains(transcript, "0xe714") || !contains(transcript, "0x1fd7") ||
                !contains(transcript, "0x8e3a"))
                $fatal(1, "missing self-test, score or official CRC output");
            if (signature !== 32'h51c0cafe || led !== 0)
                $fatal(1, "pass signature / LED wrong: signature=%08x led=%b", signature, led);
            $display("PASS: board CoreMark top self-test, CRC, UART, score and LED");
        end
        $finish;
    end
endmodule
