// =============================================================================
// ov7670_init.v  --  OV7670 Camera Register Initialisation Sequencer
// Target : Basys 3 (Artix-7), 100 MHz system clock
//
// PURPOSE
// -------
// At power-up the OV7670 boots into full-VGA 640x480 YUV mode, which is not
// what we want.  This module walks through a hard-coded table of register
// writes via the sccb_master to:
//   1. Issue a hardware reset (cam_rst_n)
//   2. Issue a software reset (write 0x80 to register 0x12 = COM7)
//   3. Re-configure for QVGA 320x240, RGB565 output, scaling, colour matrix,
//      AGC/AWB/AEC enable, etc.
//   4. Wait ~300 ms for AEC/AWB to converge.
//   5. Drive done_o HIGH -- pixel_capture stays gated off until this is set.
//
// REGISTER ROM FORMAT
// -------------------
// Each entry in init_rom is a 16-bit word { register_addr[7:0], value[7:0] }.
// The sentinel 16'hFFFF marks the end of the table.
//
// REGISTER REFERENCE  (see OV7670 datasheet for full details)
// ─────────────────────────────────────────────────────────────────────────────
//   0x12 COM7     -- output format / soft reset
//   0x11 CLKRC    -- internal clock divider / external clock select
//   0x40 COM15    -- output range and RGB output selection (RGB555/565)
//   0x8C RGB444   -- RGB444 enable (we keep this off; we pack to 444 in RTL)
//   0x17 HSTART   -- horizontal frame start  (Window-of-Interest)
//   0x18 HSTOP    -- horizontal frame stop
//   0x32 HREF     -- HREF control / low-order HSTART/HSTOP bits
//   0x19 VSTART   -- vertical   frame start
//   0x1A VSTOP    -- vertical   frame stop
//   0x03 VREF     -- low-order VSTART/VSTOP bits / AGC
//   0x0C COM3     -- enable DCW scaling
//   0x3E COM14    -- PCLK divider / manual scaling enable
//   0x70-73,0xA2  -- scaling & DCW control registers
//   0x3A TSLB     -- output sequence (UV order, line buffer auto-window)
//   0x3D COM13    -- gamma enable / UV saturation auto-adjust
//   0x1E MVFP     -- mirror / vertical flip
//   0x13 COM8     -- AGC / AWB / AEC enables
//   0x00 GAIN, 0x10 AECH -- read-only initialisation
//   0x4F-0x54 MTX1-MTX6  -- colour-correction matrix coefficients
//   0x58 MTXS, 0x41 COM16, 0xB0 (rsv), 0xCA (rsv) -- colour pipeline tuning
//   0x09 COM2     -- common-2  (output drive strength)
//   0x6A GGAIN, 0x01 BLUE, 0x02 RED  -- AWB pre-gains
//   0x6F AWBC1, 0x43-0x48 AWB1-AWB6  -- AWB control thresholds
//
// TIMING REQUIREMENTS
// -------------------
//   RESET_HOLD_MS  =  5 ms : hold cam_rst_n low after FPGA reset
//   POST_RESET_MS  = 10 ms : settle time after the SOFT (SCCB) reset
//   POST_INIT_MS   = 300 ms: let AEC/AWB converge before unblanking
// =============================================================================

module ov7670_init (
    input wire clk,  // 100 MHz system clock
    input wire rst,  // synchronous reset, active high

    // ── Hardware-side pins to the camera ────────────────────────────────────
    output reg cam_rst_n,  // OV7670 RESET#  (active LOW)
    output reg cam_pwdn,   // OV7670 PWDN    (active HIGH); held LOW always

    // ── SCCB-master request interface ───────────────────────────────────────
    output reg        sccb_start,  // 1-clk pulse: kick off a transaction
    output reg  [7:0] sccb_addr,   // slave write address (0x42 for OV7670)
    output reg  [7:0] sccb_reg,    // register sub-address
    output reg  [7:0] sccb_data,   // data byte to write
    input  wire       sccb_done,   // 1-clk pulse from sccb_master = finished
    input  wire       sccb_busy,   // HIGH while sccb_master is transmitting

    // ── Status ──────────────────────────────────────────────────────────────
    output reg done_o  // HIGH and held once the camera is ready
);

    // -------------------------------------------------------------------------
    // Timing constants: scale milliseconds into 100-MHz cycle counts
    // -------------------------------------------------------------------------
    localparam CLK_MHZ = 100;  // system clock in MHz
    localparam RESET_HOLD_MS = 5;  // HW reset pulse width
    localparam POST_RESET_MS = 10;  // settle after SW reset
    localparam POST_INIT_MS = 300;  // AEC/AWB convergence

    localparam RESET_HOLD_CYC = RESET_HOLD_MS * CLK_MHZ * 1000;
    localparam POST_RESET_CYC = POST_RESET_MS * CLK_MHZ * 1000;
    localparam POST_INIT_CYC = POST_INIT_MS * CLK_MHZ * 1000;

    // 7-bit OV7670 SCCB ID = 0x21, with R/W bit = 0 (write) → 0x42
    localparam OV7670_WRITE_ADDR = 8'h42;

    // Depth of the init ROM (must be >= number of entries below + the FFFF
    // sentinel; padded out for safety).
    localparam ROM_DEPTH = 48;

    // -------------------------------------------------------------------------
    // Init ROM -- one 16-bit entry per register write
    //   high byte = register sub-address
    //   low  byte = value to write
    //   0xFFFF    = end-of-table sentinel
    // -------------------------------------------------------------------------
    reg     [15:0] init_rom[0:ROM_DEPTH-1];

    integer        i;
    initial begin
        // ── Clock-rate control ────────────────────────────────────────────
        // 0x11 CLKRC = 0x80  --> use external XCLK directly (no prescaler).
        init_rom[0]  = {8'h11, 8'h80};

        // ── Output format ─────────────────────────────────────────────────
        init_rom[1]  = {8'h12, 8'h04};  // COM7  : RGB output, no test pattern
        init_rom[2]  = {8'h8C, 8'h00};  // RGB444 disabled (we will use RGB565)
        init_rom[3]  = {8'h40, 8'hD0};  // COM15 : full output range + RGB565

        // ── Window of Interest (WoI) ──────────────────────────────────────
        // These six registers tell the sensor which part of its array to
        // read out.  Without these the camera silently produces black frames
        // even though VSYNC/HREF/PCLK look fine on a scope.
        init_rom[4]  = {8'h17, 8'h13};  // HSTART  (high bits)
        init_rom[5]  = {8'h18, 8'h01};  // HSTOP   (high bits)
        init_rom[6]  = {8'h32, 8'hB6};  // HREF    (low bits of HSTART/HSTOP)
        init_rom[7]  = {8'h19, 8'h02};  // VSTART  (high bits)
        init_rom[8]  = {8'h1A, 8'h7A};  // VSTOP   (high bits)
        init_rom[9]  = {8'h03, 8'h0A};  // VREF    (low bits of VSTART/VSTOP)

        // ── Downscale to QVGA (320x240) ───────────────────────────────────
        // The OV7670 supports 2:1 horizontal/vertical downsizing via DCW.
        init_rom[10] = {8'h0C, 8'h08};  // COM3   : DCW enable
        init_rom[11] = {8'h3E, 8'h19};  // COM14  : PCLK div on, manual scaling
        init_rom[12] = {8'h70, 8'h3A};  // SCALING_XSC
        init_rom[13] = {8'h71, 8'h35};  // SCALING_YSC
        init_rom[14] = {8'h72, 8'h11};  // SCALING_DCWCTR    : 2x downsample H+V
        init_rom[15] = {8'h73, 8'hF1};  // SCALING_PCLK_DIV  : /2 PCLK
        init_rom[16] = {8'hA2, 8'h02};  // SCALING_PCLK_DELAY

        // ── Colour-pipeline tweaks ────────────────────────────────────────
        init_rom[17] = {8'h3A, 8'h0D};  // TSLB   : auto window, no UV swap
        init_rom[18] = {8'h3D, 8'h88};  // COM13  : gamma on, UV auto-adjust off
        init_rom[19] = {8'h1E, 8'h30};  // MVFP   : vertical flip + horiz mirror
                                        //  (OV7670 image is mirrored by default;
                                        //   this turns it the right way up.)

        // ── AGC / AWB / AEC enable ────────────────────────────────────────
        // 0xE7 = enable AGC, AWB, AEC, plus fast-band-filter and exposure
        //         step adjustment for faster convergence.
        init_rom[20] = {8'h13, 8'hE7};  // COM8
        init_rom[21] = {8'h00, 8'h00};  // GAIN   : start with 0, AGC will adjust
        init_rom[22] = {8'h10, 8'h00};  // AECH   : exposure starts at 0

        // ── Colour-correction matrix (CCM) ────────────────────────────────
        // Empirically tuned to reduce the OV7670's natural green tint.
        init_rom[23] = {8'h4F, 8'hB3};  // MTX1
        init_rom[24] = {8'h50, 8'hB3};  // MTX2
        init_rom[25] = {8'h51, 8'h00};  // MTX3
        init_rom[26] = {8'h52, 8'h3D};  // MTX4
        init_rom[27] = {8'h53, 8'hA7};  // MTX5
        init_rom[28] = {8'h54, 8'hE4};  // MTX6  : more blue contribution
        init_rom[29] = {8'h58, 8'h9E};  // MTXS  : matrix sign bits
        init_rom[30] = {8'h41, 8'h08};  // COM16
        init_rom[31] = {8'hB0, 8'h84};  // reserved
        init_rom[32] = {8'hCA, 8'hC8};  // reserved

        init_rom[33] = {8'h09, 8'h02};  // COM2  : 2x output drive strength

        // ── AWB pre-gains (extra fix for green dominance) ─────────────────
        init_rom[34] = {8'h6A, 8'h40};  // GGAIN
        init_rom[35] = {8'h01, 8'h40};  // BLUE pre-gain (boost blue)
        init_rom[36] = {8'h02, 8'h60};  // RED  pre-gain (boost red)
        init_rom[37] = {8'h13, 8'hE7};  // COM8 again to re-arm AWB after changes
        init_rom[38] = {8'h6F, 8'h9F};  // AWBC1
        init_rom[39] = {8'h43, 8'h0A};  // AWB1
        init_rom[40] = {8'h44, 8'hF0};  // AWB2
        init_rom[41] = {8'h45, 8'h34};  // AWB3
        init_rom[42] = {8'h46, 8'h58};  // AWB4
        init_rom[43] = {8'h47, 8'h28};  // AWB5
        init_rom[44] = {8'h48, 8'h3A};  // AWB6

        // ── End-of-table sentinel ────────────────────────────────────────
        init_rom[45] = 16'hFFFF;
        // Pad unused entries so simulation never reads X
        for (i = 46; i < ROM_DEPTH; i = i + 1) init_rom[i] = 16'hFFFF;
    end

    // -------------------------------------------------------------------------
    // State machine
    //
    //   S_IDLE          -- initial state, falls straight through
    //   S_RESET_HOLD    -- hold cam_rst_n low for 5 ms after reset
    //   S_SW_RESET      -- issue an SCCB write "COM7 = 0x80" (software reset)
    //   S_SW_RESET_WAIT -- wait 10 ms after the software reset completes
    //   S_WRITE_REG     -- launch an SCCB write for the current ROM entry
    //   S_WAIT_DONE     -- wait for sccb_done pulse from sccb_master
    //   S_NEXT_REG      -- advance ROM pointer and loop back to S_WRITE_REG
    //   S_POST_INIT     -- wait 300 ms for AEC/AWB to settle
    //   S_DONE          -- final state: assert done_o and hold forever
    // -------------------------------------------------------------------------
    localparam [3:0]
        S_IDLE          = 4'd0,
        S_RESET_HOLD    = 4'd1,
        S_SW_RESET      = 4'd2,
        S_SW_RESET_WAIT = 4'd3,
        S_WRITE_REG     = 4'd4,
        S_WAIT_DONE     = 4'd5,
        S_NEXT_REG      = 4'd6,
        S_POST_INIT     = 4'd7,
        S_DONE          = 4'd8;

    reg [ 3:0] state;
    reg [25:0] delay_cnt;  // generic delay counter, 26 bits = ~670 ms @100 MHz
    reg [ 5:0] rom_idx;  // current entry inside init_rom

    always @(posedge clk) begin
        if (rst) begin
            // ── Safe synchronous reset ──────────────────────────────────
            state      <= S_IDLE;
            cam_rst_n  <= 1'b0;  // keep camera asserted in reset
            cam_pwdn   <= 1'b0;  // not in power-down
            sccb_start <= 1'b0;
            sccb_addr  <= 8'h0;
            sccb_reg   <= 8'h0;
            sccb_data  <= 8'h0;
            done_o     <= 1'b0;
            delay_cnt  <= 26'd0;
            rom_idx    <= 6'd0;
        end else begin
            // sccb_start is a 1-clock pulse -- default it low every cycle and
            // pulse it high only inside S_SW_RESET / S_WRITE_REG.
            sccb_start <= 1'b0;

            case (state)
                // ───────────────────────────────────────────────────────────
                // Power-on: drop into RESET_HOLD with cam_rst_n still low.
                S_IDLE: begin
                    cam_rst_n <= 1'b0;
                    cam_pwdn  <= 1'b0;
                    delay_cnt <= 26'd0;
                    state     <= S_RESET_HOLD;
                end

                // ───────────────────────────────────────────────────────────
                // Hold cam_rst_n LOW for RESET_HOLD_MS, then release it.
                S_RESET_HOLD: begin
                    cam_rst_n <= 1'b0;
                    if (delay_cnt == RESET_HOLD_CYC - 1) begin
                        cam_rst_n <= 1'b1;  // release reset
                        delay_cnt <= 26'd0;
                        state     <= S_SW_RESET;
                    end else delay_cnt <= delay_cnt + 1;
                end

                // ───────────────────────────────────────────────────────────
                // Software reset: write 0x80 to register 0x12 (COM7).
                // This makes the OV7670 reset all of its internal registers
                // to default values, so the next writes go to a clean state.
                S_SW_RESET: begin
                    if (!sccb_busy) begin
                        sccb_start <= 1'b1;
                        sccb_addr  <= OV7670_WRITE_ADDR;
                        sccb_reg   <= 8'h12;  // COM7
                        sccb_data  <= 8'h80;  // soft reset bit
                        state      <= S_SW_RESET_WAIT;
                        delay_cnt  <= 26'd0;
                    end
                end

                // ───────────────────────────────────────────────────────────
                // Wait for SCCB to finish, then idle for POST_RESET_MS.
                // delay_cnt is reset on sccb_done so the 10 ms timer starts
                // AFTER the write completes, not before.
                S_SW_RESET_WAIT: begin
                    if (sccb_done) delay_cnt <= 26'd0;
                    if (!sccb_busy && delay_cnt == POST_RESET_CYC - 1) begin
                        rom_idx <= 6'd0;
                        state   <= S_WRITE_REG;
                    end else delay_cnt <= delay_cnt + 1;
                end

                // ───────────────────────────────────────────────────────────
                // Push one register from init_rom.  When we hit the FFFF
                // sentinel we are done writing -- go let AWB settle.
                S_WRITE_REG: begin
                    if (init_rom[rom_idx] == 16'hFFFF) begin
                        delay_cnt <= 26'd0;
                        state     <= S_POST_INIT;
                    end else if (!sccb_busy) begin
                        sccb_start <= 1'b1;
                        sccb_addr  <= OV7670_WRITE_ADDR;
                        sccb_reg   <= init_rom[rom_idx][15:8];  // high byte
                        sccb_data  <= init_rom[rom_idx][7:0];  // low  byte
                        state      <= S_WAIT_DONE;
                    end
                end

                // ───────────────────────────────────────────────────────────
                // Block until sccb_master signals the transaction is finished.
                S_WAIT_DONE: begin
                    if (sccb_done) state <= S_NEXT_REG;
                end

                // ───────────────────────────────────────────────────────────
                // Advance to the next ROM entry and loop.
                S_NEXT_REG: begin
                    rom_idx <= rom_idx + 1;
                    state   <= S_WRITE_REG;
                end

                // ───────────────────────────────────────────────────────────
                // Give the sensor 300 ms for AEC/AWB to converge before we
                // declare the camera "ready" and allow pixel capture to begin.
                S_POST_INIT: begin
                    if (delay_cnt == POST_INIT_CYC - 1) state <= S_DONE;
                    else delay_cnt <= delay_cnt + 1;
                end

                // ───────────────────────────────────────────────────────────
                // Camera ready -- assert and hold done_o.
                S_DONE: done_o <= 1'b1;

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
