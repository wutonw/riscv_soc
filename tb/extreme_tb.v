`timescale 1ns/1ps

// Broad RV32I + CSR forwarding stress.  No trap instruction is executed.
module extreme_tb;
    localparam integer ROM_WORDS = 512;
    localparam integer SIG_BASE  = 32'h0000_0100;
    localparam integer SIG_INDEX = SIG_BASE >> 2;
    localparam integer DATA_BASE = 32'h0000_0200;
    localparam integer DATA_INDEX = DATA_BASE >> 2;
    localparam integer MAX_CYCLES = 180;

    reg clk, rst_n;
    reg [31:0] instruction_rom [0:ROM_WORDS-1];
    wire [31:0] pc, inst_addr;
    // Model the generated Gowin pROM: synchronous read, active-high reset
    // equivalent to !rst_n.  The ROM output is registered, so the CPU sees
    // the instruction for the address presented on the preceding clock edge.
    reg [31:0] inst;
    wire prom_ce;
    integer i, cycle_count, fail_count;

    cpu_core dut(.clk(clk),.rst_n(rst_n),.pc(pc),.inst(inst),
                 .inst_addr(inst_addr),.prom_ce(prom_ce),
                 .axi_stall(1'b0),.axi_error(1'b0),.cpu_rdata(32'b0));
    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (!rst_n)
            inst <= 32'b0;
        else if (prom_ce)
            inst <= instruction_rom[inst_addr[10:2]];
    end


    function [31:0] enc_r;
        input [6:0] f7; input [4:0] rs2,rs1; input [2:0] f3; input [4:0] rd;
        begin enc_r={f7,rs2,rs1,f3,rd,7'b0110011}; end
    endfunction
    function [31:0] enc_i;
        input [11:0] imm; input [4:0] rs1; input [2:0] f3; input [4:0] rd;
        begin enc_i={imm,rs1,f3,rd,7'b0010011}; end
    endfunction
    function [31:0] enc_load;
        input [11:0] imm; input [4:0] rs1; input [2:0] f3; input [4:0] rd;
        begin enc_load={imm,rs1,f3,rd,7'b0000011}; end
    endfunction
    function [31:0] enc_s;
        input [11:0] imm; input [4:0] rs2,rs1; input [2:0] f3;
        begin enc_s={imm[11:5],rs2,rs1,f3,imm[4:0],7'b0100011}; end
    endfunction
    function [31:0] enc_b;
        input [12:0] imm; input [4:0] rs2,rs1; input [2:0] f3;
        begin enc_b={imm[12],imm[10:5],rs2,rs1,f3,imm[4:1],imm[11],7'b1100011}; end
    endfunction
    function [31:0] enc_j;
        input [20:0] imm; input [4:0] rd;
        begin enc_j={imm[20],imm[10:1],imm[11],imm[19:12],rd,7'b1101111}; end
    endfunction
    function [31:0] enc_jalr;
        input [11:0] imm; input [4:0] rs1,rd;
        begin enc_jalr={imm,rs1,3'b000,rd,7'b1100111}; end
    endfunction
    function [31:0] enc_lui;
        input [19:0] imm; input [4:0] rd;
        begin enc_lui={imm,rd,7'b0110111}; end
    endfunction
    function [31:0] enc_auipc;
        input [19:0] imm; input [4:0] rd;
        begin enc_auipc={imm,rd,7'b0010111}; end
    endfunction
    function [31:0] enc_csr;
        input [11:0] csr; input [4:0] rs1z; input [2:0] f3; input [4:0] rd;
        begin enc_csr={csr,rs1z,f3,rd,7'b1110011}; end
    endfunction

    task check_word;
        input integer idx; input [31:0] expected; input [127:0] name;
        begin
            if (dut.u_mmio_decode.u_ram.ram[idx] === expected)
                $display("OK   %-22s RAM[%0d]=%08x",name,idx,dut.u_mmio_decode.u_ram.ram[idx]);
            else begin
                $display("FAIL %-22s RAM[%0d]=%08x expected=%08x",name,idx,
                         dut.u_mmio_decode.u_ram.ram[idx],expected);
                fail_count=fail_count+1;
            end
        end
    endtask

    initial begin
        for(i=0;i<ROM_WORDS;i=i+1) instruction_rom[i]=enc_i(12'd0,5'd0,3'b000,5'd0);

        // Setup addresses and operands.
        instruction_rom[0]=enc_i(12'd0,   5'd0,3'b000,5'd0);
        instruction_rom[1]=enc_i(12'h100, 5'd0,3'b000,5'd6);  // signature
        instruction_rom[2]=enc_i(12'h200, 5'd0,3'b000,5'd7);  // data
        instruction_rom[3]=enc_i(12'd15,  5'd0,3'b000,5'd1);
        instruction_rom[4]=enc_i(12'd3,   5'd0,3'b000,5'd2);
        instruction_rom[5]=enc_i(12'd1,   5'd0,3'b000,5'd4);
        instruction_rom[6]=enc_i(12'hff0, 5'd0,3'b000,5'd3);  // -16

        // R-type ALU, with consecutive dependencies.
        instruction_rom[7] =enc_r(7'd0,5'd2,5'd1,3'b000,5'd8); // add 18
        instruction_rom[8] =enc_r(7'b0100000,5'd2,5'd1,3'b000,5'd9); // sub 12
        instruction_rom[9] =enc_r(7'd0,5'd4,5'd2,3'b001,5'd10); // sll 12
        instruction_rom[10]=enc_r(7'd0,5'd1,5'd3,3'b010,5'd11); // slt 1
        instruction_rom[11]=enc_r(7'd0,5'd1,5'd3,3'b011,5'd12); // sltu 0
        instruction_rom[12]=enc_r(7'd0,5'd2,5'd1,3'b100,5'd13); // xor 12
        instruction_rom[13]=enc_r(7'd0,5'd4,5'd1,3'b101,5'd14); // srl 7
        instruction_rom[14]=enc_r(7'b0100000,5'd4,5'd3,3'b101,5'd15); // sra -4
        instruction_rom[15]=enc_r(7'd0,5'd2,5'd1,3'b110,5'd16); // or 15
        instruction_rom[16]=enc_r(7'd0,5'd2,5'd1,3'b111,5'd17); // and 3

        // I-type shifts, comparisons, LUI and AUIPC.
        instruction_rom[17]=enc_i(12'd2,5'd1,3'b001,5'd18); // slli 60
        instruction_rom[18]=enc_i(12'h401,5'd3,3'b101,5'd19); // srai -8
        instruction_rom[19]=enc_i(12'd2,5'd3,3'b101,5'd20); // srli
        instruction_rom[20]=enc_i(12'd2,5'd3,3'b010,5'd21); // slti 1
        instruction_rom[21]=enc_i(12'd2,5'd3,3'b011,5'd22); // sltiu 0
        instruction_rom[22]=enc_lui(20'h12345,5'd23);
        instruction_rom[23]=enc_auipc(20'h00000,5'd24);
        instruction_rom[24]=enc_s(12'd0,5'd8,5'd6,3'b010);
        instruction_rom[25]=enc_s(12'd4,5'd9,5'd6,3'b010);
        instruction_rom[26]=enc_s(12'd8,5'd10,5'd6,3'b010);
        instruction_rom[27]=enc_s(12'd12,5'd11,5'd6,3'b010);
        instruction_rom[28]=enc_s(12'd16,5'd12,5'd6,3'b010);
        instruction_rom[29]=enc_s(12'd20,5'd13,5'd6,3'b010);
        instruction_rom[30]=enc_s(12'd24,5'd14,5'd6,3'b010);
        instruction_rom[31]=enc_s(12'd28,5'd15,5'd6,3'b010);
        instruction_rom[32]=enc_s(12'd32,5'd16,5'd6,3'b010);
        instruction_rom[33]=enc_s(12'd36,5'd17,5'd6,3'b010);
        instruction_rom[34]=enc_s(12'd40,5'd18,5'd6,3'b010);
        instruction_rom[35]=enc_s(12'd44,5'd19,5'd6,3'b010);
        instruction_rom[36]=enc_s(12'd48,5'd20,5'd6,3'b010);
        instruction_rom[37]=enc_s(12'd52,5'd21,5'd6,3'b010);
        instruction_rom[38]=enc_s(12'd56,5'd22,5'd6,3'b010);
        instruction_rom[39]=enc_s(12'd60,5'd23,5'd6,3'b010);

        // CSR write/read/mask and rd/rs1=x0 cases.
        instruction_rom[40]=enc_csr(12'h300,5'd1,3'b001,5'd25);
        instruction_rom[41]=enc_csr(12'h300,5'd0,3'b010,5'd26);
        instruction_rom[42]=enc_csr(12'h300,5'd2,3'b011,5'd27);
        instruction_rom[43]=enc_csr(12'h300,5'd10,3'b101,5'd28);
        instruction_rom[44]=enc_csr(12'h300,5'd3,3'b110,5'd29);
        instruction_rom[45]=enc_csr(12'h300,5'd1,3'b111,5'd30);
        instruction_rom[46]=enc_csr(12'h300,5'd0,3'b101,5'd0);
        instruction_rom[47]=enc_csr(12'h300,5'd0,3'b010,5'd31);
        instruction_rom[48]=enc_csr(12'h305,5'd1,3'b001,5'd18);
        instruction_rom[49]=enc_csr(12'h341,5'd2,3'b001,5'd19);
        instruction_rom[50]=enc_csr(12'h342,5'd3,3'b001,5'd20);
        instruction_rom[51]=enc_csr(12'h304,5'd4,3'b001,5'd21);
        instruction_rom[52]=enc_s(12'd64,5'd25,5'd6,3'b010);
        instruction_rom[53]=enc_s(12'd68,5'd26,5'd6,3'b010);
        instruction_rom[54]=enc_s(12'd72,5'd27,5'd6,3'b010);
        instruction_rom[55]=enc_s(12'd76,5'd28,5'd6,3'b010);
        instruction_rom[56]=enc_s(12'd80,5'd29,5'd6,3'b010);
        instruction_rom[57]=enc_s(12'd84,5'd30,5'd6,3'b010);
        instruction_rom[58]=enc_s(12'd88,5'd31,5'd6,3'b010);

        // Load widths and load-use forwarding.
        instruction_rom[59]=enc_load(12'd0,5'd7,3'b000,5'd8);  // lb
        instruction_rom[60]=enc_i(12'd1,5'd8,3'b000,5'd9);      // use immediately
        instruction_rom[61]=enc_load(12'd1,5'd7,3'b100,5'd10);  // lbu
        instruction_rom[62]=enc_load(12'd0,5'd7,3'b001,5'd11);  // lh
        instruction_rom[63]=enc_load(12'd2,5'd7,3'b101,5'd12);  // lhu
        instruction_rom[64]=enc_load(12'd0,5'd7,3'b010,5'd13);  // lw
        instruction_rom[65]=enc_i(12'd1,5'd13,3'b000,5'd14);    // lw-use
        instruction_rom[66]=enc_s(12'd92,5'd8,5'd6,3'b010);
        instruction_rom[67]=enc_s(12'd96,5'd9,5'd6,3'b010);
        instruction_rom[68]=enc_s(12'd100,5'd10,5'd6,3'b010);
        instruction_rom[69]=enc_s(12'd104,5'd11,5'd6,3'b010);
        instruction_rom[70]=enc_s(12'd108,5'd12,5'd6,3'b010);
        instruction_rom[71]=enc_s(12'd112,5'd13,5'd6,3'b010);
        instruction_rom[72]=enc_s(12'd116,5'd14,5'd6,3'b010);

        // Store byte/half and read back as a word.
        instruction_rom[73]=enc_lui(20'hdeadc,5'd15);
        instruction_rom[74]=enc_i(12'heef,5'd15,3'b000,5'd15);
        instruction_rom[75]=enc_s(12'd0,5'd15,5'd7,3'b000); // ef
        instruction_rom[76]=enc_s(12'd2,5'd15,5'd7,3'b001); // dead
        instruction_rom[77]=enc_load(12'd0,5'd7,3'b010,5'd16);
        instruction_rom[78]=enc_s(12'd120,5'd16,5'd6,3'b010);

        // Branches: taken BEQ, not-taken BNE, signed/unsigned comparisons.
        instruction_rom[79]=enc_i(12'd1,5'd0,3'b000,5'd17);
        instruction_rom[80]=enc_i(12'd1,5'd0,3'b000,5'd18);
        instruction_rom[81]=enc_b(13'd8,5'd18,5'd17,3'b000); // skip next
        instruction_rom[82]=enc_i(12'd99,5'd0,3'b000,5'd17);
        instruction_rom[83]=enc_b(13'd8,5'd18,5'd17,3'b001); // not taken
        instruction_rom[84]=enc_i(12'd7,5'd0,3'b000,5'd19);
        instruction_rom[85]=enc_b(13'd8,5'd3,5'd1,3'b100);   // -16 < 15
        instruction_rom[86]=enc_i(12'd99,5'd0,3'b000,5'd20);
        instruction_rom[87]=enc_b(13'd8,5'd1,5'd3,3'b101);   // 15 >= -16
        instruction_rom[88]=enc_i(12'd99,5'd0,3'b000,5'd21);
        instruction_rom[89]=enc_b(13'd8,5'd3,5'd1,3'b110);   // unsigned false
        instruction_rom[90]=enc_i(12'd99,5'd0,3'b000,5'd22);
        instruction_rom[91]=enc_b(13'd8,5'd1,5'd3,3'b111);   // unsigned true
        instruction_rom[92]=enc_i(12'd99,5'd0,3'b000,5'd23);
        instruction_rom[93]=enc_s(12'd124,5'd17,5'd6,3'b010);
        instruction_rom[94]=enc_s(12'd128,5'd19,5'd6,3'b010);

        // JAL and JALR.  JAL skips one instruction and records PC+4.
        instruction_rom[95]=enc_j(21'd8,5'd24);
        instruction_rom[96]=enc_i(12'd99,5'd0,3'b000,5'd25);
        instruction_rom[97]=enc_i(12'd7,5'd0,3'b000,5'd26);
        instruction_rom[98]=enc_i(12'd400,5'd0,3'b000,5'd27); // 0x190
        instruction_rom[99]=enc_jalr(12'd0,5'd27,5'd28);       // target index 100
        instruction_rom[100]=enc_i(12'd85,5'd0,3'b000,5'd29);
        instruction_rom[101]=enc_s(12'd132,5'd24,5'd6,3'b010);
        instruction_rom[102]=enc_s(12'd136,5'd26,5'd6,3'b010);
        instruction_rom[103]=enc_s(12'd140,5'd29,5'd6,3'b010);
        instruction_rom[104]=enc_s(12'd144,5'd28,5'd6,3'b010);

        rst_n=1'b0; fail_count=0; cycle_count=0;
        for(i=0;i<8192;i=i+1) dut.u_mmio_decode.u_ram.ram[i]=32'b0;
        dut.u_mmio_decode.u_ram.ram[DATA_INDEX+0]=32'h80ff7f01;
        repeat(4) @(posedge clk);
        @(negedge clk); rst_n=1'b1;

        while(cycle_count<MAX_CYCLES) begin
            @(posedge clk); #1; cycle_count=cycle_count+1;
        end

        $display("--- extreme RV32I/CSR signature check (%0d cycles) ---",cycle_count);
        check_word(SIG_INDEX+0,32'd18,"add");
        check_word(SIG_INDEX+1,32'd12,"sub");
        check_word(SIG_INDEX+2,32'd6,"sll");
        check_word(SIG_INDEX+3,32'd1,"slt");
        check_word(SIG_INDEX+4,32'd0,"sltu");
        check_word(SIG_INDEX+5,32'd12,"xor");
        check_word(SIG_INDEX+6,32'd7,"srl");
        check_word(SIG_INDEX+7,32'hfffffff8,"sra");
        check_word(SIG_INDEX+8,32'd15,"or");
        check_word(SIG_INDEX+9,32'd3,"and");
        check_word(SIG_INDEX+10,32'd60,"slli");
        check_word(SIG_INDEX+11,32'hfffffff8,"srai");
        check_word(SIG_INDEX+12,32'h3ffffffc,"srli");
        check_word(SIG_INDEX+13,32'd1,"slti");
        check_word(SIG_INDEX+14,32'd0,"sltiu");
        check_word(SIG_INDEX+15,32'h12345000,"lui");
        check_word(SIG_INDEX+16,32'd0,"csrrw_old");
        check_word(SIG_INDEX+17,32'd15,"csrrs_x0");
        check_word(SIG_INDEX+18,32'd15,"csrrc_old");
        check_word(SIG_INDEX+19,32'd12,"csrrwi_old");
        check_word(SIG_INDEX+20,32'd10,"csrrsi_old");
        check_word(SIG_INDEX+21,32'd11,"csrrci_old");
        check_word(SIG_INDEX+22,32'd0,"csr_rd_x0");
        check_word(SIG_INDEX+23,32'd1,"lb");
        check_word(SIG_INDEX+24,32'd2,"lb_use");
        check_word(SIG_INDEX+25,32'd127,"lbu");
        check_word(SIG_INDEX+26,32'h00007f01,"lh");
        check_word(SIG_INDEX+27,32'h000080ff,"lhu");
        check_word(SIG_INDEX+28,32'h80ff7f01,"lw");
        check_word(SIG_INDEX+29,32'h80ff7f02,"lw_use");
        // Initial word is 0x80ff7f01 (little endian).  SB 0,0xef followed
        // by SH 2,0xbeef must produce 0xbeef7fef.
        check_word(SIG_INDEX+30,32'hbeef7fef,"sb_sh_lw");
        check_word(DATA_INDEX,32'hbeef7fef,"store_final");
        check_word(SIG_INDEX+31,32'd1,"branch_marker");
        check_word(SIG_INDEX+32,32'd7,"branch_not_taken");
        check_word(SIG_INDEX+33,32'h00000180,"jal_link");
        check_word(SIG_INDEX+34,32'd7,"jal_fallthrough");
        check_word(SIG_INDEX+35,32'd85,"jalr_target");
        check_word(SIG_INDEX+36,32'h00000190,"jalr_link");
        if(fail_count==0) $display("PASS: extreme RV32I/CSR stress passed");
        else $display("FAIL: %0d extreme stress checks failed",fail_count);
        $finish;
    end

    initial begin
        $dumpfile("tb/extreme_tb.vcd");
        $dumpvars(0,extreme_tb);
    end
endmodule
