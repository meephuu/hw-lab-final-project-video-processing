// =============================================================================
// tb_sccb_master.v -- Testbench for sccb_master (3-phase SCCB write)
// -----------------------------------------------------------------------------
// Acts as a silent "slave + bus monitor" that:
//   1. Issues an SCCB transaction via start_i / addr_i / reg_i / data_i.
//   2. Watches the SIO_C / SIO_D pins for the START condition.
//   3. Captures 27 data bits MSB-first on every rising edge of SIO_C.
//   4. Detects the STOP condition.
//   5. Compares the captured 3 bytes against what was issued.
//   6. Confirms that busy_o goes HIGH for the duration and done_o pulses
//      exactly once at the end.
//
// Because QUARTER_PERIOD is fairly slow (125 system cycles at 100 MHz),
// we override the divider with a short value during simulation so the TB
// finishes in well under a millisecond.
//
//   CLK_FREQ  = 10 MHz, SCCB_FREQ = 1 MHz  →  QUARTER_PERIOD = 2 cycles
//   Each SCCB bit  = 4 * 2 = 8 system cycles  (= 800 ns at 10 MHz)
//   Total 27-bit write ≈ 27 * 0.8 µs + START + STOP + GAP ≈ 30 µs
// =============================================================================

`timescale 1ns / 1ps

module tb_sccb_master;

    // ── DUT I/O ────────────────────────────────────────────────────────────
    reg         clk = 0;
    reg         rst = 1;
    reg         start_i = 0;
    reg  [7:0]  addr_i  = 0;
    reg  [7:0]  reg_i   = 0;
    reg  [7:0]  data_i  = 0;
    wire        done_o;
    wire        busy_o;
    wire        sio_c;
    wire        sio_d;

    // Speed up simulation by overriding the SCCB divider params.
    // 10 MHz / (1 MHz * 4) = 2.5 → 2 (will give a slightly faster SCCB rate;
    // exact frequency does not matter for the protocol check).
    sccb_master #(
        .CLK_FREQ (10_000_000),
        .SCCB_FREQ ( 1_000_000)
    ) dut (
        .clk     (clk),
        .rst     (rst),
        .start_i (start_i),
        .addr_i  (addr_i),
        .reg_i   (reg_i),
        .data_i  (data_i),
        .done_o  (done_o),
        .busy_o  (busy_o),
        .sio_c   (sio_c),
        .sio_d   (sio_d)
    );

    // 10 MHz system clock: period = 100 ns
    always #50 clk = ~clk;

    // =========================================================================
    // SCCB BUS MONITOR
    //
    //   START : SIO_D falls while SIO_C is HIGH
    //   bits  : SIO_D is captured on every rising edge of SIO_C
    //   STOP  : SIO_D rises while SIO_C is HIGH
    //
    // We accumulate up to 27 captured bits per transaction.  After the STOP
    // condition fires the testbench compares those bits against the expected
    // 27-bit payload  { addr_i, 1'b1, reg_i, 1'b1, data_i, 1'b1 }.
    // =========================================================================
    reg [26:0] captured;
    integer    bit_idx;     // 0..26 — number of bits captured so far
    reg        in_xact;     // 1 while between START and STOP
    reg        prev_sio_c;
    reg        prev_sio_d;

    initial begin
        captured   = 27'd0;
        bit_idx    = 0;
        in_xact    = 1'b0;
        prev_sio_c = 1'b1;
        prev_sio_d = 1'b1;
    end

    always @(posedge clk) begin
        // ── Detect START ─ SIO_D falling while SIO_C is HIGH ───────────
        if (sio_c == 1'b1 && prev_sio_d == 1'b1 && sio_d == 1'b0) begin
            in_xact  <= 1'b1;
            bit_idx  <= 0;
            captured <= 27'd0;
            $display("[%0t] BUS  START detected", $time);
        end

        // ── Capture a bit on every rising edge of SIO_C while in xact ─
        if (in_xact && prev_sio_c == 1'b0 && sio_c == 1'b1) begin
            if (bit_idx < 27) begin
                captured <= {captured[25:0], sio_d};
                bit_idx  <= bit_idx + 1;
            end
        end

        // ── Detect STOP ─ SIO_D rising while SIO_C is HIGH ─────────────
        // (Only valid while we are in a transaction.)
        if (in_xact && sio_c == 1'b1 && prev_sio_d == 1'b0 && sio_d == 1'b1) begin
            in_xact <= 1'b0;
            $display("[%0t] BUS  STOP detected, %0d bits captured = %h",
                     $time, bit_idx, captured);
        end

        prev_sio_c <= sio_c;
        prev_sio_d <= sio_d;
    end

    // =========================================================================
    // SCOREBOARD
    // =========================================================================
    integer errors = 0;
    integer checks = 0;
    integer done_pulses = 0;
    reg     saw_busy;
    reg     all_pass;

    // Watch done_o pulse count
    always @(posedge clk) if (!rst && done_o) done_pulses <= done_pulses + 1;

    // Watch busy_o asserted
    always @(posedge clk) if (!rst && busy_o) saw_busy <= 1'b1;

    // Drive one transaction and check the captured bit-stream
    task run_xact(input [7:0] a, input [7:0] r, input [7:0] d);
        reg [26:0] expected;
        integer    waited;
        begin
            expected = {a, 1'b1, r, 1'b1, d, 1'b1};
            $display("--- xact: addr=%h reg=%h data=%h  expected=%b ---",
                     a, r, d, expected);

            saw_busy    = 1'b0;
            done_pulses = 0;
            bit_idx     = 0;
            captured    = 27'd0;
            in_xact     = 1'b0;

            @(posedge clk);
            addr_i  <= a;
            reg_i   <= r;
            data_i  <= d;
            start_i <= 1'b1;
            @(posedge clk);
            start_i <= 1'b0;

            // Wait for done_o (with timeout)
            waited = 0;
            while (done_pulses == 0 && waited < 5000) begin
                @(posedge clk);
                waited = waited + 1;
            end

            checks = checks + 1;
            if (done_pulses != 1) begin
                $display("FAIL  done_o pulses=%0d (expected 1)", done_pulses);
                errors = errors + 1;
            end else $display("PASS  done_o pulsed exactly once");

            checks = checks + 1;
            if (!saw_busy) begin
                $display("FAIL  busy_o was never observed HIGH");
                errors = errors + 1;
            end else $display("PASS  busy_o went HIGH during transaction");

            checks = checks + 1;
            if (bit_idx != 27) begin
                $display("FAIL  captured %0d bits (expected 27)", bit_idx);
                errors = errors + 1;
            end else $display("PASS  exactly 27 bits captured");

            checks = checks + 1;
            if (captured !== expected) begin
                $display("FAIL  bit-stream mismatch:");
                $display("        got      = %b", captured);
                $display("        expected = %b", expected);
                errors = errors + 1;
            end else begin
                $display("PASS  bit-stream matches expected payload");
                // Also break it down for the wave-viewer log
                $display("       phase1 (addr+0) = %h_%b", captured[26:19], captured[18]);
                $display("       phase2 (reg +0) = %h_%b", captured[17:10], captured[ 9]);
                $display("       phase3 (data+0) = %h_%b", captured[ 8: 1], captured[ 0]);
            end

            // Bus must return to idle (both lines HIGH)
            checks = checks + 1;
            @(posedge clk);
            if (sio_c !== 1'b1 || sio_d !== 1'b1) begin
                $display("FAIL  bus did not return idle (sio_c=%b sio_d=%b)",
                         sio_c, sio_d);
                errors = errors + 1;
            end else $display("PASS  bus idle (both lines HIGH) after STOP");
        end
    endtask

    initial begin
        $dumpfile("tb_sccb_master.vcd");
        $dumpvars(0, tb_sccb_master);

        $display("=========================================================");
        $display("  tb_sccb_master -- starting");
        $display("=========================================================");

        // Reset for several cycles
        repeat (10) @(posedge clk);
        rst <= 1'b0;
        repeat (5) @(posedge clk);

        // Initial bus must be IDLE (both HIGH)
        checks = checks + 1;
        if (sio_c !== 1'b1 || sio_d !== 1'b1) begin
            $display("FAIL  bus not idle after reset (c=%b d=%b)", sio_c, sio_d);
            errors = errors + 1;
        end else $display("PASS  bus idle after reset");

        // ── Transaction 1 : OV7670 soft-reset write (real-world example) ──
        // addr = 0x42 (OV7670 write), reg = 0x12 (COM7), data = 0x80 (soft rst)
        run_xact(8'h42, 8'h12, 8'h80);

        // ── Transaction 2 : Pattern with many transitions to stress the SDA
        run_xact(8'hAA, 8'h55, 8'hCC);

        // ── Transaction 3 : Edge-pattern bytes ─────────────────────────
        run_xact(8'h00, 8'hFF, 8'h00);

        // ── Transaction 4 : back-to-back after done_o ───────────────────
        run_xact(8'h42, 8'h11, 8'h80);   // CLKRC = 0x80

        // ── Summary ──────────────────────────────────────────────────────
        $display("=========================================================");
        if (errors == 0) begin
            $display("  RESULT : PASS   (%0d / %0d checks OK)", checks, checks);
            all_pass = 1'b1;
        end else begin
            $display("  RESULT : FAIL   (%0d errors / %0d checks)", errors, checks);
            all_pass = 1'b0;
        end
        $display("=========================================================");
        #100 $finish;
    end

    // Safety timeout
    initial begin
        #2_000_000;        // 2 ms simulated time
        $display("ERROR: timeout reached");
        $finish;
    end

endmodule
