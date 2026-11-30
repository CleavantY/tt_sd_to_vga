// SPDX-License-Identifier: Apache-2.0
// SPI mode-0, MSB-first, full-duplex, ONE byte per start pulse.
// Requires clk = 25 MHz. DIV_HALF=2 => 6.25 MHz SPI SCK.
// CS is controlled by the parent, not by this module. This is important:
// an SD command and its response must keep CS low ACROSS many byte transfers.
`default_nettype none
module spi_byte_engine #(
    parameter integer DIV_HALF = 2
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       start,       // one clk pulse; ignored while busy
    input  wire [7:0] tx_data,     // captured on start
    input  wire       miso,
    output reg        sck,
    output reg        mosi,
    output reg        busy,
    output reg        done,        // one clk pulse at byte completion
    output reg [7:0]  rx_data     // holds last received byte
);
    localparam integer DIV_W = (DIV_HALF < 2) ? 1 : $clog2(DIV_HALF);
    localparam integer DIV_LAST_INT = DIV_HALF - 1;
    localparam [DIV_W-1:0] DIV_LAST = DIV_LAST_INT[DIV_W-1:0];
    reg [DIV_W-1:0] div_counter;
    reg [3:0] sampled_bits;
    reg [6:0] tx_shift;
    reg [7:0] rx_shift;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_counter <= {DIV_W{1'b0}};
            sampled_bits <= 4'd0;
            tx_shift    <= 7'd0;
            rx_shift    <= 8'd0;
            rx_data     <= 8'd0;
            sck         <= 1'b0;
            mosi        <= 1'b0;
            busy        <= 1'b0;
            done        <= 1'b0;
        end else begin
            done <= 1'b0;
            if (!busy) begin
                sck <= 1'b0;
                div_counter <= {DIV_W{1'b0}};
                if (start) begin
                    busy         <= 1'b1;
                    tx_shift     <= tx_data[6:0];
                    rx_shift     <= 8'd0;
                    sampled_bits <= 4'd0;
                    mosi         <= tx_data[7]; // ready BEFORE first rising SCK
                end
            end else if (div_counter == DIV_LAST) begin
                div_counter <= {DIV_W{1'b0}};
                if (!sck) begin
                    // SPI mode 0: sample MISO on SCK's rising edge.
                    sck          <= 1'b1;
                    rx_shift     <= {rx_shift[6:0], miso};
                    sampled_bits <= sampled_bits + 4'd1;
                end else begin
                    // Shift MOSI only at falling SCK edges.
                    sck <= 1'b0;
                    if (sampled_bits == 4'd8) begin
                        busy    <= 1'b0;
                        done    <= 1'b1;
                        rx_data <= rx_shift;
                    end else begin
                        mosi     <= tx_shift[6];
                        tx_shift <= {tx_shift[5:0], 1'b0};
                    end
                end
            end else begin
                div_counter <= div_counter + 1'b1;
            end
        end
    end
endmodule
`default_nettype wire
