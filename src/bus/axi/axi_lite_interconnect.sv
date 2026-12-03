module axi_lite_interconnect#(
    parameter UART_BASE = 32'h0001_0000
)(
    axi_lite_if.slave s_axi,
    axi_lite_if.master m_uart
);
    localparam UART_SIZE = 8;

    typedef enum logic [2:0] {
        SEL_NONE,
        SEL_UART
    } periph_sel;

    periph_sel aw_sel;
    periph_sel ar_sel;

    wire uart_aw_hit = (s_axi.aw_addr >= UART_BASE) && (s_axi.aw_addr < UART_BASE + UART_SIZE);
    wire uart_ar_hit = (s_axi.ar_addr >= UART_BASE) && (s_axi.ar_addr < UART_BASE + UART_SIZE);
    always_comb begin
        if (uart_aw_hit)begin
            aw_sel = SEL_UART;
        end else aw_sel = SEL_NONE;
    end
    always_comb begin
        if(uart_ar_hit)begin
            ar_sel = SEL_UART;
        end else ar_sel = SEL_NONE;
    end
    assign m_uart.aw_addr = s_axi.aw_addr;
    assign m_uart.aw_prot = s_axi.aw_prot;
    assign m_uart.w_data = s_axi.w_data;
    assign m_uart.w_strb = s_axi.w_strb;

    assign m_uart.aw_valid = (aw_sel == SEL_UART) && s_axi.aw_valid;

    periph_sel w_sel_reg;
    always_ff @(posedge s_axi.aclk or negedge s_axi.aresetn)begin
        if(!s_axi.aresetn)begin
            w_sel_reg <= SEL_NONE;
        end else begin
            if(s_axi.aw_valid && s_axi.aw_ready)begin
                w_sel_reg <= SEL_UART;
            end
            if(s_axi.b_valid && s_axi.b_ready)begin
                w_sel_reg <= SEL_NONE;
            end
        end
    end

endmodule

