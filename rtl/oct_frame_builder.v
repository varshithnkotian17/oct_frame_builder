// =============================================================================
// Module:  oct_frame_builder
// Purpose: OCT Modem Frame Construction per SDA OCT Standard v4.0.0
//
// Description:
//   Accepts payload data and constructs a complete OCT modem frame consisting
//   of Preamble, Header, Payload, and CRC fields. Outputs frame words
//   sequentially with handshaking signals.
//
// Frame Format (byte ordering, MSB-first):
//   | PREAMBLE (4B) | HEADER (4B) | PAYLOAD (1-255B) | CRC-16 (2B) |
//
// Header Layout:
//   Byte 0: Frame Type       (parameter FRAME_TYPE, default 0x01)
//   Byte 1: Payload Len [15:8]
//   Byte 2: Payload Len [7:0]
//   Byte 3: Reserved         (0x00)
//
// CRC-16-CCITT:
//   Polynomial: 0x1021, Init: 0xFFFF
//   Computed over Header + Payload bytes
//
// Author:  Varshith Kotian
// Date:    February 2026
// =============================================================================

module oct_frame_builder #(
    // ---------- Data path widths ----------
    parameter DATA_WIDTH     = 8,              // Input/output word width (bits)

    // ---------- Preamble configuration ----------
    parameter PREAMBLE_LEN   = 4,              // Number of preamble words
    parameter PREAMBLE_BYTE  = 8'hAA,          // Preamble pattern (alternating bits)

    // ---------- Header configuration ----------
    parameter HEADER_LEN     = 4,              // Number of header words
    parameter FRAME_TYPE     = 8'h01,          // Frame type identifier

    // ---------- CRC configuration ----------
    parameter CRC_WIDTH      = 16,             // CRC width in bits
    parameter CRC_LEN        = 2,              // Number of CRC output words (CRC_WIDTH / DATA_WIDTH)
    parameter CRC_POLY       = 16'h1021,       // CRC-16-CCITT polynomial
    parameter CRC_INIT       = 16'hFFFF,       // CRC initial value

    // ---------- Payload limits ----------
    parameter MAX_PAYLOAD    = 255,            // Maximum payload length
    parameter PL_CNT_WIDTH   = 16             // Payload length counter width
)(
    // ---------- Clock and reset ----------
    input  wire                    clk,
    input  wire                    rst_n,        // Active-low synchronous reset

    // ---------- Frame control ----------
    input  wire                    start_frame,  // Pulse to begin frame construction
    input  wire [PL_CNT_WIDTH-1:0] payload_length, // Total payload words for this frame

    // ---------- Payload input ----------
    input  wire                    payload_valid, // Payload word valid strobe
    input  wire [DATA_WIDTH-1:0]   payload_data,  // Payload word

    // ---------- Frame output ----------
    output reg                     frame_valid,   // Frame word valid strobe
    output reg  [DATA_WIDTH-1:0]   frame_data,    // Frame word output
    output reg                     frame_done,    // Pulsed when frame is complete
    output reg                     busy           // High during frame construction
);

    // =========================================================================
    // FSM State Encoding
    // =========================================================================
    localparam [2:0]
        S_IDLE     = 3'd0,
        S_PREAMBLE = 3'd1,
        S_HEADER   = 3'd2,
        S_PAYLOAD  = 3'd3,
        S_CRC      = 3'd4,
        S_DONE     = 3'd5;

    // =========================================================================
    // Internal Registers
    // =========================================================================
    reg [2:0]               state;
    reg [2:0]               next_state;

    // Word counter — used across preamble, header, and CRC states
    reg [PL_CNT_WIDTH-1:0]  word_cnt;

    // Latched payload length (captured on start_frame)
    reg [PL_CNT_WIDTH-1:0]  payload_length_reg;

    // Payload word counter
    reg [PL_CNT_WIDTH-1:0]  payload_cnt;

    // CRC running register
    reg [CRC_WIDTH-1:0]     crc_reg;

    // Header byte storage (combinational lookup)
    reg [DATA_WIDTH-1:0]    header_byte;

    // =========================================================================
    // CRC-16-CCITT Byte Calculation Function
    // =========================================================================
    // Computes one byte step of CRC-16-CCITT.
    // Processes bits MSB-first through the polynomial.
    function [CRC_WIDTH-1:0] crc_step;
        input [CRC_WIDTH-1:0] crc_in;
        input [DATA_WIDTH-1:0] data_in;
        reg [CRC_WIDTH-1:0] crc_tmp;
        integer i;
        begin
            crc_tmp = crc_in;
            for (i = DATA_WIDTH - 1; i >= 0; i = i - 1) begin
                if (crc_tmp[CRC_WIDTH-1] ^ data_in[i])
                    crc_tmp = {crc_tmp[CRC_WIDTH-2:0], 1'b0} ^ CRC_POLY;
                else
                    crc_tmp = {crc_tmp[CRC_WIDTH-2:0], 1'b0};
            end
            crc_step = crc_tmp;
        end
    endfunction

    // =========================================================================
    // Header Byte Lookup (Combinational)
    // =========================================================================
    // Returns header byte at index 'idx' based on latched payload length.
    always @(*) begin
        case (word_cnt[1:0])
            2'd0: header_byte = FRAME_TYPE;                     // Byte 0: type
            2'd1: header_byte = payload_length_reg[15:8];       // Byte 1: length MSB
            2'd2: header_byte = payload_length_reg[7:0];        // Byte 2: length LSB
            2'd3: header_byte = 8'h00;                          // Byte 3: reserved
            default: header_byte = 8'h00;
        endcase
    end

    // =========================================================================
    // FSM — Next State Logic (Combinational)
    // =========================================================================
    always @(*) begin
        next_state = state;
        case (state)
            S_IDLE: begin
                if (start_frame)
                    next_state = S_PREAMBLE;
            end

            S_PREAMBLE: begin
                if (word_cnt == PREAMBLE_LEN - 1)
                    next_state = S_HEADER;
            end

            S_HEADER: begin
                if (word_cnt == HEADER_LEN - 1)
                    next_state = S_PAYLOAD;
            end

            S_PAYLOAD: begin
                // Transition when the last payload word is accepted
                if (payload_valid && (payload_cnt == payload_length_reg - 1))
                    next_state = S_CRC;
            end

            S_CRC: begin
                if (word_cnt == CRC_LEN - 1)
                    next_state = S_DONE;
            end

            S_DONE: begin
                // Support back-to-back: go straight to PREAMBLE if requested
                if (start_frame)
                    next_state = S_PREAMBLE;
                else
                    next_state = S_IDLE;
            end

            default: next_state = S_IDLE;
        endcase
    end

    // =========================================================================
    // FSM — State Register and Datapath (Sequential)
    // =========================================================================
    always @(posedge clk) begin
        if (!rst_n) begin
            // ----- Reset all outputs and registers -----
            state              <= S_IDLE;
            word_cnt           <= {PL_CNT_WIDTH{1'b0}};
            payload_cnt        <= {PL_CNT_WIDTH{1'b0}};
            payload_length_reg <= {PL_CNT_WIDTH{1'b0}};
            crc_reg            <= CRC_INIT;
            frame_valid        <= 1'b0;
            frame_data         <= {DATA_WIDTH{1'b0}};
            frame_done         <= 1'b0;
            busy               <= 1'b0;
        end else begin
            // ----- Default output values -----
            frame_valid <= 1'b0;
            frame_data  <= {DATA_WIDTH{1'b0}};
            frame_done  <= 1'b0;

            case (state)
                // ---------------------------------------------------------
                // IDLE: Wait for start_frame, latch configuration
                // ---------------------------------------------------------
                S_IDLE: begin
                    busy <= 1'b0;
                    if (start_frame) begin
                        state              <= S_PREAMBLE;
                        payload_length_reg <= payload_length;
                        word_cnt           <= {PL_CNT_WIDTH{1'b0}};
                        payload_cnt        <= {PL_CNT_WIDTH{1'b0}};
                        crc_reg            <= CRC_INIT;
                        busy               <= 1'b1;
                    end
                end

                // ---------------------------------------------------------
                // PREAMBLE: Output fixed preamble pattern
                // ---------------------------------------------------------
                S_PREAMBLE: begin
                    frame_valid <= 1'b1;
                    frame_data  <= PREAMBLE_BYTE;

                    if (word_cnt == PREAMBLE_LEN - 1) begin
                        state    <= S_HEADER;
                        word_cnt <= {PL_CNT_WIDTH{1'b0}};
                    end else begin
                        word_cnt <= word_cnt + 1'b1;
                    end
                end

                // ---------------------------------------------------------
                // HEADER: Output header bytes, feed into CRC
                // ---------------------------------------------------------
                S_HEADER: begin
                    frame_valid <= 1'b1;
                    frame_data  <= header_byte;
                    crc_reg     <= crc_step(crc_reg, header_byte);

                    if (word_cnt == HEADER_LEN - 1) begin
                        state       <= S_PAYLOAD;
                        word_cnt    <= {PL_CNT_WIDTH{1'b0}};
                        payload_cnt <= {PL_CNT_WIDTH{1'b0}}; // Defensive reset
                    end else begin
                        word_cnt <= word_cnt + 1'b1;
                    end
                end

                // ---------------------------------------------------------
                // PAYLOAD: Pass through payload, update CRC on each valid word
                // ---------------------------------------------------------
                S_PAYLOAD: begin
                    if (payload_valid) begin
                        frame_valid <= 1'b1;
                        frame_data  <= payload_data;
                        crc_reg     <= crc_step(crc_reg, payload_data);

                        if (payload_cnt == payload_length_reg - 1) begin
                            state    <= S_CRC;
                            word_cnt <= {PL_CNT_WIDTH{1'b0}};
                        end else begin
                            payload_cnt <= payload_cnt + 1'b1;
                        end
                    end
                    // If !payload_valid, frame_valid stays low — stall gracefully
                end

                // ---------------------------------------------------------
                // CRC: Output CRC bytes (MSB-first)
                // ---------------------------------------------------------
                S_CRC: begin
                    frame_valid <= 1'b1;

                    // Output CRC MSB first
                    case (word_cnt[0])
                        1'b0: frame_data <= crc_reg[CRC_WIDTH-1 -: DATA_WIDTH]; // CRC[15:8]
                        1'b1: frame_data <= crc_reg[DATA_WIDTH-1 : 0];          // CRC[7:0]
                    endcase

                    if (word_cnt == CRC_LEN - 1) begin
                        state    <= S_DONE;
                        word_cnt <= {PL_CNT_WIDTH{1'b0}};
                    end else begin
                        word_cnt <= word_cnt + 1'b1;
                    end
                end

                // ---------------------------------------------------------
                // DONE: Signal frame completion, support back-to-back
                // ---------------------------------------------------------
                S_DONE: begin
                    frame_done <= 1'b1;

                    if (start_frame) begin
                        // Back-to-back frame — immediately begin next
                        state              <= S_PREAMBLE;
                        payload_length_reg <= payload_length;
                        word_cnt           <= {PL_CNT_WIDTH{1'b0}};
                        payload_cnt        <= {PL_CNT_WIDTH{1'b0}};
                        crc_reg            <= CRC_INIT;
                        busy               <= 1'b1;
                    end else begin
                        state <= S_IDLE;
                        busy  <= 1'b0;
                    end
                end

                // ---------------------------------------------------------
                // Default safety net
                // ---------------------------------------------------------
                default: begin
                    state <= S_IDLE;
                    busy  <= 1'b0;
                end
            endcase
        end
    end

endmodule
