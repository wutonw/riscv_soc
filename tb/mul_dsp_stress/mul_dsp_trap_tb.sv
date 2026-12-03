`timescale 1ns/1ps
module mul_dsp_trap_tb;
    reg clk = 0, rst_n = 0;
    reg [31:0] inst;
    reg [31:0] rom [0:8191];
    wire [31:0] pc, inst_addr;
    wire prom_ce;
    integer i, p, test_no, cycles, traps, mul_writes, waits, failures;
    integer cause_expected, fault_pc, mul_pc;
    integer op_offset;
    reg [31:0] product_expected, saved_expected;
    reg finished;
    cpu_core dut(.clk(clk), .rst_n(rst_n), .pc(pc), .inst(inst),
                 .inst_addr(inst_addr), .prom_ce(prom_ce),
                 .axi_stall(1'b0), .axi_error(1'b0), .cpu_rdata(32'b0));
    always #5 clk = ~clk;
    always @(posedge clk) begin
        if (!rst_n) inst <= 0;
        else if (prom_ce) inst <= rom[inst_addr[14:2]];
    end
    function [31:0] addi(input integer rd, rs1, imm);
        addi = ((imm & 4095) << 20) | (rs1 << 15) | (rd << 7) | 'h13;
    endfunction
    function [31:0] mul(input integer op, rd, rs1, rs2);
        mul = (1 << 25) | (rs2 << 20) | (rs1 << 15) | ((op + op_offset) << 12) | (rd << 7) | 'h33;
    endfunction
    // Independently known results for operands -3 and 7.
    function [31:0] expected_result(input integer op);
        case (op)
            0: expected_result = 'hffffffeb;
            1, 2: expected_result = 'hffffffff;
            3: expected_result = 6;
            4: expected_result = 0;
            5: expected_result = 'h24924924;
            6: expected_result = 'hfffffffd;
            7: expected_result = 1;
            default: expected_result = 'hx;
        endcase
    endfunction
    function [31:0] sw(input integer rs2, rs1, imm);
        sw = (((imm & 4095) >> 5) << 25) | (rs2 << 20) | (rs1 << 15) |
             (2 << 12) | ((imm & 31) << 7) | 'h23;
    endfunction
    function [31:0] csr(input integer op, rd, rs1, addr);
        csr = (addr << 20) | (rs1 << 15) | (op << 12) | (rd << 7) | 'h73;
    endfunction
    task emit(input [31:0] word);
        begin rom[p] = word; p = p + 1; end
    endtask
    task check_word(input integer addr, input [31:0] expected);
        begin
            if (dut.u_mmio_decode.u_ram.ram[addr >> 2] !== expected) begin
                $display("FAIL case=%0d RAM[%08x]=%08x expected=%08x", test_no,
                         addr, dut.u_mmio_decode.u_ram.ram[addr >> 2], expected);
                failures = failures + 1;
            end
        end
    endtask
    initial begin
        failures = 0;
        if (!$value$plusargs("OP_OFFSET=%d", op_offset)) op_offset = 0;
        if (op_offset != 0 && op_offset != 4) $fatal(1, "invalid M op offset");
        // Run with OP_OFFSET=0 for MUL variants, or 4 for DIV/REM variants.
        // 0..11: each variant immediately before ECALL/EBREAK/illegal.
        // 12..13: older misaligned load/store cancels the younger M operation.
        // 14: taken branch kills a wrong-path M operation and ECALL.
        // 15..18: M operation before MRET must complete before return.
        for (test_no = 0; test_no < 19; test_no = test_no + 1) begin
            @(negedge clk) rst_n = 0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            for (i = 0; i < 8192; i = i + 1) begin
                rom[i] = 'h00000013;
                dut.u_mmio_decode.u_ram.ram[i] = 0;
            end
            p = 0;
            emit(addi(10, 0, 'h400));
            emit(csr(1, 0, 10, 'h305));
            emit('h00001cb7); // lui x25, 1: signature base 0x1000
            emit(addi(1, 0, -3));
            emit(addi(2, 0, 7));
            emit(addi(3, 0, 'h55));
            repeat (8) emit('h00000013); // mtvec/setup reach architectural state
            traps = 0; mul_writes = 0; waits = 0;
            cause_expected = 0; fault_pc = 0; mul_pc = 0;
            product_expected = 0; saved_expected = 'h55;
            if (test_no < 12) begin
                mul_pc = p * 4;
                emit(mul(test_no % 4, 3, 1, 2));
                product_expected = expected_result(op_offset + test_no % 4);
                saved_expected = product_expected;
                fault_pc = p * 4;
                case (test_no / 4)
                    0: begin emit('h00000073); cause_expected = 11; end
                    1: begin emit('h00100073); cause_expected = 3; end
                    2: begin emit('hffffffff); cause_expected = 2; end
                endcase
            end else if (test_no < 14) begin
                fault_pc = p * 4;
                if (test_no == 12) begin
                    emit('h00102303); // lw x6, 1(x0)
                    cause_expected = 4;
                end else begin
                    emit(sw(1, 0, 1));
                    cause_expected = 6;
                end
                mul_pc = p * 4;
                emit(mul(0, 3, 1, 2));
            end else if (test_no == 14) begin
                emit('h00000663); // beq x0,x0,+12
                mul_pc = p * 4;
                emit(mul(0, 3, 1, 2));
                emit('h00000073);
            end else begin
                emit(addi(22, 0, (p + 14) * 4));
                emit(csr(1, 0, 22, 'h341));
                repeat (8) emit('h00000013);
                mul_pc = p * 4;
                emit(mul(test_no - 15, 3, 1, 2));
                product_expected = expected_result(op_offset + test_no - 15);
                saved_expected = product_expected;
                emit('h30200073);
                emit(mul(0, 3, 2, 2)); // wrong-path MUL must not overwrite x3
                emit(sw(2, 25, 24));
            end
            emit(sw(3, 25, 16)); // resumed result; trap cancellation skips MUL
            emit(addi(4, 0, 1));
            emit(sw(4, 25, 20));
            emit('h0000006f);
            p = 'h400 >> 2;
            emit(csr(2, 20, 0, 'h342));
            emit(csr(2, 21, 0, 'h341));
            emit(sw(20, 25, 0));
            emit(sw(21, 25, 4));
            emit(sw(3, 25, 8)); // handler must observe older MUL completed
            emit(addi(21, 21, (test_no < 12) ? 4 : 8));
            emit(csr(1, 0, 21, 'h341));
            repeat (8) emit('h00000013); // isolate multiplier/trap test from mret CSR bypass
            emit('h30200073);
            rst_n = 1;
            cycles = 0; finished = 0;
            while (!finished && cycles < 2000 * (`MUL_IP_LATENCY + 1)) begin
                @(posedge clk);
                if ($isunknown(dut.stall_if)) $fatal(1, "unknown stall case=%0d", test_no);
                if (dut.ex_m_ext_stall) waits = waits + 1;
                if (dut.id_trap_enter) begin
                    traps = traps + 1;
                    if (test_no >= 14 || dut.trap_pc !== fault_pc ||
                        dut.trap_cause !== cause_expected)
                        $fatal(1, "wrong trap case=%0d pc=%08x cause=%0d", test_no,
                               dut.trap_pc, dut.trap_cause);
                    if (test_no < 12 && dut.ex_m_ext_stall)
                        $fatal(1, "younger ID trap canceled waiting M operation");
                end
                if (dut.wb_wr_en && dut.wb_wr_addr == 3 && dut.mem_wb_pc == mul_pc) begin
                    mul_writes = mul_writes + 1;
                    if ((test_no >= 12 && test_no < 15) || dut.wb_wr_data !== product_expected)
                        $fatal(1, "wrong M commit case=%0d data=%08x", test_no, dut.wb_wr_data);
                end
                if (dut.mem_ram_s_we == 15 && dut.ex_mem_alu_result == 'h1014 &&
                    dut.mem_ram_w_data == 1) finished = 1;
                cycles = cycles + 1;
            end
            if (!finished) $fatal(1, "timeout case=%0d pc=%08x", test_no, pc);
            repeat (8) @(posedge clk);
            #1;
            if (traps != ((test_no >= 14) ? 0 : 1) ||
                mul_writes != ((test_no < 12 || test_no >= 15) ? 1 : 0))
                $fatal(1, "wrong commit counts case=%0d traps=%0d M=%0d", test_no, traps, mul_writes);
            if ((test_no < 12 || test_no >= 15) && waits == 0) $fatal(1, "M operation never waited");
            if (test_no < 14) begin
                check_word('h1000, cause_expected);
                check_word('h1004, fault_pc);
                check_word('h1008, saved_expected);
            end else begin
                check_word('h1000, 0); check_word('h1004, 0); check_word('h1008, 0);
            end
            check_word('h1010, saved_expected);
            check_word('h1014, 1);
            check_word('h1018, 0); // wrong-path store after MRET
            check_word(0, 0); // misaligned store must have no side effect
            $display("CHECK trap offset=%0d case=%0d cycles=%0d traps=%0d M=%0d wait=%0d errors=%0d",
                     op_offset, test_no, cycles, traps, mul_writes, waits, failures);
        end
        if (failures) $fatal(1, "%0d trap signature errors", failures);
        $display("PASS: 19 M-extension/trap/MRET/flush ordering cases, op offset=%0d", op_offset);
        $finish;
    end
endmodule
