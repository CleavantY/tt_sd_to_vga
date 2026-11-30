// SPDX-License-Identifier: Apache-2.0
// VGA rectangle + SD CMD0 milestone; 25 MHz system clock.
`default_nettype none
module tt_um_vga_sd_proto (
    input wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input wire ena,
    input wire clk,
    input wire rst_n
);
    // VGA timing unchanged from baseline.
    localparam [9:0] H_TOTAL = 10'd800;
    localparam [9:0] V_TOTAL = 10'd525;
    reg [9:0] h_count, v_count;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            h_count <= 10'd0;
            v_count <= 10'd0;
        end else if (h_count == H_TOTAL - 10'd1) begin
            h_count <= 10'd0;
            if (v_count == V_TOTAL - 10'd1) v_count <= 10'd0;
            else v_count <= v_count + 10'd1;
        end else h_count <= h_count + 10'd1;
    end
    wire active_video = (h_count < 10'd640) && (v_count < 10'd480);
    wire hsync_n = !((h_count >= 10'd656) && (h_count < 10'd752));
    wire vsync_n = !((v_count >= 10'd490) && (v_count < 10'd492));
    wire white = active_video &&
                 (h_count >= 10'd160) && (h_count < 10'd480) &&
                 (v_count >= 10'd120) && (v_count < 10'd360);
    wire [7:0] vga_out = {hsync_n, white, white, white,
                          vsync_n, white, white, white};

    // Temporary manual trigger, synchronized to clk (not debounced).
    reg start_meta, start_sync, previous_start;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            start_meta <= 1'b0;
            start_sync <= 1'b0;
            previous_start <= 1'b0;
        end else begin
            start_meta <= uio_in[4];
            start_sync <= start_meta;
            previous_start <= start_sync;
        end
    end
    wire start_pulse = start_sync && !previous_start;
    wire spi_start, spi_busy, spi_done, spi_sck, spi_mosi;
    wire [7:0] spi_tx, spi_rx;
    wire sd_cs_n, sd_busy, sd_done;
    wire [7:0] sd_response;

    spi_byte_engine #(.DIV_HALF(32)) engine (
        .clk(clk), .rst_n(rst_n), .start(spi_start),
        .tx_data(spi_tx), .miso(uio_in[2]),
        .sck(spi_sck), .mosi(spi_mosi),
        .busy(spi_busy), .done(spi_done), .rx_data(spi_rx)
    );
    sd_cmd0 controller (
        .clk(clk), .rst_n(rst_n), .start(start_pulse),
        .spi_busy(spi_busy), .spi_done(spi_done), .spi_rx(spi_rx),
        .spi_start(spi_start), .spi_tx(spi_tx), .cs_n(sd_cs_n),
        .busy(sd_busy), .done(sd_done), .response(sd_response)
    );

    // CS is controller-owned; MOSI is high whenever deselected.
    assign uio_out = {1'b0, sd_done, sd_busy, 1'b0,
                      spi_sck, 1'b0, (spi_mosi | sd_cs_n), sd_cs_n};
    assign uio_oe = 8'h6b;
    // Debug now displays latched R1, not the trailing byte's RX value.
    assign uo_out = uio_in[7] ? sd_response : vga_out;
    wire _unused = &{ena, ui_in, uio_in[6:5], uio_in[3], uio_in[1:0], 1'b0};
endmodule
`default_nettype wire
