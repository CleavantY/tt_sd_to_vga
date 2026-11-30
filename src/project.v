// SPDX-License-Identifier: Apache-2.0
// Tiny Tapeout SKY130 VGA + SPI BYTE ENGINE milestone.
// Normal: uo_out carries the original VGA rectangle and sync signals.
// Debug: when uio_in[7] = 1, uo_out displays last SPI RX byte instead.
// This temporary debug mux should be removed when integrating SD control.
`default_nettype none
module tt_um_vga_sd_proto (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    // 640x480 @ ~60 Hz VGA timings; 800 clocks x 525 lines/frame.
    // Horizontal: 640 active, 16 front porch, 96 sync, 48 back porch.
    // Vertical:   480 active, 10 front porch, 2 sync, 33 back porch.
    localparam [9:0] H_TOTAL = 10'd800;
    localparam [9:0] V_TOTAL = 10'd525;

    reg [9:0] h_count;
    reg [9:0] v_count;

    // Counters are the *only* state in this first prototype.
    // Do not use #delays, initial values or a derived logic clock here.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            h_count <= 10'd0;
            v_count <= 10'd0;
        end else if (h_count == H_TOTAL - 10'd1) begin
            h_count <= 10'd0;
            if (v_count == V_TOTAL - 10'd1)
                v_count <= 10'd0;
            else
                v_count <= v_count + 10'd1;
        end else begin
            h_count <= h_count + 10'd1;
        end
    end

    wire active_video = (h_count < 10'd640) && (v_count < 10'd480);

    // Sync signals are active LOW. They are still generated in blanking.
    wire hsync_n = !((h_count >= 10'd656) && (h_count < 10'd752));
    wire vsync_n = !((v_count >= 10'd490) && (v_count < 10'd492));

    // Demonstration graphic: x = 160..479, y = 120..359.
    wire white = active_video &&
                 (h_count >= 10'd160) && (h_count < 10'd480) &&
                 (v_count >= 10'd120) && (v_count < 10'd360);
    wire [7:0] vga_out = {hsync_n, white, white, white,
                           vsync_n, white, white, white};

    // SPI uio wiring uses the official Tiny Tapeout top-row SPI pinout.
    // uio[0] CS_n  (out), uio[1] MOSI (out), uio[2] MISO (in),
    // uio[3] SCK   (out), uio[4] start (in),
    // uio[5] busy  (out), uio[6] done (out),
    // uio[7] select debug RX output (in).
    // ui_in[7:0] is the 8-bit TX byte.

    reg previous_start;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            previous_start <= 1'b0;
        else
            previous_start <= uio_in[4];
    end
    wire spi_start_pulse = uio_in[4] && !previous_start;

    wire       spi_sck;
    wire       spi_mosi;
    wire       spi_busy;
    wire       spi_done;
    wire [7:0] spi_rx_data;

    spi_byte_engine #(.DIV_HALF(2)) engine (
        .clk(clk), .rst_n(rst_n), .start(spi_start_pulse),
        .tx_data(ui_in), .miso(uio_in[2]),
        .sck(spi_sck), .mosi(spi_mosi),
        .busy(spi_busy), .done(spi_done), .rx_data(spi_rx_data)
    );

    // Temporary one-byte CS control: active only while busy.
    // When adding an SD controller, MOVE CS control into that controller so
    // it stays low across CMD17, the response, token, data and CRC bytes.
    wire spi_cs_n = !spi_busy;
    assign uio_out = {1'b0, spi_done, spi_busy, 1'b0,
                      spi_sck, 1'b0, spi_mosi, spi_cs_n};
    assign uio_oe = 8'b0110_1011; // output pins 6,5,3,1,0 only

    // Temporary verification selector. Normal mode preserves TinyVGA pinout.
    assign uo_out = uio_in[7] ? spi_rx_data : vga_out;

    wire _unused = &{
        ena,
        uio_in[6:5],
        uio_in[3],
        uio_in[1:0],
        1'b0
    };
endmodule
`default_nettype wire
