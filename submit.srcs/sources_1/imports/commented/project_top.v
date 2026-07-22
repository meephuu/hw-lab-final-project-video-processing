// =============================================================================
// project_top.v  --  Complete Project Top-Level
// Target : Basys 3 (Artix-7), 100 MHz on-board oscillator
//
// This is the top-level RTL for the Real-Time Video Capture & Processing
// System.  It connects every subsystem:
//
//   ┌─────────────┐     SCCB      ┌──────────────┐
//   │  cam_ctrl   │───────────────│  OV7670 cam  │
//   │ (SCCB init) │               └──────────────┘
//   └─────────────┘                      │ PCLK / HREF / VSYNC / D[7:0]
//                                         ▼
//                                 ┌──────────────┐
//                                 │pixel_capture │  (PCLK domain)
//                                 └──────┬───────┘
//                                        │ wr_en / wr_addr / wr_data
//                                         ▼
//                                 ┌──────────────┐
//                                 │frame_buffer  │  (dual-port BRAM)
//                                 └──────┬───────┘
//                                        │ rd_data (12-bit RGB444)
//                                         ▼
//   ┌─────────────┐  addr  ┌──────────────────────┐
//   │  vga_sync   │───────▶│  img_filter + output │  (25 MHz domain)
//   │(col/row_addr│        └──────────────────────┘
//   └─────────────┘                      │ vga_r/g/b
//         │ hsync/vsync                  ▼
//         └──────────────────────── VGA connector
//
// ── BRAM read latency ───────────────────────────────────────────────────
//   frame_buffer has a 1-cycle registered output.
//   vga_sync outputs col_addr / row_addr for the CURRENT pixel.
//   The BRAM presents data for that address 1 cycle LATER.
//   We compensate by pipelining hsync/vsync/active by 1 cycle so they
//   stay aligned with the pixel data at the VGA DAC outputs.
//
// ── XCLK to OV7670 ──────────────────────────────────────────────────────
//   The OV7670 needs a 10–48 MHz clock on its XCLK input.
//   We toggle a register from the 25 MHz pixel clock to produce 12.5 MHz
//   on cam_xclk (pin C15 on the Pmod header).
//
// ── Clock domains in this design ────────────────────────────────────────
//   clk100    : 100 MHz from on-board oscillator   (SCCB master, cam_ctrl)
//   clk_25m   :  25 MHz from MMCM                  (VGA + image filter)
//   cam_pclk  : ~12 MHz from OV7670                (pixel capture + BRAM wr)
//   Cross-domain signals (cam_init_done into PCLK, BRAM read/write) are
//   handled inside their target modules; the XDC has set_false_path
//   constraints to keep the timing analyser happy.
// =============================================================================

module project_top (
    // ── System ──────────────────────────────────────────────────────────────
    input wire clk100,  // Basys3 100 MHz on-board oscillator   (W5)
    input wire btnC,    // Centre button = reset                 (U18)

    // ── User input ─────────────────────────────────────────────────────────
    input  wire [1:0] sw,       // SW[1:0] -- select image filter
    input  wire       btnU,     // BTNU held = XCLK is slowed (~10 Hz) to debug
                                // the XCLK output path.  Camera will not work
                                // in this mode (XCLK < 10 MHz minimum), but
                                // an LED can show the pin is actually toggling.
    output wire [8:0] dbg_leds, // LD1-LD9: diagnostic outputs (currently tied
                                // off to save logic; see commented-out block
                                // at the bottom of this file for the wiring).

    // ── VGA connector ──────────────────────────────────────────────────────
    output wire       vga_hs,  // horizontal sync
    output wire       vga_vs,  // vertical   sync
    output wire [3:0] vga_r,   // red   nibble (4 bits per channel = RGB444)
    output wire [3:0] vga_g,   // green nibble
    output wire [3:0] vga_b,   // blue  nibble

    // ── OV7670 camera Pmod connector ───────────────────────────────────────
    input  wire       cam_pclk,   // pixel clock from camera (~12 MHz)
    input  wire       cam_vsync,  // vertical sync from camera
    input  wire       cam_href,   // horizontal reference from camera
    input  wire [7:0] cam_d,      // 8-bit pixel data bus
    output wire       cam_xclk,   // clock to camera (12.5 MHz)
    output wire       cam_rst_n,  // RESET#  (active LOW)
    output wire       cam_pwdn,   // PWDN    (active HIGH)
    output wire       sio_c,      // SCCB clock
    output wire       sio_d,      // SCCB data

    // ── Status LED ─────────────────────────────────────────────────────────
    output wire led_ready  // HIGH once cam_init_done = HIGH
);

    // =========================================================================
    // 1.  Clock generation:  100 MHz  -->  25 MHz  (MMCM)
    // =========================================================================
    // Vivado's MMCME2_BASE primitive synthesises a fractional PLL block.
    // Settings:
    //   VCO frequency = CLKIN * CLKFBOUT_MULT_F / DIVCLK_DIVIDE
    //                 = 100   * 8.0             / 1            = 800 MHz
    //   CLKOUT0       = VCO / CLKOUT0_DIVIDE_F = 800 / 32       =  25 MHz
    // mmcm_locked stays low until the MMCM has acquired phase lock, after
    // which we release the rest of the design from reset.
    // =========================================================================
    wire clk_25m, clk_fb, mmcm_locked;

    MMCME2_BASE #(
        .CLKIN1_PERIOD     (10.0),         // 100 MHz input  -> 10 ns period
        .CLKFBOUT_MULT_F   (8.0),          // VCO multiplier
        .DIVCLK_DIVIDE     (1),            // input divider
        .CLKOUT0_DIVIDE_F  (32.0),         // 800 / 32 = 25 MHz
        .CLKOUT0_PHASE     (0.0),
        .CLKOUT0_DUTY_CYCLE(0.5),
        .BANDWIDTH         ("OPTIMIZED"),
        .CLKFBOUT_PHASE    (0.0),
        .REF_JITTER1       (0.010),
        .STARTUP_WAIT      ("FALSE")
    ) mmcm_inst (
        .CLKIN1  (clk100),
        .CLKFBIN (clk_fb),
        .CLKOUT0 (clk_25m),
        .CLKFBOUT(clk_fb),
        .LOCKED  (mmcm_locked),
        .PWRDWN  (1'b0),
        .RST     (1'b0)
    );

    // -------------------------------------------------------------------------
    // Drive cam_xclk: simple register toggle (no MMCM output needed)
    //   Normal mode (btnU = 0): toggle every clk_25m edge --> 12.5 MHz.
    //   Debug mode  (btnU = 1): toggle once every ~50 ms  --> ~10 Hz.
    // The OV7670 minimum XCLK is 10 MHz, so debug mode WILL stop the camera;
    // its only purpose is to prove that the FPGA is actually driving the pin
    // (you can see the LED change at human-visible rates).
    // -------------------------------------------------------------------------
    reg        xclk_fast = 1'b0;
    reg [22:0] xclk_slow_cnt = 0;
    reg        xclk_slow = 1'b0;
    always @(posedge clk_25m) begin
        xclk_fast     <= ~xclk_fast;  // 25/2 = 12.5 MHz square
        xclk_slow_cnt <= xclk_slow_cnt + 1;
        if (xclk_slow_cnt == 23'd1_250_000) begin  // 1.25M ticks @25MHz ≈ 50 ms
            xclk_slow_cnt <= 0;
            xclk_slow     <= ~xclk_slow;
        end
    end
    wire xclk_out = btnU ? xclk_slow : xclk_fast;
    assign cam_xclk = xclk_out;

    // =========================================================================
    // 2.  Global reset
    //     Held HIGH while either the centre button is pressed OR the MMCM has
    //     not yet locked, so downstream logic only leaves reset after a known
    //     stable 25 MHz clock is available.
    // =========================================================================
    wire rst = btnC | ~mmcm_locked;

    // =========================================================================
    // 3.  Camera control:  SCCB master + OV7670 init sequencer
    // =========================================================================
    wire cam_init_done;

    cam_ctrl u_cam_ctrl (
        .clk          (clk100),
        .rst          (rst),
        .cam_rst_n    (cam_rst_n),
        .cam_pwdn     (cam_pwdn),
        .sio_c        (sio_c),
        .sio_d        (sio_d),
        .cam_init_done(cam_init_done)
    );

    // Expose camera-ready status on the on-board LED LD0
    assign led_ready = cam_init_done;

    // =========================================================================
    // 4.  Pixel capture (PCLK domain) -- consumes the camera stream
    // =========================================================================
    // BRAM-write signals from pixel_capture
    wire        cap_we;
    wire [16:0] cap_waddr;
    wire [11:0] cap_wdata;

    pixel_capture u_capture (
        .cam_pclk  (cam_pclk),
        .cam_vsync (cam_vsync),
        .cam_href  (cam_href),
        .cam_d     (cam_d),
        .cam_ready (cam_init_done),
        .bram_we   (cap_we),
        .bram_waddr(cap_waddr),
        .bram_wdata(cap_wdata),
        .dbg_col   (),
        .dbg_row   ()
    );

    // ── Wire the capture output straight to the BRAM write port ──────────
    // (We removed an earlier debug-pattern writer, so this is a pass-through.)
    wire        bram_wclk = cam_pclk;
    wire        bram_we = cap_we;
    wire [16:0] bram_waddr = cap_waddr;
    wire [11:0] bram_wdata = cap_wdata;

    // =========================================================================
    // 5.  Frame buffer (dual-port BRAM, cross-clock-domain)
    // =========================================================================
    wire [11:0] bram_rdata;  // 12-bit RGB444 pixel read out to VGA pipeline
    wire [ 8:0] col_addr;  // current VGA column inside 0..319
    wire [ 7:0] row_addr;  // current VGA row    inside 0..239
    wire        vga_active;  // HIGH while inside the visible window

    // ── Build the 17-bit linear read address: addr = row * 320 + col ────
    // The wide zero-extensions are required because Verilog promotes both
    // operands to the larger width before multiplying.
    wire [16:0] bram_raddr = ({9'b0, row_addr} * 17'd320) + {8'b0, col_addr};

    frame_buffer u_fbuf (
        .wr_clk (bram_wclk),
        .wr_en  (bram_we),
        .wr_addr(bram_waddr),
        .wr_data(bram_wdata),
        .rd_clk (clk_25m),
        .rd_en  (vga_active),
        .rd_addr(bram_raddr),
        .rd_data(bram_rdata)
    );

    // =========================================================================
    // 6.  VGA sync controller (25 MHz domain)
    // =========================================================================
    wire [9:0] hcount, vcount;  // raw counters (debug only)
    wire hsync_raw, vsync_raw;  // un-pipelined sync from vga_sync

    vga_sync u_vga (
        .clk_25m (clk_25m),
        .rst     (rst),
        .hsync   (hsync_raw),
        .vsync   (vsync_raw),
        .active  (vga_active),
        .col_addr(col_addr),
        .row_addr(row_addr),
        .hcount  (hcount),
        .vcount  (vcount)
    );

    // ── 1-cycle delay on sync / active to match BRAM read latency ────────
    // The BRAM read port has registered output (1 clock).  By delaying the
    // sync signals the SAME 1 clock, the RGB data and the sync edges all
    // line up at the VGA DAC, with no visible horizontal pixel shift.
    reg hsync_d, vsync_d, active_d;
    always @(posedge clk_25m) begin
        hsync_d  <= hsync_raw;
        vsync_d  <= vsync_raw;
        active_d <= vga_active;
    end

    assign vga_hs = hsync_d;
    assign vga_vs = vsync_d;

    // =========================================================================
    // 7.  Image filter (combinational, 25 MHz domain)
    //     SW[1:0] selects one of: raw / greyscale / inversion / threshold.
    // =========================================================================
    wire [3:0] r_filt, g_filt, b_filt;

    img_filter u_filter (
        .sw      (sw),
        .pixel_in(bram_rdata),
        .r_out   (r_filt),
        .g_out   (g_filt),
        .b_out   (b_filt)
    );

    // Force RGB outputs to 0 during sync / porches; some monitors will refuse
    // to lock if RGB swings during HSYNC/VSYNC.
    assign vga_r    = active_d ? r_filt : 4'h0;
    assign vga_g    = active_d ? g_filt : 4'h0;
    assign vga_b    = active_d ? b_filt : 4'h0;

    // =========================================================================
    // 8.  Debug LEDs (LD1-LD8) -- currently tied off to save resources.
    //     Uncomment the block below to re-enable the diagnostic display:
    //       LD1 = clk100  heartbeat   LD2 = clk_25m heartbeat
    //       LD3 = cam_pclk heartbeat   LD4 = VSYNC live
    //       LD5 = HREF live           LD6 = cam_rst_n (should be HIGH)
    //       LD7 = cam_pwdn (should be LOW) LD8 = cam_init_done
    //       LD9 = mirror of slow XCLK debug output
    // =========================================================================
    assign dbg_leds = 9'b000000000;

    // reg [26:0] hb_100;
    // reg [25:0] hb_25;
    // reg [23:0] hb_pclk;
    //
    // always @(posedge clk100)   hb_100  <= hb_100  + 1;
    // always @(posedge clk_25m)  hb_25   <= hb_25   + 1;
    // always @(posedge cam_pclk) hb_pclk <= hb_pclk + 1;
    //
    // assign dbg_leds[0] = hb_100[26];
    // assign dbg_leds[1] = hb_25[25];
    // assign dbg_leds[2] = hb_pclk[23];
    // assign dbg_leds[3] = cam_vsync;
    // assign dbg_leds[4] = cam_href;
    // assign dbg_leds[5] = cam_rst_n;
    // assign dbg_leds[6] = cam_pwdn;
    // assign dbg_leds[7] = cam_init_done;
    // assign dbg_leds[8] = xclk_slow;

endmodule
