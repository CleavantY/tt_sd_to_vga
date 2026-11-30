// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// One CMD0 attempt per start pulse. All logic runs on clk (25 MHz).
module sd_cmd0 (
    input wire clk, rst_n, start,
    input wire spi_busy, spi_done,
    input wire [7:0] spi_rx,
    output wire spi_start,
    output reg [7:0] spi_tx,
    output reg cs_n,
    output wire busy,
    output reg done,
    output reg [7:0] response
);
    localparam [2:0] IDLE=3'd0, POWER=3'd1, ISSUE=3'd2,
                     WAIT_BYTE=3'd3, FINISH=3'd4;
    localparam [1:0] PRE=2'd0, CMD=2'd1, POLL=2'd2, TAIL=2'd3;
    reg [2:0] state;
    reg [1:0] phase;
    reg [3:0] byte_index;
    reg [14:0] power_count;

    assign busy = (state != IDLE);
    assign spi_start = (state == ISSUE) && !spi_busy;

    // Only three distinct command values: no 48-bit shift register needed.
    always @* begin
        spi_tx = 8'hff;
        if (phase == CMD) begin
            case (byte_index)
                4'd0: spi_tx = 8'h40;
                4'd5: spi_tx = 8'h95;
                default: spi_tx = 8'h00;
            endcase
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            phase <= PRE;
            byte_index <= 4'd0;
            power_count <= 15'd0;
            cs_n <= 1'b1;
            done <= 1'b0;
            response <= 8'hff;
        end else begin
            case (state)
                IDLE: if (start) begin
                    done <= 1'b0;
                    response <= 8'hff;
                    cs_n <= 1'b1;
                    phase <= PRE;
                    byte_index <= 4'd0;
                    power_count <= 15'd0;
                    state <= POWER;
                end
                POWER: begin
                    // 25,000 system cycles = 1 ms after manual start.
                    if (power_count == 15'd24999) begin
                        state <= ISSUE;
                    end else begin
                        power_count <= power_count + 15'd1;
                    end
                end
                ISSUE: if (!spi_busy) state <= WAIT_BYTE;
                WAIT_BYTE: if (spi_done) begin
                    state <= ISSUE;
                    case (phase)
                        PRE: begin
                            // Ten bytes = 80 clocks with CS and MOSI high.
                            if (byte_index == 4'd9) begin
                                byte_index <= 4'd0;
                                phase <= CMD;
                                cs_n <= 1'b0;
                            end else byte_index <= byte_index + 4'd1;
                        end
                        CMD: begin
                            if (byte_index == 4'd5) begin
                                byte_index <= 4'd0;
                                phase <= POLL;
                            end else byte_index <= byte_index + 4'd1;
                        end
                        POLL: begin
                            // Accept the first R1 (MSB=0). Permit eight
                            // latency bytes followed by one response byte.
                            if (!spi_rx[7] || byte_index == 4'd8) begin
                                if (!spi_rx[7]) response <= spi_rx;
                                cs_n <= 1'b1;
                                phase <= TAIL;
                                byte_index <= 4'd0;
                            end else byte_index <= byte_index + 4'd1;
                        end
                        TAIL: state <= FINISH;
                        default: state <= FINISH;
                    endcase
                end
                FINISH: begin
                    // Sticky completion, including failure; only 01 is OK.
                    done <= 1'b1;
                    state <= IDLE;
                end
                default: begin
                    state <= IDLE;
                    cs_n <= 1'b1;
                    done <= 1'b0;
                end
            endcase
        end
    end
endmodule
`default_nettype wire
