// =============================================================================
// tb_vga_sync.v -- Testbench for vga_sync
// -----------------------------------------------------------------------------
// Verifies the 640x480 @ 60 Hz VGA timing generator:
//
//   ▸ Horizontal counter wraps at H_TOTAL  = 800
//   ▸ Vertical   counter wraps at V_TOTAL  = 525
//   ▸ HSYNC is LOW for exactly 96 pixel-clocks per line
//     (hcount in [656, 752))
//   ▸ VSYNC is LOW for exactly 2 lines per frame
//     (vcount in [490, 492))
//   ▸ `active` is HIGH only when hcount<640 AND vcount<480
//   ▸ col_addr = hcount/2     in 0..319
//     row_addr = vcount/2     in 0..239
//
// The TB drives a 25 MHz clock and lets the DUT run for slightly more than
// one full frame.  It then asserts each property by counting cycles.
// =============================================================================

`timescale 1ns / 1ps

module tb_vga_sync;

    // ── DUT I/O ────────────────────────────────────────────────────────────
    reg         clk_25m = 0;
    reg         rst     = 1;
    wire        hsync, vsync, active;
    wire [8:0]  col_addr;
    wire [7:0]  row_addr;
    wire [9:0]  hcount, vcount;

    vga_sync dut (
        .clk_25m (clk_25m),
        .rst     (rst),
        .hsync   (hsync),
        .vsync   (vsync),
        .active  (active),
        .col_addr(col_addr),
        .row_addr(row_addr),
        .hcount  (hcount),
        .vcount  (vcount)
    );

    // 25 MHz clock: period = 40 ns
    always #20 clk_25m = ~clk_25m;

    // ── Tally counters ─────────────────────────────────────────────────────
    integer hsync_low_per_line   = 0;     // measured pulse width of one HSYNC
    integer vsync_low_total      = 0;     // total cycles VSYNC was low in the frame
    integer active_high_total    = 0;     // total cycles active was HIGH in the frame
    integer errors               = 0;
    integer hmax_seen            = 0;     // largest hcount observed
    integer vmax_seen            = 0;     // largest vcount observed
    integer col_max_seen         = 0;     // largest col_addr while active
    integer row_max_seen         = 0;     // largest row_addr while active

    reg all_pass;

    // Useful constants (match those inside the DUT)
    localparam H_TOTAL     = 800;
    localparam V_TOTAL     = 525;
    localparam H_SYNC_LEN  = 96;
    localparam V_SYNC_LEN  = 2;
    localparam ACTIVE_PIX  = 640 * 480;

    initial begin
        $dumpfile("tb_vga_sync.vcd");
        $dumpvars(0, tb_vga_sync);

        $display("=========================================================");
        $display("  tb_vga_sync -- starting");
        $display("=========================================================");

        // Hold reset for a few cycles, then release.
        repeat (5) @(posedge clk_25m);
        rst <= 1'b0;
        @(posedge clk_25m);

        // ── Wait for the start of a frame (vcount=0, hcount=0) ────────────
        // This guarantees the per-frame counters start clean.
        wait (hcount == 0 && vcount == 0);
        @(posedge clk_25m);

        // ── Measure HSYNC pulse width for one specific line ──────────────
        // Wait until we are in line 100 (well outside vsync window).
        wait (vcount == 10'd100 && hcount == 10'd0);
        hsync_low_per_line = 0;
        while (vcount == 10'd100) begin
            @(posedge clk_25m);
            if (hsync == 1'b0) hsync_low_per_line = hsync_low_per_line + 1;
        end
        if (hsync_low_per_line != H_SYNC_LEN) begin
            $display("FAIL: HSYNC low for %0d cycles (expected %0d)",
                     hsync_low_per_line, H_SYNC_LEN);
            errors = errors + 1;
        end else begin
            $display("PASS: HSYNC LOW pulse = %0d pixel-clocks (line 100)",
                     hsync_low_per_line);
        end

        // ── Sweep one full frame counting VSYNC-low and active-high cycles
        // and tracking the maximum counter values reached. ───────────────
        wait (hcount == 10'd0 && vcount == 10'd0);
        vsync_low_total    = 0;
        active_high_total  = 0;
        hmax_seen          = 0;
        vmax_seen          = 0;
        col_max_seen       = 0;
        row_max_seen       = 0;

        // Capture exactly H_TOTAL * V_TOTAL = 420,000 cycles
        begin : frame_loop
            integer cyc;
            for (cyc = 0; cyc < H_TOTAL * V_TOTAL; cyc = cyc + 1) begin
                @(posedge clk_25m);
                if (vsync  == 1'b0) vsync_low_total   = vsync_low_total   + 1;
                if (active == 1'b1) begin
                    active_high_total = active_high_total + 1;
                    if (col_addr > col_max_seen) col_max_seen = col_addr;
                    if (row_addr > row_max_seen) row_max_seen = row_addr;
                end
                if (hcount > hmax_seen) hmax_seen = hcount;
                if (vcount > vmax_seen) vmax_seen = vcount;
            end
        end

        // ── Check VSYNC pulse width  (2 full lines = 1600 cycles) ────────
        if (vsync_low_total != V_SYNC_LEN * H_TOTAL) begin
            $display("FAIL: VSYNC LOW for %0d cycles (expected %0d)",
                     vsync_low_total, V_SYNC_LEN * H_TOTAL);
            errors = errors + 1;
        end else begin
            $display("PASS: VSYNC LOW pulse = %0d cycles = %0d lines",
                     vsync_low_total, vsync_low_total / H_TOTAL);
        end

        // ── Check total active pixels per frame  (640*480) ───────────────
        if (active_high_total != ACTIVE_PIX) begin
            $display("FAIL: 'active' high for %0d cycles (expected %0d)",
                     active_high_total, ACTIVE_PIX);
            errors = errors + 1;
        end else begin
            $display("PASS: 'active' high for %0d cycles = 640*480",
                     active_high_total);
        end

        // ── Check counter ranges ──────────────────────────────────────────
        if (hmax_seen != H_TOTAL - 1) begin
            $display("FAIL: hcount max = %0d (expected %0d)",
                     hmax_seen, H_TOTAL - 1);
            errors = errors + 1;
        end else begin
            $display("PASS: hcount max = %0d", hmax_seen);
        end

        if (vmax_seen != V_TOTAL - 1) begin
            $display("FAIL: vcount max = %0d (expected %0d)",
                     vmax_seen, V_TOTAL - 1);
            errors = errors + 1;
        end else begin
            $display("PASS: vcount max = %0d", vmax_seen);
        end

        // ── Frame-buffer address range  (col 0..319, row 0..239) ─────────
        if (col_max_seen != 319) begin
            $display("FAIL: col_addr max while active = %0d (expected 319)",
                     col_max_seen);
            errors = errors + 1;
        end else begin
            $display("PASS: col_addr max = %0d", col_max_seen);
        end
        if (row_max_seen != 239) begin
            $display("FAIL: row_addr max while active = %0d (expected 239)",
                     row_max_seen);
            errors = errors + 1;
        end else begin
            $display("PASS: row_addr max = %0d", row_max_seen);
        end

        // ── Summary ──────────────────────────────────────────────────────
        $display("=========================================================");
        if (errors == 0) begin
            $display("  RESULT : PASS   (all checks succeeded)");
            all_pass = 1'b1;
        end else begin
            $display("  RESULT : FAIL   (%0d errors)", errors);
            all_pass = 1'b0;
        end
        $display("=========================================================");
        $finish;
    end

    // ── Safety timeout (must exceed two full frames = 33.6 ms) ─────────────
    initial begin
        #50_000_000;     // 50 ms simulated time
        $display("ERROR: timeout reached before TB finished");
        $finish;
    end

endmodule
