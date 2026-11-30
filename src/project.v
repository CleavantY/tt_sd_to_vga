// SPDX-License-Identifier: Apache-2.0
// Standalone 16x12 monochrome SDHC animation player, 25 MHz.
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
    // Existing 640x480 timing, unchanged.
    reg [9:0] h_count, v_count;
    wire line_end = (h_count == 10'd799);
    wire frame_end = line_end && (v_count == 10'd524);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            h_count <= 10'd0;
            v_count <= 10'd0;
        end else if (line_end) begin
            h_count <= 10'd0;
            if (frame_end) v_count <= 10'd0;
            else v_count <= v_count + 10'd1;
        end else h_count <= h_count + 10'd1;
    end
    wire active_video = (h_count < 10'd640) && (v_count < 10'd480);
    wire hsync_n = !((h_count >= 10'd656) && (h_count < 10'd752));
    wire vsync_n = !((v_count >= 10'd490) && (v_count < 10'd492));
    wire diagnostic_white = active_video &&
                 (h_count >= 10'd160) && (h_count < 10'd480) &&
                 (v_count >= 10'd120) && (v_count < 10'd360);

    // 40x nearest-neighbour scaling using narrow counters, not division.
    reg [5:0] x_repeat, y_repeat;
    reg [3:0] pixel_x;
    reg [4:0] row_byte;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_repeat <= 6'd0; y_repeat <= 6'd0;
            pixel_x <= 4'd0; row_byte <= 5'd0;
        end else begin
            if (line_end) begin
                x_repeat <= 6'd0;
                pixel_x <= 4'd0;
                if (frame_end) begin
                    y_repeat <= 6'd0;
                    row_byte <= 5'd0;
                end else if (v_count < 10'd479) begin
                    if (y_repeat == 6'd39) begin
                        y_repeat <= 6'd0;
                        row_byte <= row_byte + 5'd2;
                    end else y_repeat <= y_repeat + 6'd1;
                end
            end else if (h_count < 10'd639) begin
                if (x_repeat == 6'd39) begin
                    x_repeat <= 6'd0;
                    pixel_x <= pixel_x + 4'd1;
                end else x_repeat <= x_repeat + 6'd1;
            end
        end
    end

    wire spi_start, spi_busy, spi_done, spi_sck, spi_mosi;
    wire [7:0] spi_tx, spi_rx;
    wire sd_cs_n, sd_busy, sd_initialized, sd_error;
    wire pixel_byte_valid, sd_frame_done, sd_last_frame;
    localparam [15:0] FIRST_SECTOR = 16'd2048;
    reg [15:0] sector;
    reg pending, pending_last, image_valid;
    reg [2:0] refresh_count;
    wire commit_frame = frame_end && pending &&
                        (!image_valid || (refresh_count == 3'd4));
    wire read_request = sd_initialized && !pending && !sd_frame_done;

    spi_byte_engine #(.DIV_HALF(32)) engine (
        .clk(clk), .rst_n(rst_n), .start(spi_start), .tx_data(spi_tx),
        .miso(uio_in[2]), .sck(spi_sck), .mosi(spi_mosi),
        .busy(spi_busy), .done(spi_done), .rx_data(spi_rx)
    );
    sd_reader controller (
        .clk(clk), .rst_n(rst_n), .spi_busy(spi_busy), .spi_done(spi_done),
        .spi_rx(spi_rx), .spi_start(spi_start), .spi_tx(spi_tx), .cs_n(sd_cs_n),
        .read_request(read_request), .sector(sector), .initialized(sd_initialized),
        .busy(sd_busy), .error(sd_error), .pixel_byte_valid(pixel_byte_valid),
        .frame_done(sd_frame_done), .last_frame(sd_last_frame)
    );

    // Fixed staging/display banks. 24 sequential writes overwrite the entire
    // staging register. Copy at VGA frame boundary instead of a bank-select
    // mux for every pixel. No reset on 384 storage bits; image_valid masks them.
    reg [191:0] staging, display_frame;
    always @(posedge clk) begin
        if (pixel_byte_valid) staging <= {staging[183:0], spi_rx};
        if (commit_frame) display_frame <= staging;
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 1'b0;
            pending_last <= 1'b0;
            image_valid <= 1'b0;
            refresh_count <= 3'd0;
            sector <= FIRST_SECTOR;
        end else begin
            if (sd_frame_done) begin
                pending <= 1'b1;
                pending_last <= sd_last_frame;
            end
            if (frame_end) begin
                if (commit_frame) begin
                    pending <= 1'b0;
                    image_valid <= 1'b1;
                    refresh_count <= 3'd0;
                    if (pending_last || (sector == 16'hffff)) sector <= FIRST_SECTOR;
                    else sector <= sector + 16'd1;
                end else if (image_valid && (refresh_count != 3'd4)) begin
                    refresh_count <= refresh_count + 3'd1;
                end
            end
        end
    end

    // One-hot byte readout, then 8:1 bit select. Pixel (0,0) = first byte MSB.
    wire [4:0] display_index = row_byte + {4'b0000, pixel_x[3]};
    reg [7:0] display_byte;
    integer j;
    always @* begin
        display_byte = 8'h00;
        for (j = 0; j < 24; j = j + 1) begin
            display_byte = display_byte | (display_frame[191-j*8 -: 8] &
                           {8{display_index == j[4:0]}});
        end
    end
    wire white = ui_in[0] ? diagnostic_white :
                 (active_video && image_valid && display_byte[~pixel_x[2:0]]);
    assign uo_out = {hsync_n, white, white, white, vsync_n, white, white, white};
    // Pins: CS, MOSI, MISO, SCK, unused input, busy, valid, error.
    assign uio_out = {sd_error, image_valid, sd_busy, 1'b0,
                      spi_sck, 1'b0, (spi_mosi | sd_cs_n), sd_cs_n};
    assign uio_oe = 8'heb;
    wire _unused = &{ena, ui_in[7:1], uio_in[7:3], uio_in[1:0], 1'b0};
endmodule
`default_nettype wire
