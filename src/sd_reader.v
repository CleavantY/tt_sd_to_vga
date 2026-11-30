// SPDX-License-Identifier: Apache-2.0
// Read-only SDHC SPI controller. One clock domain, fixed 390.625 kHz SCK.
`default_nettype none
module sd_reader (
    input wire clk, rst_n,
    input wire spi_busy, spi_done,
    input wire [7:0] spi_rx,
    output wire spi_start,
    output reg [7:0] spi_tx,
    output reg cs_n,
    input wire read_request,
    input wire [15:0] sector,
    output reg initialized,
    output wire busy,
    output reg error,
    output wire pixel_byte_valid,
    output reg frame_done,
    output reg last_frame
);
    localparam [2:0] POWER=3'd0, ISSUE=3'd1, WAIT_BYTE=3'd2,
                     READY=3'd3, STOP=3'd4;
    localparam [2:0] PRE=3'd0, SEND=3'd1, POLL=3'd2, EXTRA=3'd3,
                     TOKEN=3'd4, DATA=3'd5, TAIL=3'd6;
    localparam [2:0] C0=3'd0, C8=3'd1, C55=3'd2, A41=3'd3,
                     C58=3'd4, C17=3'd5;
    reg [2:0] state, phase, command;
    // Shared power delay, byte index, response and data-token timeout counter.
    reg [14:0] count;
    reg [11:0] retries;
    reg [7:0] r1;
    reg bad;

    assign spi_start = (state == ISSUE) && !spi_busy;
    assign busy = (state != READY) && (state != STOP);
    assign pixel_byte_valid = (state == WAIT_BYTE) && spi_done &&
                              (phase == DATA) && (count < 15'd24);

    // Command ROM: six bytes, with only CMD17 requiring a variable argument.
    always @* begin
        spi_tx = 8'hff;
        if (phase == SEND) begin
            spi_tx = 8'h00;
            case (count)
                15'd0: case (command)
                    C0:  spi_tx = 8'h40;
                    C8:  spi_tx = 8'h48;
                    C55: spi_tx = 8'h77;
                    A41: spi_tx = 8'h69;
                    C58: spi_tx = 8'h7a;
                    C17: spi_tx = 8'h51;
                    default: spi_tx = 8'h40;
                endcase
                15'd1: if (command == A41) spi_tx = 8'h40; // HCS
                15'd3: begin
                    if (command == C8) spi_tx = 8'h01;
                    if (command == C17) spi_tx = sector[15:8];
                end
                15'd4: begin
                    if (command == C8) spi_tx = 8'haa;
                    if (command == C17) spi_tx = sector[7:0];
                end
                15'd5: case (command)
                    C0: spi_tx = 8'h95;
                    C8: spi_tx = 8'h87;
                    default: spi_tx = 8'h01; // CRC disabled after entering SPI
                endcase
                default: spi_tx = 8'h00;
            endcase
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= POWER;
            phase <= PRE;
            command <= C0;
            count <= 15'd0;
            retries <= 12'd0;
            cs_n <= 1'b1;
            r1 <= 8'hff;
            bad <= 1'b0;
            initialized <= 1'b0;
            error <= 1'b0;
            frame_done <= 1'b0;
            last_frame <= 1'b0;
        end else begin
            frame_done <= 1'b0;
            case (state)
                POWER: begin
                    if (count == 15'd24999) begin
                        count <= 15'd0;
                        state <= ISSUE;
                    end else count <= count + 15'd1;
                end
                READY: if (read_request) begin
                    command <= C17;
                    phase <= SEND;
                    count <= 15'd0;
                    r1 <= 8'hff;
                    bad <= 1'b0;
                    last_frame <= 1'b0;
                    cs_n <= 1'b0;
                    state <= ISSUE;
                end
                ISSUE: if (!spi_busy) state <= WAIT_BYTE;
                WAIT_BYTE: if (spi_done) begin
                    state <= ISSUE;
                    case (phase)
                        PRE: begin
                            if (count == 15'd9) begin
                                count <= 15'd0;
                                phase <= SEND;
                                cs_n <= 1'b0;
                            end else count <= count + 15'd1;
                        end
                        SEND: begin
                            if (count == 15'd5) begin
                                phase <= POLL;
                                count <= 15'd0;
                            end else count <= count + 15'd1;
                        end
                        POLL: begin
                            if (!spi_rx[7]) begin
                                r1 <= spi_rx;
                                count <= 15'd0;
                                if (((command == C8) && (spi_rx == 8'h01)) ||
                                    ((command == C58) && (spi_rx == 8'h00))) begin
                                    phase <= EXTRA;
                                end else if ((command == C17) && (spi_rx == 8'h00)) begin
                                    phase <= TOKEN;
                                end else begin
                                    phase <= TAIL;
                                    cs_n <= 1'b1;
                                end
                            end else if (count == 15'd8) begin
                                r1 <= 8'hff;
                                phase <= TAIL;
                                cs_n <= 1'b1;
                                count <= 15'd0;
                            end else count <= count + 15'd1;
                        end
                        EXTRA: begin // four bytes of R7 or R3
                            if (command == C8) begin
                                // R7: reserved upper bytes, voltage acceptance, check pattern.
                                case (count)
                                    15'd0,15'd1: if (spi_rx != 8'h00) bad <= 1'b1;
                                    15'd2: if (spi_rx != 8'h01) bad <= 1'b1;
                                    15'd3: if (spi_rx != 8'haa) bad <= 1'b1;
                                    default: bad <= 1'b1;
                                endcase
                            end else if (count == 15'd0) begin
                                if (spi_rx[7:6] != 2'b11) bad <= 1'b1; // power-up + CCS
                            end
                            if (count == 15'd3) begin
                                phase <= TAIL;
                                cs_n <= 1'b1;
                                count <= 15'd0;
                            end else count <= count + 15'd1;
                        end
                        TOKEN: begin
                            if (spi_rx == 8'hfe) begin
                                phase <= DATA;
                                count <= 15'd0;
                            end else if ((spi_rx != 8'hff) || (count == 15'd8191)) begin
                                // A data error token or ~168 ms without a start token.
                                bad <= 1'b1;
                                phase <= TAIL;
                                cs_n <= 1'b1;
                                count <= 15'd0;
                            end else count <= count + 15'd1;
                        end
                        DATA: begin
                            // 24 image bytes, one format/loop flag, padding, then CRC16.
                            if (count == 15'd24) begin
                                if (spi_rx[7:1] != 7'h50) bad <= 1'b1;
                                last_frame <= spi_rx[0];
                            end
                            if (count == 15'd513) begin
                                phase <= TAIL;
                                cs_n <= 1'b1;
                                count <= 15'd0;
                            end else count <= count + 15'd1;
                        end
                        TAIL: begin
                            // One complete deselected FF byte has now been sent.
                            // Default: start another selected command; override below.
                            phase <= SEND;
                            count <= 15'd0;
                            cs_n <= 1'b0;
                            r1 <= 8'hff;
                            bad <= 1'b0;
                            case (command)
                                C0: if (r1 == 8'h01) begin
                                    command <= C8;
                                    retries <= 12'd0;
                                end else if (retries == 12'd127) begin
                                    state <= STOP; cs_n <= 1'b1; error <= 1'b1;
                                end else retries <= retries + 12'd1;
                                C8: if ((r1 == 8'h01) && !bad) command <= C55;
                                    else begin state <= STOP; cs_n <= 1'b1; error <= 1'b1; end
                                C55: if (r1 == 8'h01) command <= A41;
                                     else begin state <= STOP; cs_n <= 1'b1; error <= 1'b1; end
                                A41: if (r1 == 8'h00) command <= C58;
                                     else if ((r1 == 8'h01) && (retries != 12'd4095)) begin
                                         retries <= retries + 12'd1;
                                         command <= C55;
                                     end else begin state <= STOP; cs_n <= 1'b1; error <= 1'b1; end
                                C58: begin
                                    cs_n <= 1'b1;
                                    if ((r1 == 8'h00) && !bad) begin
                                        initialized <= 1'b1;
                                        state <= READY;
                                    end else begin state <= STOP; error <= 1'b1; end
                                end
                                C17: begin
                                    state <= READY;
                                    cs_n <= 1'b1;
                                    if ((r1 == 8'h00) && !bad) begin
                                        frame_done <= 1'b1;
                                        error <= 1'b0;
                                    end else error <= 1'b1;
                                end
                                default: begin state <= STOP; cs_n <= 1'b1; error <= 1'b1; end
                            endcase
                        end
                        default: begin state <= STOP; cs_n <= 1'b1; error <= 1'b1; end
                    endcase
                end
                STOP: state <= STOP;
                default: begin state <= STOP; cs_n <= 1'b1; error <= 1'b1; end
            endcase
        end
    end
endmodule
`default_nettype wire
