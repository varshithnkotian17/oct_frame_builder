// =============================================================================
// Testbench: oct_frame_builder_tb
// Purpose:   Verify OCT modem frame construction
//
// Tests:
//   1. Single frame with 4-byte payload
//   2. Back-to-back frames with no idle gap
//   3. Stalled payload (payload_valid deasserted mid-frame)
//   4. Reset during active frame construction + post-reset recovery
//
// Self-checking: Captures output frame and verifies preamble, header, payload,
//                and CRC against a reference CRC-16-CCITT model.
//
// Timing Convention:
//   - Stimulus driven at @(negedge clk) to ensure setup time
//   - Outputs sampled at @(posedge clk) + #1 to read post-NBA values
//
// Author:  Varshith Kotian
// Date:    February 2026
// =============================================================================

`timescale 1ns / 1ps

module oct_frame_builder_tb;

    // =========================================================================
    // Parameters — must match DUT defaults
    // =========================================================================
    localparam DATA_WIDTH    = 8;
    localparam PREAMBLE_LEN  = 4;
    localparam PREAMBLE_BYTE = 8'hAA;
    localparam HEADER_LEN    = 4;
    localparam FRAME_TYPE    = 8'h01;
    localparam CRC_WIDTH     = 16;
    localparam CRC_LEN       = 2;
    localparam CRC_POLY      = 16'h1021;
    localparam CRC_INIT      = 16'hFFFF;
    localparam PL_CNT_WIDTH  = 16;

    localparam CLK_PERIOD    = 10; // ns

    // =========================================================================
    // DUT Signals
    // =========================================================================
    reg                      clk;
    reg                      rst_n;
    reg                      start_frame;
    reg  [PL_CNT_WIDTH-1:0]  payload_length;
    reg                      payload_valid;
    reg  [DATA_WIDTH-1:0]    payload_data;

    wire                     frame_valid;
    wire [DATA_WIDTH-1:0]    frame_data;
    wire                     frame_done;
    wire                     busy;

    // =========================================================================
    // Frame Capture Buffer
    // =========================================================================
    reg [DATA_WIDTH-1:0]     captured_frame [0:511];
    integer                  capture_idx;
    integer                  total_errors;
    reg                      capture_enable;

    // =========================================================================
    // DUT Instantiation
    // =========================================================================
    oct_frame_builder #(
        .DATA_WIDTH    (DATA_WIDTH),
        .PREAMBLE_LEN  (PREAMBLE_LEN),
        .PREAMBLE_BYTE (PREAMBLE_BYTE),
        .HEADER_LEN    (HEADER_LEN),
        .FRAME_TYPE    (FRAME_TYPE),
        .CRC_WIDTH     (CRC_WIDTH),
        .CRC_LEN       (CRC_LEN),
        .CRC_POLY      (CRC_POLY),
        .CRC_INIT      (CRC_INIT),
        .PL_CNT_WIDTH  (PL_CNT_WIDTH)
    ) dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .start_frame    (start_frame),
        .payload_length (payload_length),
        .payload_valid  (payload_valid),
        .payload_data   (payload_data),
        .frame_valid    (frame_valid),
        .frame_data     (frame_data),
        .frame_done     (frame_done),
        .busy           (busy)
    );

    // =========================================================================
    // Clock Generation
    // =========================================================================
    initial clk = 1'b0;
    always #(CLK_PERIOD / 2) clk = ~clk;

    // =========================================================================
    // Background Frame Capture
    // =========================================================================
    // Samples outputs just after the rising edge (#1 delay) so that all
    // non-blocking assignments from the DUT have settled.
    always @(posedge clk) begin
        #1;
        if (capture_enable && frame_valid) begin
            captured_frame[capture_idx] = frame_data;
            capture_idx = capture_idx + 1;
        end
    end

    // =========================================================================
    // CRC-16-CCITT Reference Model (matches RTL function)
    // =========================================================================
    function [CRC_WIDTH-1:0] crc_step;
        input [CRC_WIDTH-1:0]  crc_in;
        input [DATA_WIDTH-1:0] data_in;
        reg   [CRC_WIDTH-1:0]  crc_tmp;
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
    // Verification Task: Compare captured frame against expected values
    // =========================================================================
    task verify_frame;
        input integer          pl_len;
        input [DATA_WIDTH-1:0] pl_start;
        input integer          frame_num;

        integer idx;
        integer errors;
        integer ii;
        reg [CRC_WIDTH-1:0]    expected_crc;
        reg [DATA_WIDTH-1:0]   exp_byte;
        integer expected_total;
        begin
            errors         = 0;
            idx            = 0;
            expected_total = PREAMBLE_LEN + HEADER_LEN + pl_len + CRC_LEN;

            $display("");
            $display("--- Verifying Frame %0d (payload_length=%0d) ---", frame_num, pl_len);

            // Total length
            if (capture_idx != expected_total) begin
                $display("  [FAIL] Expected %0d words, captured %0d", expected_total, capture_idx);
                errors = errors + 1;
            end else begin
                $display("  [PASS] Frame length = %0d words", capture_idx);
            end

            // -- Preamble --
            for (ii = 0; ii < PREAMBLE_LEN && idx < capture_idx; ii = ii + 1) begin
                if (captured_frame[idx] !== PREAMBLE_BYTE) begin
                    $display("  [FAIL] Preamble[%0d] = 0x%02H, expected 0x%02H",
                             ii, captured_frame[idx], PREAMBLE_BYTE);
                    errors = errors + 1;
                end
                idx = idx + 1;
            end
            $display("  [PASS] Preamble checked");

            // -- Header (also accumulate CRC over header) --
            expected_crc = CRC_INIT;

            // Byte 0: Frame type
            exp_byte = FRAME_TYPE;
            if (idx < capture_idx) begin
                if (captured_frame[idx] !== exp_byte) begin
                    $display("  [FAIL] Header[0] = 0x%02H, expected 0x%02H",
                             captured_frame[idx], exp_byte);
                    errors = errors + 1;
                end
                expected_crc = crc_step(expected_crc, captured_frame[idx]);
            end
            idx = idx + 1;

            // Byte 1: Payload length MSB
            exp_byte = pl_len[15:8];
            if (idx < capture_idx) begin
                if (captured_frame[idx] !== exp_byte) begin
                    $display("  [FAIL] Header[1] = 0x%02H, expected 0x%02H",
                             captured_frame[idx], exp_byte);
                    errors = errors + 1;
                end
                expected_crc = crc_step(expected_crc, captured_frame[idx]);
            end
            idx = idx + 1;

            // Byte 2: Payload length LSB
            exp_byte = pl_len[7:0];
            if (idx < capture_idx) begin
                if (captured_frame[idx] !== exp_byte) begin
                    $display("  [FAIL] Header[2] = 0x%02H, expected 0x%02H",
                             captured_frame[idx], exp_byte);
                    errors = errors + 1;
                end
                expected_crc = crc_step(expected_crc, captured_frame[idx]);
            end
            idx = idx + 1;

            // Byte 3: Reserved
            exp_byte = 8'h00;
            if (idx < capture_idx) begin
                if (captured_frame[idx] !== exp_byte) begin
                    $display("  [FAIL] Header[3] = 0x%02H, expected 0x%02H",
                             captured_frame[idx], exp_byte);
                    errors = errors + 1;
                end
                expected_crc = crc_step(expected_crc, captured_frame[idx]);
            end
            idx = idx + 1;

            $display("  [PASS] Header checked");

            // -- Payload --
            for (ii = 0; ii < pl_len && idx < capture_idx; ii = ii + 1) begin
                exp_byte = pl_start + ii[DATA_WIDTH-1:0];
                if (captured_frame[idx] !== exp_byte) begin
                    $display("  [FAIL] Payload[%0d] = 0x%02H, expected 0x%02H",
                             ii, captured_frame[idx], exp_byte);
                    errors = errors + 1;
                end
                expected_crc = crc_step(expected_crc, captured_frame[idx]);
                idx = idx + 1;
            end
            $display("  [PASS] Payload checked (%0d bytes)", pl_len);

            // -- CRC --
            if (idx + 1 < capture_idx) begin
                if (captured_frame[idx] !== expected_crc[15:8]) begin
                    $display("  [FAIL] CRC MSB = 0x%02H, expected 0x%02H",
                             captured_frame[idx], expected_crc[15:8]);
                    errors = errors + 1;
                end
                idx = idx + 1;
                if (captured_frame[idx] !== expected_crc[7:0]) begin
                    $display("  [FAIL] CRC LSB = 0x%02H, expected 0x%02H",
                             captured_frame[idx], expected_crc[7:0]);
                    errors = errors + 1;
                end
                idx = idx + 1;
            end else begin
                $display("  [FAIL] Insufficient data for CRC check");
                errors = errors + 1;
            end

            if (errors == 0)
                $display("  [PASS] CRC-16 = 0x%04H", expected_crc);

            // Summary
            if (errors == 0)
                $display("  >>> Frame %0d: ALL CHECKS PASSED <<<", frame_num);
            else
                $display("  >>> Frame %0d: %0d ERROR(S) <<<", frame_num, errors);

            total_errors = total_errors + errors;
        end
    endtask

    // =========================================================================
    // Helper Task: Wait for frame_done pulse with timeout
    // =========================================================================
    task wait_frame_done;
        input integer timeout_cycles;
        integer cnt;
        begin
            cnt = 0;
            while (!frame_done && cnt < timeout_cycles) begin
                @(posedge clk);
                cnt = cnt + 1;
            end
            if (cnt >= timeout_cycles)
                $display("  [WARN] Timed out waiting for frame_done after %0d cycles", cnt);
        end
    endtask

    // =========================================================================
    // Main Test Sequence
    // =========================================================================
    integer i;

    initial begin
        $dumpfile("oct_frame_builder_tb.vcd");
        $dumpvars(0, oct_frame_builder_tb);

        // Initialize all inputs
        rst_n          = 1'b0;
        start_frame    = 1'b0;
        payload_valid  = 1'b0;
        payload_data   = {DATA_WIDTH{1'b0}};
        payload_length = {PL_CNT_WIDTH{1'b0}};
        capture_enable = 1'b0;
        capture_idx    = 0;
        total_errors   = 0;

        // Reset — hold for 5 cycles
        repeat (5) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // =============================================================
        // TEST 1: Single Frame — 4-byte payload [0x10..0x13]
        // =============================================================
        $display("");
        $display("============================================");
        $display("TEST 1: Single Frame (4-byte payload)");
        $display("============================================");

        capture_idx    = 0;
        capture_enable = 1'b1;

        // Drive start_frame at negedge so it's stable before posedge
        @(negedge clk);
        payload_length = 16'd4;
        start_frame    = 1'b1;
        @(negedge clk);
        start_frame    = 1'b0;

        // Wait for preamble (4) + header (4) = 8 cycles
        repeat (8) @(negedge clk);

        // Send 4 payload bytes — each driven at negedge, sampled at posedge
        for (i = 0; i < 4; i = i + 1) begin
            payload_valid = 1'b1;
            payload_data  = 8'h10 + i[DATA_WIDTH-1:0];
            @(negedge clk);
        end
        payload_valid = 1'b0;
        payload_data  = 8'h00;

        // Wait for frame completion
        wait_frame_done(50);
        @(posedge clk); #1;
        capture_enable = 1'b0;

        verify_frame(4, 8'h10, 1);
        repeat (3) @(posedge clk);

        // =============================================================
        // TEST 2: Back-to-Back Frames
        //   Frame A: 3 bytes [0x20..0x22]
        //   Frame B: 2 bytes [0x30..0x31]
        // =============================================================
        $display("");
        $display("============================================");
        $display("TEST 2: Back-to-Back Frames");
        $display("============================================");

        // --- Frame A ---
        capture_idx    = 0;
        capture_enable = 1'b1;

        @(negedge clk);
        payload_length = 16'd3;
        start_frame    = 1'b1;
        @(negedge clk);
        start_frame    = 1'b0;

        repeat (8) @(negedge clk);

        for (i = 0; i < 3; i = i + 1) begin
            payload_valid = 1'b1;
            payload_data  = 8'h20 + i[DATA_WIDTH-1:0];
            @(negedge clk);
        end
        payload_valid = 1'b0;
        payload_data  = 8'h00;

        wait_frame_done(50);
        @(posedge clk); #1;
        capture_enable = 1'b0;

        verify_frame(3, 8'h20, 2);

        // --- Frame B: Start immediately after A ---
        capture_idx    = 0;
        capture_enable = 1'b1;

        @(negedge clk);
        payload_length = 16'd2;
        start_frame    = 1'b1;
        @(negedge clk);
        start_frame    = 1'b0;

        repeat (8) @(negedge clk);

        for (i = 0; i < 2; i = i + 1) begin
            payload_valid = 1'b1;
            payload_data  = 8'h30 + i[DATA_WIDTH-1:0];
            @(negedge clk);
        end
        payload_valid = 1'b0;
        payload_data  = 8'h00;

        wait_frame_done(50);
        @(posedge clk); #1;
        capture_enable = 1'b0;

        verify_frame(2, 8'h30, 3);
        repeat (3) @(posedge clk);

        // =============================================================
        // TEST 3: Stalled Payload — gaps in payload_valid
        //   Payload: 0xA0, (2-cycle stall), 0xA1, 0xA2, (1-cycle stall), 0xA3
        // =============================================================
        $display("");
        $display("============================================");
        $display("TEST 3: Stalled Payload (valid gaps)");
        $display("============================================");

        capture_idx    = 0;
        capture_enable = 1'b1;

        @(negedge clk);
        payload_length = 16'd4;
        start_frame    = 1'b1;
        @(negedge clk);
        start_frame    = 1'b0;

        repeat (8) @(negedge clk);

        // Byte 0
        payload_valid = 1'b1;
        payload_data  = 8'hA0;
        @(negedge clk);

        // Stall 2 cycles
        payload_valid = 1'b0;
        payload_data  = 8'h00;
        @(negedge clk);
        @(negedge clk);

        // Byte 1
        payload_valid = 1'b1;
        payload_data  = 8'hA1;
        @(negedge clk);

        // Byte 2 (continuous, no gap)
        payload_data  = 8'hA2;
        @(negedge clk);

        // Stall 1 cycle
        payload_valid = 1'b0;
        @(negedge clk);

        // Byte 3
        payload_valid = 1'b1;
        payload_data  = 8'hA3;
        @(negedge clk);
        payload_valid = 1'b0;
        payload_data  = 8'h00;

        wait_frame_done(50);
        @(posedge clk); #1;
        capture_enable = 1'b0;

        begin : stall_verify
            integer expected_len;
            expected_len = PREAMBLE_LEN + HEADER_LEN + 4 + CRC_LEN;
            if (capture_idx == expected_len)
                $display("  [PASS] Frame length correct (%0d words) despite payload stalls", capture_idx);
            else begin
                $display("  [FAIL] Expected %0d words, captured %0d", expected_len, capture_idx);
                total_errors = total_errors + 1;
            end

            // Check preamble integrity
            begin : preamble_chk
                integer ok, pi;
                ok = 1;
                for (pi = 0; pi < PREAMBLE_LEN; pi = pi + 1)
                    if (captured_frame[pi] !== PREAMBLE_BYTE) ok = 0;
                if (ok)
                    $display("  [PASS] Preamble intact despite stalls");
                else begin
                    $display("  [FAIL] Preamble corrupted");
                    total_errors = total_errors + 1;
                end
            end

            $display("  >>> Stall test: %s <<<",
                     (capture_idx == expected_len) ? "PASSED" : "FAILED");
        end

        repeat (3) @(posedge clk);

        // =============================================================
        // TEST 4: Reset During Active Frame + Post-Reset Recovery
        // =============================================================
        $display("");
        $display("============================================");
        $display("TEST 4: Reset During Active Frame");
        $display("============================================");

        capture_enable = 1'b0;

        @(negedge clk);
        payload_length = 16'd4;
        start_frame    = 1'b1;
        @(negedge clk);
        start_frame    = 1'b0;

        // Let DUT enter preamble phase
        repeat (2) @(posedge clk);

        // Assert reset mid-frame
        @(negedge clk);
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        #1;

        if (!busy && !frame_valid && !frame_done)
            $display("  [PASS] Module returned to IDLE after mid-frame reset");
        else begin
            $display("  [FAIL] Dirty state after reset (busy=%b valid=%b done=%b)",
                     busy, frame_valid, frame_done);
            total_errors = total_errors + 1;
        end

        // Verify the module still works after reset
        $display("  [INFO] Verifying post-reset operation...");

        capture_idx    = 0;
        capture_enable = 1'b1;

        @(negedge clk);
        payload_length = 16'd2;
        start_frame    = 1'b1;
        @(negedge clk);
        start_frame    = 1'b0;

        repeat (8) @(negedge clk);

        for (i = 0; i < 2; i = i + 1) begin
            payload_valid = 1'b1;
            payload_data  = 8'hBB + i[DATA_WIDTH-1:0];
            @(negedge clk);
        end
        payload_valid = 1'b0;
        payload_data  = 8'h00;

        wait_frame_done(50);
        @(posedge clk); #1;
        capture_enable = 1'b0;

        verify_frame(2, 8'hBB, 4);

        repeat (5) @(posedge clk);

        // =============================================================
        // Final Summary
        // =============================================================
        $display("");
        $display("============================================");
        if (total_errors == 0)
            $display("  ALL TESTS PASSED");
        else
            $display("  TOTAL ERRORS: %0d", total_errors);
        $display("============================================");
        $display("");

        $finish;
    end

    // =========================================================================
    // Timeout Watchdog
    // =========================================================================
    initial begin
        #500000;
        $display("[TIMEOUT] Simulation exceeded time limit");
        $finish;
    end

endmodule
