// SPDX-License-Identifier: Apache-2.0
// Tiny Tapeout SKY130 VGA timing starter.
// The output is black except for a white rectangle, to prove that
// H/V counters, visible-area detection, RGB outputs and sync all agree.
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

    // TinyVGA Pmod official pinout:
    // [7] HSYNC_n, [6] B0, [5] G0, [4] R0,
    // [3] VSYNC_n, [2] B1, [1] G1, [0] R1.
    // Both bits of each color are 1 for white, 0 for black.
    assign uo_out = {hsync_n, white, white, white,
                     vsync_n, white, white, white};

    // Leave the bidirectional port available for an SD SPI controller later.
    assign uio_out = 8'b0000_0000;
    assign uio_oe  = 8'b0000_0000;

    // Tie unused inputs into a reduction to avoid linter warnings.
    wire _unused = &{ena, ui_in, uio_in, 1'b0};
endmodule

`default_nettype wire
