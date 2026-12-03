`timescale 1ns/1ps

// Directed forwarding test for the current pipelined cpu_core.
//
// The testbench deliberately initializes x1/x2 and the address registers so
// that every following dependency is caused by the instruction under test,
// rather than by a setup sequence.  Results are written to RAM[0x100..0x114]
// and checked together at the end.
module forwarding_tb;
    localparam integer ROM_WORDS = 256;
    localparam integer SIG_BASE  = 32'h0000_0100;
    localparam integer SIG_INDEX = SIG_BASE >> 2;
    localparam integer DATA_BASE = 32'h0000_0200;
    localparam integer DATA_INDEX = DATA_BASE >> 2;
    localparam integer MAX_CYCLES = 120;

    reg clk;
    reg rst_n;
    reg [31:0] instruction_rom [0:ROM_WORDS-1];
    wire [31:0] pc;
    wire [31:0] inst_addr;
    wire [31:0] inst;
    wire prom_ce;

    integer i;
    integer cycle_count;
    integer fail_count;

    // The RTL core consumes a byte address.  This ROM is intentionally
    // combinational, matching the pre-pROM core-level test setup.
    assign inst = instruction_rom[inst_addr[9:2]];

    cpu_core dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .pc       (pc),
        .inst     (inst),
        .inst_addr(inst_addr),
        .prom_ce  (prom_ce),
        .axi_stall(1'b0),
        .axi_error(1'b0),
        .cpu_rdata(32'b0)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // RV32I encoders used by the directed program.
    function [31:0] enc_r;
        input [6:0] funct7;
        input [4:0] rs2;
        input [4:0] rs1;
        input [2:0] funct3;
        input [4:0] rd;
        begin
            enc_r = {funct7, rs2, rs1, funct3, rd, 7'b0110011};
        end
    endfunction

    function [31:0] enc_i;
        input [11:0] imm;
        input [4:0] rs1;
        input [2:0] funct3;
        input [4:0] rd;
        begin
            enc_i = {imm, rs1, funct3, rd, 7'b0010011};
        end
    endfunction

    function [31:0] enc_load;
        input [11:0] imm;
        input [4:0] rs1;
        input [2:0] funct3;
        input [4:0] rd;
        begin
            enc_load = {imm, rs1, funct3, rd, 7'b0000011};
        end
    endfunction

    function [31:0] enc_s;
        input [11:0] imm;
        input [4:0] rs2;
        input [4:0] rs1;
        input [2:0] funct3;
        begin
            enc_s = {imm[11:5], rs2, rs1, funct3, imm[4:0], 7'b0100011};
        end
    endfunction

    task check_word;
        input integer index;
        input [31:0] expected;
        input [127:0] name;
        begin
            if (dut.u_mmio_decode.u_ram.ram[index] === expected) begin
                $display("OK   %-16s RAM[%0d]=%08x", name, index, dut.u_mmio_decode.u_ram.ram[index]);
            end else begin
                $display("FAIL %-16s RAM[%0d]=%08x expected=%08x",
                         name, index, dut.u_mmio_decode.u_ram.ram[index], expected);
                fail_count = fail_count + 1;
            end
        end
    endtask

    initial begin
        // Fill unused ROM with ADDI x0,x0,0 (NOP).
        for (i = 0; i < ROM_WORDS; i = i + 1)
            instruction_rom[i] = enc_i(12'b0, 5'd0, 3'b000, 5'd0);

        // -----------------------------------------------------------------
        // 1) Four consecutive R-type dependencies:
        //    x3=12, x4=17, x5=29, x9=36; then store x9.
        // -----------------------------------------------------------------
        instruction_rom[0] = enc_r(7'b0,       5'd2, 5'd1, 3'b000, 5'd3); // add x3,x1,x2
        instruction_rom[1] = enc_r(7'b0,       5'd2, 5'd3, 3'b000, 5'd4); // add x4,x3,x2
        instruction_rom[2] = enc_r(7'b0,       5'd3, 5'd4, 3'b000, 5'd5); // add x5,x4,x3
        instruction_rom[3] = enc_r(7'b0,       5'd1, 5'd5, 3'b000, 5'd9); // add x9,x5,x1
        instruction_rom[4] = enc_s(12'd0,       5'd9, 5'd6, 3'b010);       // sw x9,0(x6)

        // -----------------------------------------------------------------
        // 2) lw -> add -> add -> sw.  The last add uses the load's value
        //    transitively through x11/x12.
        // -----------------------------------------------------------------
        instruction_rom[5] = enc_load(12'd0,    5'd7, 3'b010, 5'd10);      // lw x10,0(x7)
        instruction_rom[6] = enc_r(7'b0,       5'd1, 5'd10, 3'b000, 5'd11); // add x11,x10,x1
        instruction_rom[7] = enc_r(7'b0,       5'd2, 5'd11, 3'b000, 5'd12); // add x12,x11,x2
        instruction_rom[8] = enc_s(12'd4,      5'd12, 5'd6, 3'b010);       // sw x12,4(x6)

        // -----------------------------------------------------------------
        // 3) Two loads from the same address followed immediately by use.
        // -----------------------------------------------------------------
        instruction_rom[9]  = enc_load(12'd4,  5'd7, 3'b010, 5'd13);       // lw x13,4(x7)
        instruction_rom[10] = enc_load(12'd4,  5'd7, 3'b010, 5'd14);       // lw x14,4(x7)
        instruction_rom[11] = enc_r(7'b0,      5'd2, 5'd14, 3'b000, 5'd15); // add x15,x14,x2
        instruction_rom[12] = enc_s(12'd8,     5'd15, 5'd6, 3'b010);       // sw x15,8(x6)

        // -----------------------------------------------------------------
        // 4) Explicit requested pattern: add x5,x1,x2; sw x5,16(x6).
        // -----------------------------------------------------------------
        instruction_rom[13] = enc_r(7'b0,      5'd2, 5'd1, 3'b000, 5'd5);  // add x5,x1,x2
        instruction_rom[14] = enc_s(12'd16,    5'd5, 5'd6, 3'b010);       // sw x5,16(x6)

        // -----------------------------------------------------------------
        // 5) Longer repeated-load dependency, to catch a stale load value.
        // -----------------------------------------------------------------
        instruction_rom[15] = enc_load(12'd8,  5'd7, 3'b010, 5'd18);      // lw x18,8(x7)
        instruction_rom[16] = enc_load(12'd8,  5'd7, 3'b010, 5'd19);      // lw x19,8(x7)
        instruction_rom[17] = enc_r(7'b0,      5'd1, 5'd19, 3'b000, 5'd20); // add x20,x19,x1
        instruction_rom[18] = enc_s(12'd20,    5'd20, 5'd6, 3'b010);      // sw x20,20(x6)

        // The current core's IF/ID valid starts one cycle after reset.  Add a
        // harmless warm-up NOP so instruction 0 is not the first invalid
        // payload; all dependency checks then begin on a valid pipeline item.
        for (i = 19; i > 0; i = i - 1)
            instruction_rom[i] = instruction_rom[i-1];
        instruction_rom[0] = enc_i(12'b0, 5'd0, 3'b000, 5'd0);

        // Reset the core and clear the signature/data areas.
        rst_n = 1'b0;
        fail_count = 0;
        cycle_count = 0;
        for (i = 0; i < 8192; i = i + 1)
            dut.u_mmio_decode.u_ram.ram[i] = 32'b0;
        dut.u_mmio_decode.u_ram.ram[DATA_INDEX + 0] = 32'd10;
        dut.u_mmio_decode.u_ram.ram[DATA_INDEX + 1] = 32'd3;
        dut.u_mmio_decode.u_ram.ram[DATA_INDEX + 2] = 32'd4;

        repeat (4) @(posedge clk);

        // Release reset and initialize architectural inputs on the falling
        // edge.  Doing this on a rising edge would race the DUT's posedge
        // pipeline/register-file logic and could make instruction 0 observe
        // the reset value zero instead of the values below.
        @(negedge clk);
        rst_n = 1'b1;
        // Independent setup values: x1=7, x2=5, x6=0x100, x7=0x200.
        // The tested instruction stream must forward all subsequent results.
        dut.u_regfile.rf[1] = 32'd7;
        dut.u_regfile.rf[2] = 32'd5;
        dut.u_regfile.rf[6] = SIG_BASE;
        dut.u_regfile.rf[7] = DATA_BASE;

        while (cycle_count < MAX_CYCLES) begin
            @(posedge clk);
            #1;
            cycle_count = cycle_count + 1;
        end

        $display("--- forwarding signature check (%0d cycles) ---", cycle_count);
        check_word(SIG_INDEX + 0, 32'd36,  "r_chain");
        check_word(SIG_INDEX + 1, 32'd22,  "lw_add_chain");
        check_word(SIG_INDEX + 2, 32'd8,   "repeat_lw");
        // The corresponding stores use byte offsets 16 and 20, i.e. words
        // SIG_INDEX+4 and SIG_INDEX+5 (not +3/+4).
        check_word(SIG_INDEX + 4, 32'd12,  "add_then_sw");
        check_word(SIG_INDEX + 5, 32'd11,  "repeat_lw_add");

        if (dut.u_mmio_decode.u_ram.ram[SIG_INDEX + 0] !== 32'd36)
            $display("TRACE r_chain: x3=%08x x4=%08x x5=%08x x9=%08x",
                     dut.u_regfile.rf[3], dut.u_regfile.rf[4],
                     dut.u_regfile.rf[5], dut.u_regfile.rf[9]);

        if (fail_count == 0)
            $display("PASS: all forwarding tests passed");
        else
            $display("FAIL: %0d forwarding tests failed", fail_count);
        $finish;
    end

    // Short pipeline trace for the first few cycles; useful when a forwarding
    // failure is caused by instruction/PC alignment rather than the bypass mux.
    always @(posedge clk) begin
        if (rst_n && cycle_count < 24)
            $display("TRACE c=%0d pc=%08x ifv=%b idv=%b idpc=%08x idinst=%08x op1=%08x op2=%08x exres=%08x emv=%b emrd=%0d mwv=%b mwrd=%0d",
                     cycle_count, pc, dut.if_id_valid, dut.id_ex_valid,
                     dut.id_ex_pc, dut.id_ex_inst, dut.op1, dut.op2,
                     dut.ex_alu_result, dut.ex_mem_valid, dut.ex_mem_rd_addr,
                     dut.mem_wb_valid, dut.mem_wb_rd_addr);
    end

    initial begin
        $dumpfile("tb/forwarding_tb.vcd");
        $dumpvars(0, forwarding_tb);
    end
endmodule
