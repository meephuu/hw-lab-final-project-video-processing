// =============================================================================
// tb_ov7670_init.v -- Testbench for ov7670_init
// -----------------------------------------------------------------------------
// Verifies the OV7670 power-up / register-write sequencer at the
// transaction level.  Because the real module waits 5 ms + 10 ms + 300 ms of
// "delay_cnt", which would be hundreds of millions of simulation cycles, this
// testbench uses force/release statements to shortcut those waits.
//
// Stubs / model:
//   • A simple `sccb_master` behavioural stub is provided that, on every
//     start pulse, captures (addr, reg, data) into a queue and pulses
//     sccb_done a few cycles later.
//   • busy_o stays HIGH between start and done.
//
// Checks:
//   1. cam_rst_n is asserted LOW immediately after reset, then released HIGH
//      after the RESET_HOLD timer expires.
//   2. The first SCCB write after reset is COM7 = 0x80 (software reset),
//      i.e. addr=0x42, reg=0x12, data=0x80.
//   3. The expected init-rom register sequence is then written in order.
//      (We confirm a handful of representative entries, not all 45.)
//   4. After the FFFF sentinel, the FSM enters S_POST_INIT, then S_DONE,
//      and done_o is held HIGH afterwards.
// =============================================================================

`timescale 1ns / 1ps

module tb_ov7670_init;

    // ── DUT I/O ────────────────────────────────────────────────────────────
    reg         clk = 0;
    reg         rst = 1;
    wire        cam_rst_n;
    wire        cam_pwdn;
    wire        sccb_start;
    wire [7:0]  sccb_addr;
    wire [7:0]  sccb_reg;
    wire [7:0]  sccb_data;
    reg         sccb_done = 0;
    reg         sccb_busy = 0;
    wire        done_o;

    // 100 MHz system clock (period 10 ns)
    always #5 clk = ~clk;

    ov7670_init dut (
        .clk        (clk),
        .rst        (rst),
        .cam_rst_n  (cam_rst_n),
        .cam_pwdn   (cam_pwdn),
        .sccb_start (sccb_start),
        .sccb_addr  (sccb_addr),
        .sccb_reg   (sccb_reg),
        .sccb_data  (sccb_data),
        .sccb_done  (sccb_done),
        .sccb_busy  (sccb_busy),
        .done_o     (done_o)
    );

    // =========================================================================
    // SCCB master STUB
    // ----------------
    // When sccb_start pulses, latch (addr, reg, data) and start a short
    // simulated transaction: hold busy HIGH for ~10 clocks then pulse done.
    // =========================================================================
    reg [7:0] cap_addr [0:127];
    reg [7:0] cap_reg  [0:127];
    reg [7:0] cap_data [0:127];
    integer   cap_n;
    integer   busy_cycles;
    initial begin
        cap_n        = 0;
        busy_cycles  = 0;
        sccb_busy    = 0;
        sccb_done    = 0;
    end

    always @(posedge clk) begin
        if (rst) begin
            cap_n       <= 0;
            sccb_busy   <= 0;
            sccb_done   <= 0;
            busy_cycles <= 0;
        end else begin
            sccb_done <= 1'b0;     // default low

            if (sccb_start && !sccb_busy) begin
                // Capture the request
                cap_addr[cap_n] <= sccb_addr;
                cap_reg [cap_n] <= sccb_reg;
                cap_data[cap_n] <= sccb_data;
                cap_n           <= cap_n + 1;
                sccb_busy       <= 1'b1;
                busy_cycles     <= 0;
            end else if (sccb_busy) begin
                busy_cycles <= busy_cycles + 1;
                if (busy_cycles == 9) begin     // ~10 cycles busy
                    sccb_busy <= 1'b0;
                    sccb_done <= 1'b1;
                end
            end
        end
    end

    // =========================================================================
    // Delay shortener
    //
    // The DUT has three "millisecond timers" that compare delay_cnt against
    // very large constants (RESET_HOLD_CYC=500_000, POST_RESET_CYC=1_000_000,
    // POST_INIT_CYC=30_000_000 at 100 MHz).  We don't want to wait 320 ms in
    // simulation.  Whenever the DUT is sitting in one of those states we use
    // a `force` to drive delay_cnt up to (terminal-1) so the very next clock
    // edge advances to the next state.  We then `release` so the DUT can
    // reset delay_cnt to 0 when it leaves the state.
    //
    // State codes (must match the DUT):
    //   S_RESET_HOLD    = 1   (uses RESET_HOLD_CYC)
    //   S_SW_RESET_WAIT = 3   (uses POST_RESET_CYC)
    //   S_POST_INIT     = 7   (uses POST_INIT_CYC)
    // =========================================================================
    localparam RESET_HOLD_CYC = 5  * 100 * 1000;       // 500,000
    localparam POST_RESET_CYC = 10 * 100 * 1000;       // 1,000,000
    localparam POST_INIT_CYC  = 300 * 100 * 1000;      // 30,000,000

    reg [3:0] prev_state;
    always @(posedge clk) prev_state <= dut.state;

    // Whenever we see the DUT enter one of the long-wait states, force its
    // delay_cnt to the terminal value so the next clock edge triggers the
    // state transition.  When the DUT leaves the state, release the override.
    always @(*) begin
        if (!rst) begin
            case (dut.state)
                4'd1: force dut.delay_cnt = RESET_HOLD_CYC - 1;
                4'd3: force dut.delay_cnt = POST_RESET_CYC - 1;
                4'd7: force dut.delay_cnt = POST_INIT_CYC  - 1;
                default: release dut.delay_cnt;
            endcase
        end else begin
            release dut.delay_cnt;
        end
    end

    // ── Scoreboard ─────────────────────────────────────────────────────────
    integer errors = 0;
    integer checks = 0;
    reg     all_pass;
    reg     saw_cam_rst_low;
    reg     saw_cam_rst_release;

    // Monitor cam_rst_n behaviour
    always @(posedge clk) begin
        if (rst) begin
            saw_cam_rst_low     <= 1'b0;
            saw_cam_rst_release <= 1'b0;
        end else begin
            if (cam_rst_n == 1'b0)               saw_cam_rst_low     <= 1'b1;
            if (saw_cam_rst_low && cam_rst_n)    saw_cam_rst_release <= 1'b1;
        end
    end

    // ── Check helpers ──────────────────────────────────────────────────────
    task check_write(input integer idx,
                     input [7:0] e_addr, input [7:0] e_reg, input [7:0] e_data,
                     input [255:0] label);
        begin
            checks = checks + 1;
            if (cap_addr[idx] !== e_addr || cap_reg[idx] !== e_reg
                || cap_data[idx] !== e_data) begin
                $display("FAIL  [%0d] %0s : got (%h,%h,%h) exp (%h,%h,%h)",
                         idx, label, cap_addr[idx], cap_reg[idx], cap_data[idx],
                         e_addr, e_reg, e_data);
                errors = errors + 1;
            end else begin
                $display("PASS  [%0d] %0s : %h %h %h",
                         idx, label, cap_addr[idx], cap_reg[idx], cap_data[idx]);
            end
        end
    endtask

    initial begin
        $dumpfile("tb_ov7670_init.vcd");
        $dumpvars(0, tb_ov7670_init);

        $display("=========================================================");
        $display("  tb_ov7670_init -- starting");
        $display("=========================================================");

        // Drive reset for several cycles
        rst = 1'b1;
        repeat (20) @(posedge clk);
        rst <= 1'b0;
        @(posedge clk);

        // Wait until the DUT finishes the entire init sequence (done_o HIGH).
        // With our shortening this should take well under 1 ms simulated.
        wait (done_o == 1'b1);
        repeat (20) @(posedge clk);

        $display("--- DUT reached DONE state after %0d SCCB writes ---", cap_n);

        // ── Check 1: cam_rst_n went LOW then released HIGH ──────────────
        checks = checks + 1;
        if (!saw_cam_rst_low) begin
            $display("FAIL  cam_rst_n never went LOW");
            errors = errors + 1;
        end else $display("PASS  cam_rst_n driven LOW");
        checks = checks + 1;
        if (!saw_cam_rst_release) begin
            $display("FAIL  cam_rst_n never released HIGH");
            errors = errors + 1;
        end else $display("PASS  cam_rst_n released HIGH");

        // ── Check 2: cam_pwdn must always stay LOW ─────────────────────
        checks = checks + 1;
        if (cam_pwdn !== 1'b0) begin
            $display("FAIL  cam_pwdn = %b (expected 0)", cam_pwdn);
            errors = errors + 1;
        end else $display("PASS  cam_pwdn held LOW");

        // ── Check 3: First write must be soft-reset COM7 = 0x80 ────────
        check_write(0, 8'h42, 8'h12, 8'h80, "soft reset COM7 <= 0x80");

        // ── Check 4: Subsequent writes match the init ROM ──────────────
        // The ROM in ov7670_init starts at idx 0 with {0x11, 0x80}, so
        // cap_addr[1] (the first non-soft-reset write) should be (0x42, 0x11, 0x80).
        check_write( 1, 8'h42, 8'h11, 8'h80, "CLKRC = 0x80");
        check_write( 2, 8'h42, 8'h12, 8'h04, "COM7 = 0x04 (RGB)");
        check_write( 3, 8'h42, 8'h8C, 8'h00, "RGB444 disable");
        check_write( 4, 8'h42, 8'h40, 8'hD0, "COM15 = 0xD0 (RGB565)");
        check_write(11, 8'h42, 8'h0C, 8'h08, "COM3 = 0x08 (DCW)");
        check_write(12, 8'h42, 8'h3E, 8'h19, "COM14 manual scaling");
        check_write(15, 8'h42, 8'h72, 8'h11, "DCWCTR 2x H+V");
        check_write(21, 8'h42, 8'h13, 8'hE7, "COM8 AGC/AWB/AEC en");

        // ── Check 5: number of writes equals soft-reset + 45 ROM entries
        checks = checks + 1;
        if (cap_n != 46) begin
            $display("FAIL  total writes = %0d (expected 46 = 1 soft reset + 45 ROM)",
                     cap_n);
            errors = errors + 1;
        end else $display("PASS  total writes = %0d", cap_n);

        // ── Check 6: done_o stays HIGH ──────────────────────────────────
        repeat (100) @(posedge clk);
        checks = checks + 1;
        if (done_o !== 1'b1) begin
            $display("FAIL  done_o dropped after assertion");
            errors = errors + 1;
        end else $display("PASS  done_o held HIGH");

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
        #200 $finish;
    end

    initial begin
        #200_000_000;    // 200 ms safety timeout
        $display("ERROR: timeout");
        $finish;
    end

endmodule
