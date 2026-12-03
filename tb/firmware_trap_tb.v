`timescale 1ns/1ps

/* Firmware-driven directed Trap stress test.
 * The C program records every mcause and mepc, then writes PASS/FAIL at the
 * reserved RAM signature address.  This bench models the synchronous pROM
 * timing used by the board-level design. */
module firmware_trap_tb;
    localparam integer ROM_WORDS = 8192;
    localparam integer RAM_WORDS = 8192;
    localparam integer SIGNATURE_INDEX = 32'h00007ff8 >> 2;
    localparam integer GUARD_INDEX = 32'h00001000 >> 2;
    localparam integer MAX_CYCLES = 200000;
    localparam [31:0] PASS_SIGNATURE = 32'h600dcafe;
    localparam [31:0] FAIL_SIGNATURE = 32'hdead0001;
    localparam [31:0] GUARD_VALUE = 32'h13579bdf;

    reg clk;
    reg rst_n;
    reg [31:0] instruction_rom [0:ROM_WORDS-1];
    reg [31:0] inst;
    wire [31:0] pc;
    wire [31:0] inst_addr;
    wire prom_ce;
    integer i;
    integer cycles;
    integer observed_traps;
    integer observed_mrets;
    integer monitor_errors;

    cpu_core dut(
        .clk(clk), .rst_n(rst_n), .pc(pc), .inst(inst),
        .inst_addr(inst_addr), .prom_ce(prom_ce),
        .axi_stall(1'b0), .axi_error(1'b0), .cpu_rdata(32'b0)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    /* One-cycle synchronous instruction-ROM model. */
    always @(posedge clk) begin
        if (!rst_n)
            inst <= 32'b0;
        else if (prom_ce)
            inst <= instruction_rom[inst_addr[14:2]];
    end

    /* Keep an audit trail for the guard word.  This is intentionally in the
       bench only: it helps distinguish a real stray store from a sampling
       race at the cycle in which the signature is written. */
    always @(posedge clk) begin
        if (rst_n && dut.mem_ram_s_we != 4'b0 &&
            dut.u_mmio_decode.u_ram.wr_index == GUARD_INDEX)
            $display("GUARD_WRITE cycle=%0d we=%b data=%08x addr=%08x",
                     cycles, dut.mem_ram_s_we, dut.mem_ram_w_data,
                     dut.ex_mem_alu_result);
    end

    always @(posedge clk) begin
        if (rst_n && dut.csr_we && dut.id_csr_addr == 12'h300)
            $display("MSTATUS_WRITE cycle=%0d data=%08x", cycles,
                     dut.id_csr_w_data);
        if (rst_n && dut.mret_fire)
            $display("MSTATUS_MRET cycle=%0d value_before=%08x", cycles,
                     dut.u_csr_file.mstatus);
    end

    initial begin
        for (i = 0; i < ROM_WORDS; i = i + 1)
            instruction_rom[i] = 32'h00000013;
        for (i = 0; i < RAM_WORDS; i = i + 1)
            dut.u_mmio_decode.u_ram.ram[i] = 32'b0;

        $readmemh("firmware/build/firmware.hex", instruction_rom);

        rst_n = 1'b0;
        cycles = 0;
        observed_traps = 0;
        observed_mrets = 0;
        monitor_errors = 0;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        while (cycles < MAX_CYCLES &&
               dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX] !== PASS_SIGNATURE &&
               dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX] !== FAIL_SIGNATURE) begin
            @(posedge clk);
            #1;
            cycles = cycles + 1;

            if (dut.id_trap_enter) begin
                $display("TRAP cycle=%0d pc=%08x cause=%0d epc=%08x",
                         cycles, dut.pc, dut.trap_cause, dut.trap_pc);
                case (observed_traps)
                    0, 6:  if (dut.trap_cause !== 32'd11) monitor_errors = monitor_errors + 1;
                    1, 7:  if (dut.trap_cause !== 32'd3)  monitor_errors = monitor_errors + 1;
                    2, 8:  if (dut.trap_cause !== 32'd2)  monitor_errors = monitor_errors + 1;
                    3, 9:  if (dut.trap_cause !== 32'd4)  monitor_errors = monitor_errors + 1;
                    4, 10: if (dut.trap_cause !== 32'd6)  monitor_errors = monitor_errors + 1;
                    5, 11: if (dut.trap_cause !== 32'd0)  monitor_errors = monitor_errors + 1;
                    default: monitor_errors = monitor_errors + 1;
                endcase
                observed_traps = observed_traps + 1;
            end
            if (dut.mret_fire) begin
                $display("MRET  cycle=%0d pc=%08x mepc=%08x",
                         cycles, dut.pc, dut.id_mepc_out);
                observed_mrets = observed_mrets + 1;
            end
        end

        /* Let any same-edge nonblocking RAM update settle before inspecting
           the guard.  The signature and guard are both ordinary synchronous
           RAM writes. */
        repeat (3) @(posedge clk);
        #1;

        if (dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX] === PASS_SIGNATURE &&
            dut.u_mmio_decode.u_ram.ram[GUARD_INDEX] === GUARD_VALUE &&
            dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX+1] === 32'd12 &&
            observed_traps == 12 && observed_mrets == 12 &&
            monitor_errors == 0) begin
            $display("PASS: all 12 firmware Trap tests passed");
            $display("      signature=%08x count=%0d traps=%0d mrets=%0d cycles=%0d",
                     dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX],
                     dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX+1], observed_traps,
                     observed_mrets, cycles);
        end else if (dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX] === FAIL_SIGNATURE) begin
            $display("FAIL: firmware Trap stress, fail_code=%08x cycles=%0d guard=%08x mstatus=%08x traps=%0d mrets=%0d monitor_errors=%0d",
                     dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX+1], cycles,
                     dut.u_mmio_decode.u_ram.ram[GUARD_INDEX], dut.u_csr_file.mstatus,
                     observed_traps,
                     observed_mrets, monitor_errors);
        end else begin
            $display("TIMEOUT: signature=%08x detail=%08x pc=%08x cycles=%0d guard=%08x mstatus=%08x traps=%0d mrets=%0d",
                     dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX],
                     dut.u_mmio_decode.u_ram.ram[SIGNATURE_INDEX+1], pc, cycles,
                     dut.u_mmio_decode.u_ram.ram[GUARD_INDEX], dut.u_csr_file.mstatus,
                     observed_traps,
                     observed_mrets, monitor_errors);
        end
        $finish;
    end

    initial begin
        $dumpfile("tb/firmware_trap_tb.vcd");
        $dumpvars(0, firmware_trap_tb);
    end
endmodule
