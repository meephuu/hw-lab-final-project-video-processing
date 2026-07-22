// =============================================================================
// vga_sync.v  --  VGA Sync Controller
// Target : Basys 3 (Artix-7), 25 MHz pixel-clock input
//
// PURPOSE
// -------
// Generates standard 640x480 @ 60 Hz VGA timing signals (HSYNC, VSYNC, and
// the active-window flag) and also produces the frame-buffer read address
// for a 320x240 image displayed via 2:1 pixel-doubling.
//
// VGA STANDARD TIMING  (industry-standard 640x480 @ 60 Hz)
// --------------------------------------------------------
//   Pixel clock : 25.175 MHz nominal — we use 25 MHz from the MMCM, which
//                 is close enough (≈0.7% slow) for any modern monitor to
//                 lock on without complaint.
//
//   ┌─────────────────────────────────────────────────────────────────────┐
//   │ Horizontal (per line, in pixel-clock cycles)                        │
//   │   Visible : 640    Front porch:  16    Sync:  96    Back porch: 48 │
//   │   Total   : 800   (800 cycles × 25 MHz = 32 µs per line)            │
//   ├─────────────────────────────────────────────────────────────────────┤
//   │ Vertical   (per frame, in whole lines)                              │
//   │   Visible : 480    Front porch:  10    Sync:   2    Back porch: 33 │
//   │   Total   : 525   (525 lines × 32 µs ≈ 16.8 ms = 60 Hz refresh)     │
//   └─────────────────────────────────────────────────────────────────────┘
//
//   Both HSYNC and VSYNC are ACTIVE LOW per the VGA standard.
//
// 320x240 DISPLAY VIA PIXEL DOUBLING
// ----------------------------------
//   Since our frame buffer is 320x240 but the VGA timing is 640x480, we
//   display each stored pixel twice horizontally AND twice vertically:
//
//        col_addr = hcount[9:1]   ←  hcount / 2,  range 0..319
//        row_addr = vcount[9:1]   ←  vcount / 2,  range 0..239
//
//   The image fills the entire 640x480 screen with each frame-buffer pixel
//   shown as a 2x2 block.
// =============================================================================

module vga_sync (
    input wire clk_25m,  // 25 MHz pixel clock (from MMCM)
    input wire rst,      // synchronous reset, active high

    // ── VGA timing outputs (drive the VGA connector directly) ───────────
    output reg  hsync,  // horizontal sync, active LOW
    output reg  vsync,  // vertical   sync, active LOW
    output wire active, // HIGH whenever inside the 640x480 visible region

    // ── Frame-buffer address outputs (320x240 with pixel doubling) ──────
    output wire [8:0] col_addr,  // 0..319
    output wire [7:0] row_addr,  // 0..239

    // ── Raw counters (exposed for testbenches & test patterns) ──────────
    output wire [9:0] hcount,  // 0..799 horizontal pixel counter
    output wire [9:0] vcount   // 0..524 vertical   line  counter
);

    // -------------------------------------------------------------------------
    // Horizontal timing parameters (units = pixel-clock cycles)
    // -------------------------------------------------------------------------
    localparam H_ACTIVE = 640;
    localparam H_FRONT_PORCH = 16;
    localparam H_SYNC_WIDTH = 96;
    localparam H_BACK_PORCH = 48;
    localparam H_TOTAL = H_ACTIVE + H_FRONT_PORCH + H_SYNC_WIDTH + H_BACK_PORCH;  // 800

    // Counter values that bracket the HSYNC pulse:
    //   hsync = LOW for hcount in [H_SYNC_START, H_SYNC_END)
    localparam H_SYNC_START = H_ACTIVE + H_FRONT_PORCH;  // 656
    localparam H_SYNC_END = H_ACTIVE + H_FRONT_PORCH + H_SYNC_WIDTH;  // 752

    // -------------------------------------------------------------------------
    // Vertical timing parameters (units = whole lines)
    // -------------------------------------------------------------------------
    localparam V_ACTIVE = 480;
    localparam V_FRONT_PORCH = 10;
    localparam V_SYNC_WIDTH = 2;
    localparam V_BACK_PORCH = 33;
    localparam V_TOTAL = V_ACTIVE + V_FRONT_PORCH + V_SYNC_WIDTH + V_BACK_PORCH;  // 525

    localparam V_SYNC_START = V_ACTIVE + V_FRONT_PORCH;  // 490
    localparam V_SYNC_END = V_ACTIVE + V_FRONT_PORCH + V_SYNC_WIDTH;  // 492

    // -------------------------------------------------------------------------
    // Counters
    //   h_cnt  -- increments every pixel clock, wraps at H_TOTAL
    //   v_cnt  -- increments once per line, wraps at V_TOTAL
    // -------------------------------------------------------------------------
    reg [9:0] h_cnt = 0;
    reg [9:0] v_cnt = 0;

    // Horizontal counter: 0 .. H_TOTAL-1, then back to 0
    always @(posedge clk_25m) begin
        if (rst) h_cnt <= 0;
        else if (h_cnt == H_TOTAL - 1) h_cnt <= 0;
        else h_cnt <= h_cnt + 1;
    end

    // Vertical counter: increments only at the end of each horizontal line
    always @(posedge clk_25m) begin
        if (rst) begin
            v_cnt <= 0;
        end else if (h_cnt == H_TOTAL - 1) begin
            if (v_cnt == V_TOTAL - 1) v_cnt <= 0;
            else v_cnt <= v_cnt + 1;
        end
    end

    // -------------------------------------------------------------------------
    // Sync-signal generation -- ACTIVE LOW per VGA standard.
    // Registered (not combinational) so the outputs are glitch-free.
    // -------------------------------------------------------------------------
    always @(posedge clk_25m) begin
        if (rst) begin
            hsync <= 1'b1;
            vsync <= 1'b1;
        end else begin
            // hsync LOW only during the sync-pulse window
            hsync <= ~((h_cnt >= H_SYNC_START) && (h_cnt < H_SYNC_END));
            // vsync LOW only during the sync-pulse window
            vsync <= ~((v_cnt >= V_SYNC_START) && (v_cnt < V_SYNC_END));
        end
    end

    // -------------------------------------------------------------------------
    // Active-window flag.  VGA monitors require RGB to be 0 outside this
    // window or they may lose lock; project_top uses this signal to gate
    // the RGB outputs to black during sync/porch periods.
    // -------------------------------------------------------------------------
    assign active   = (h_cnt < H_ACTIVE) && (v_cnt < V_ACTIVE);

    // -------------------------------------------------------------------------
    // Raw counters -- exposed for testbenches and on-chip test-pattern logic.
    // -------------------------------------------------------------------------
    assign hcount   = h_cnt;
    assign vcount   = v_cnt;

    // -------------------------------------------------------------------------
    // Frame-buffer read address (320x240 with 2:1 pixel doubling).
    //   col_addr = hcount / 2  →  0..319
    //   row_addr = vcount / 2  →  0..239
    // Only valid while `active` is HIGH.
    // -------------------------------------------------------------------------
    assign col_addr = h_cnt[9:1];  // right-shift by 1 = divide by 2
    assign row_addr = v_cnt[9:1];

endmodule
