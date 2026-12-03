`timescale 1ns/1ps

// Directed memory/forwarding stress test using a synchronous one-cycle ROM.
// No CSR, trap, or illegal instruction is executed.
module memory_hazard_tb;
    localparam integer ROM_WORDS = 128;
    localparam integer SIG_BASE  = 32'h0000_0100;
    localparam integer SIG_INDEX = SIG_BASE >> 2;
    localparam integer DATA_BASE = 32'h0000_0200;
    localparam integer DATA_INDEX = DATA_BASE >> 2;
    localparam integer MAX_CYCLES = 180;

    reg clk, rst_n;
    reg [31:0] instruction_rom [0:ROM_WORDS-1];
    wire [31:0] pc, inst_addr;
    reg [31:0] inst;
    wire prom_ce;
    integer i, cycle_count, fail_count;

    cpu_core dut(
        .clk(clk), .rst_n(rst_n), .pc(pc), .inst(inst),
        .inst_addr(inst_addr), .prom_ce(prom_ce),
        .axi_stall(1'b0), .axi_error(1'b0), .cpu_rdata(32'b0)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Synchronous pROM model, matching the generated Gowin pROM timing.
    always @(posedge clk) begin
        if (!rst_n)
            inst <= 32'b0;
        else if (prom_ce)
            inst <= instruction_rom[inst_addr[10:2]];
    end

    function [31:0] enc_r;
        input [6:0] f7; input [4:0] rs2, rs1; input [2:0] f3; input [4:0] rd;
        begin enc_r = {f7,rs2,rs1,f3,rd,7'b0110011}; end
    endfunction
    function [31:0] enc_i;
        input [11:0] imm; input [4:0] rs1; input [2:0] f3; input [4:0] rd;
        begin enc_i = {imm,rs1,f3,rd,7'b0010011}; end
    endfunction
    function [31:0] enc_load;
        input [11:0] imm; input [4:0] rs1; input [2:0] f3; input [4:0] rd;
        begin enc_load = {imm,rs1,f3,rd,7'b0000011}; end
    endfunction
    function [31:0] enc_s;
        input [11:0] imm; input [4:0] rs2, rs1; input [2:0] f3;
        begin enc_s = {imm[11:5],rs2,rs1,f3,imm[4:0],7'b0100011}; end
    endfunction
    function [31:0] enc_b;
        input [12:0] imm; input [4:0] rs2, rs1; input [2:0] f3;
        begin enc_b = {imm[12],imm[10:5],rs2,rs1,f3,imm[4:1],imm[11],7'b1100011}; end
    endfunction
    function [31:0] enc_j;
        input [20:0] imm; input [4:0] rd;
        begin enc_j = {imm[20],imm[10:1],imm[11],imm[19:12],rd,7'b1101111}; end
    endfunction
    function [31:0] enc_jalr;
        input [11:0] imm; input [4:0] rs1, rd;
        begin enc_jalr = {imm,rs1,3'b000,rd,7'b1100111}; end
    endfunction

    task check_word;
        input integer idx; input [31:0] expected; input [127:0] name;
        begin
            if (dut.u_mmio_decode.u_ram.ram[idx] === expected)
                $display("OK   %-20s RAM[%0d]=%08x", name, idx, dut.u_mmio_decode.u_ram.ram[idx]);
            else begin
                $display("FAIL %-20s RAM[%0d]=%08x expected=%08x", name, idx,
                         dut.u_mmio_decode.u_ram.ram[idx], expected);
                fail_count = fail_count + 1;
            end
        end
    endtask

    initial begin
        for (i = 0; i < ROM_WORDS; i = i + 1)
            instruction_rom[i] = enc_i(12'd0, 5'd0, 3'b000, 5'd0);

        // x3 = data base, x6 = signature base, and x1/x2/x15 are initialized below.
        // Memory word 0 is built byte/half by byte/half and read back immediately.
        instruction_rom[0]  = enc_i(12'd0,  5'd0,  3'b000, 5'd0);
        instruction_rom[1]  = enc_s(12'd0,  5'd15, 5'd3,  3'b000); // SB 0: DD
        instruction_rom[2]  = enc_load(12'd0,5'd3,  3'b100, 5'd16); // LBU: DD
        instruction_rom[3]  = enc_load(12'd0,5'd3,  3'b000, 5'd17); // LB: FFFFFFDD
        instruction_rom[4]  = enc_s(12'd2,  5'd15, 5'd3,  3'b001); // SH 2: AABB
        instruction_rom[5]  = enc_load(12'd2,5'd3,  3'b101, 5'd18); // LHU: AABB
        instruction_rom[6]  = enc_load(12'd0,5'd3,  3'b010, 5'd19); // LW: AABB00DD

        // Word store and immediate word load.
        instruction_rom[7]  = enc_s(12'd4,  5'd2,  5'd3,  3'b010); // SW 55667788
        instruction_rom[8]  = enc_load(12'd4,5'd3,  3'b010, 5'd20); // LW 55667788

        // Same-word different-lane accesses (conservative word hazard may stall,
        // but values must remain correct).
        instruction_rom[9]  = enc_s(12'd1,  5'd1,  5'd3,  3'b000); // lane 1 = 44
        instruction_rom[10] = enc_load(12'd3,5'd3,  3'b100, 5'd21); // lane 3 = AA
        instruction_rom[11] = enc_load(12'd1,5'd3,  3'b100, 5'd22); // lane 1 = 44
        instruction_rom[12] = enc_s(12'd2,  5'd1,  5'd3,  3'b000); // lane 2 = 44
        instruction_rom[13] = enc_load(12'd2,5'd3,  3'b101, 5'd23); // H[2] = AA44

        // Store source forwarding and a load-use ALU chain.
        instruction_rom[14] = enc_i(12'h07f,5'd0,  3'b000, 5'd24); // 7f
        instruction_rom[15] = enc_s(12'd8,  5'd24, 5'd3,  3'b000); // SB 8
        instruction_rom[16] = enc_load(12'd8,5'd3,  3'b100, 5'd25); // 7f
        instruction_rom[17] = enc_i(12'd1,  5'd25, 3'b000, 5'd26); // 80
        instruction_rom[18] = enc_s(12'd12, 5'd26, 5'd3,  3'b010); // SW 80
        instruction_rom[19] = enc_load(12'd12,5'd3,  3'b010, 5'd27); // 80
        instruction_rom[20] = enc_r(7'd0, 5'd27, 5'd25, 3'b000, 5'd28); // ff
        instruction_rom[21] = enc_r(7'b0100000,5'd25,5'd28,3'b000,5'd29); // 80
        instruction_rom[22] = enc_r(7'd0, 5'd27, 5'd28, 3'b111, 5'd30); // 80
        instruction_rom[23] = enc_r(7'd0, 5'd25,5'd28,3'b110, 5'd31); // ff

        // Signature stores.
        instruction_rom[24] = enc_s(12'd0,  5'd16, 5'd6, 3'b010);
        instruction_rom[25] = enc_s(12'd4,  5'd17, 5'd6, 3'b010);
        instruction_rom[26] = enc_s(12'd8,  5'd18, 5'd6, 3'b010);
        instruction_rom[27] = enc_s(12'd12, 5'd19, 5'd6, 3'b010);
        instruction_rom[28] = enc_s(12'd16, 5'd20, 5'd6, 3'b010);
        instruction_rom[29] = enc_s(12'd20, 5'd21, 5'd6, 3'b010);
        instruction_rom[30] = enc_s(12'd24, 5'd22, 5'd6, 3'b010);
        instruction_rom[31] = enc_s(12'd28, 5'd23, 5'd6, 3'b010);
        instruction_rom[32] = enc_s(12'd32, 5'd25, 5'd6, 3'b010);
        instruction_rom[33] = enc_s(12'd36, 5'd26, 5'd6, 3'b010);
        instruction_rom[34] = enc_s(12'd40, 5'd27, 5'd6, 3'b010);
        instruction_rom[35] = enc_s(12'd44, 5'd28, 5'd6, 3'b010);
        instruction_rom[36] = enc_s(12'd48, 5'd29, 5'd6, 3'b010);
        instruction_rom[37] = enc_s(12'd52, 5'd30, 5'd6, 3'b010);
        instruction_rom[38] = enc_s(12'd56, 5'd31, 5'd6, 3'b010);

        // Branch flush: index 40 must be skipped, index 41 executes.
        instruction_rom[39] = enc_b(13'd8, 5'd27, 5'd26, 3'b000); // beq 80,80
        instruction_rom[40] = enc_s(12'd60, 5'd0, 5'd6, 3'b010);  // wrong path
        instruction_rom[41] = enc_i(12'h055,5'd0,3'b000,5'd10);
        instruction_rom[42] = enc_s(12'd60, 5'd10,5'd6,3'b010);

        // JAL flush/link.
        instruction_rom[43] = enc_j(21'd8, 5'd11);                 // target 45
        instruction_rom[44] = enc_s(12'd64, 5'd0, 5'd6, 3'b010);  // wrong path
        instruction_rom[45] = enc_i(12'h066,5'd0, 3'b000, 5'd12);
        instruction_rom[46] = enc_s(12'd64,5'd12, 5'd6, 3'b010);
        instruction_rom[47] = enc_s(12'd72,5'd11, 5'd6, 3'b010); // JAL link

        // JALR flush/link. Target index 51 (byte address 204).
        instruction_rom[48] = enc_i(12'd204,5'd0,3'b000,5'd13);
        instruction_rom[49] = enc_jalr(12'd0,5'd13,5'd14);
        instruction_rom[50] = enc_s(12'd76,5'd0,5'd6,3'b010);    // wrong path
        instruction_rom[51] = enc_i(12'h077,5'd0,3'b000,5'd9);
        instruction_rom[52] = enc_s(12'd68,5'd9,5'd6,3'b010);
        instruction_rom[53] = enc_s(12'd76,5'd14,5'd6,3'b010);   // JALR link
        instruction_rom[54] = enc_j(21'd0,5'd0);                  // terminal loop

        rst_n = 1'b0;
        fail_count = 0;
        cycle_count = 0;
        for (i = 0; i < 8192; i = i + 1)
            dut.u_mmio_decode.u_ram.ram[i] = 32'b0;

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        dut.u_regfile.rf[1]  = 32'h11223344;
        dut.u_regfile.rf[2]  = 32'h55667788;
        dut.u_regfile.rf[3]  = DATA_BASE;
        dut.u_regfile.rf[6]  = SIG_BASE;
        dut.u_regfile.rf[15] = 32'haabbccdd;

        while (cycle_count < MAX_CYCLES) begin
            @(posedge clk);
            #1 cycle_count = cycle_count + 1;
        end

        $display("--- memory/forwarding/hazard stress (%0d cycles) ---", cycle_count);
        check_word(SIG_INDEX+0,  32'h000000dd, "lbu_after_sb");
        check_word(SIG_INDEX+1,  32'hffffffdd, "lb_after_sb");
        check_word(SIG_INDEX+2,  32'h0000ccdd, "lhu_after_sh");
        check_word(SIG_INDEX+3,  32'hccdd00dd, "lw_after_sh");
        check_word(SIG_INDEX+4,  32'h55667788, "lw_after_sw");
        check_word(SIG_INDEX+5, 32'h000000cc, "other_lane");
        check_word(SIG_INDEX+6,  32'h00000044, "byte_lane");
        check_word(SIG_INDEX+7, 32'h0000cc44, "half_overlap");
        check_word(SIG_INDEX+8,  32'h0000007f, "store_fwd_byte");
        check_word(SIG_INDEX+9,  32'h00000080, "load_use_add");
        check_word(SIG_INDEX+10, 32'h00000080, "load_word");
        check_word(SIG_INDEX+11, 32'h000000ff, "add_chain");
        check_word(SIG_INDEX+12, 32'h00000080, "sub_chain");
        check_word(SIG_INDEX+13, 32'h00000080, "and_chain");
        check_word(SIG_INDEX+14, 32'h000000ff, "or_chain");
        check_word(SIG_INDEX+15, 32'h00000055, "branch_target");
        check_word(SIG_INDEX+16, 32'h00000066, "jal_target");
        check_word(SIG_INDEX+17, 32'h00000077, "jalr_target");
        check_word(SIG_INDEX+18, 32'h000000b0, "jal_link");
        check_word(SIG_INDEX+19, 32'h000000c8, "jalr_link");

        // The architectural RAM values also verify byte-lane merging.
        check_word(DATA_INDEX+0, 32'hcc4444dd, "merged_word0");
        check_word(DATA_INDEX+1, 32'h55667788, "word1");
        check_word(DATA_INDEX+2, 32'h0000007f, "word2");
        check_word(DATA_INDEX+3, 32'h00000080, "word3");

        if (fail_count == 0)
            $display("PASS: memory/forwarding/hazard stress passed");
        else
            $display("FAIL: %0d memory stress checks failed", fail_count);
        $finish;
    end

    initial begin
        $dumpfile("tb/memory_hazard_tb.vcd");
        $dumpvars(0, memory_hazard_tb);
    end
endmodule
