// =============================================================================
// tb_img_filter.v -- Testbench for img_filter
// -----------------------------------------------------------------------------
// Verifies all four selectable modes of the combinational filter:
//
//   SW = 00 : Raw pass-through
//   SW = 01 : Greyscale  (Y = (5R + 9G + 2B) / 16)
//   SW = 10 : Colour inversion
//   SW = 11 : Binary threshold (THRESH = 8)
//
// For each filter, the testbench sweeps a representative set of input pixels
// and checks the output against a behavioural model.  Mismatches are flagged
// with $display + $error and counted.  A pass/fail summary is printed at
// the end and an "all_pass" signal is driven so the result is visible in the
// VCD wave.
// =============================================================================

`timescale 1ns / 1ps

module tb_img_filter;

    // ── DUT I/O ────────────────────────────────────────────────────────────
    reg  [1:0]  sw;
    reg  [11:0] pixel_in;
    wire [3:0]  r_out, g_out, b_out;

    img_filter dut (
        .sw      (sw),
        .pixel_in(pixel_in),
        .r_out   (r_out),
        .g_out   (g_out),
        .b_out   (b_out)
    );

    // ── Scoreboard ─────────────────────────────────────────────────────────
    integer errors  = 0;
    integer checks  = 0;
    reg     all_pass;     // visible on the wave

    // Helper: drive an input pixel and check the output against an expected
    // (R,G,B) triple.  Uses #1 to let combinational logic settle.
    task check_pixel(
        input [1:0] mode,
        input [3:0] r_in, g_in, b_in,
        input [3:0] r_exp, g_exp, b_exp
    );
        begin
            sw       = mode;
            pixel_in = {r_in, g_in, b_in};
            #1;                              // let combinational logic settle
            checks = checks + 1;
            if ({r_out, g_out, b_out} !== {r_exp, g_exp, b_exp}) begin
                $display("FAIL @%0t  mode=%b in=(%h,%h,%h) got=(%h,%h,%h) exp=(%h,%h,%h)",
                         $time, mode, r_in, g_in, b_in,
                         r_out, g_out, b_out, r_exp, g_exp, b_exp);
                errors = errors + 1;
            end
        end
    endtask

    // Behavioural reference for luminance:  Y = (5R + 9G + 2B) / 16
    function [3:0] ref_luma(input [3:0] r, g, b);
        reg [7:0] sum;
        begin
            sum     = (8'd5 * r) + (8'd9 * g) + (8'd2 * b);
            ref_luma = sum[7:4];
        end
    endfunction

    integer i;
    reg [3:0] R, G, B, Yref;

    initial begin
        $dumpfile("tb_img_filter.vcd");
        $dumpvars(0, tb_img_filter);

        sw       = 2'b00;
        pixel_in = 12'h000;
        all_pass = 1'b0;

        $display("=========================================================");
        $display("  tb_img_filter -- starting");
        $display("=========================================================");

        // ── Test 1: RAW PASS-THROUGH (sw = 00) ──────────────────────────
        // Output must equal input on every channel.
        $display("[Test 1] Raw pass-through (sw=00)");
        check_pixel(2'b00, 4'h0, 4'h0, 4'h0,   4'h0, 4'h0, 4'h0);    // black
        check_pixel(2'b00, 4'hF, 4'hF, 4'hF,   4'hF, 4'hF, 4'hF);    // white
        check_pixel(2'b00, 4'hF, 4'h0, 4'h0,   4'hF, 4'h0, 4'h0);    // red
        check_pixel(2'b00, 4'h0, 4'hF, 4'h0,   4'h0, 4'hF, 4'h0);    // green
        check_pixel(2'b00, 4'h0, 4'h0, 4'hF,   4'h0, 4'h0, 4'hF);    // blue
        check_pixel(2'b00, 4'hA, 4'h5, 4'h3,   4'hA, 4'h5, 4'h3);    // arbitrary

        // ── Test 2: GREYSCALE (sw = 01) ─────────────────────────────────
        // All three output channels must equal Y = (5R+9G+2B)/16.
        $display("[Test 2] Greyscale (sw=01)");
        check_pixel(2'b01, 4'h0, 4'h0, 4'h0,   4'h0, 4'h0, 4'h0);  // Y=0
        check_pixel(2'b01, 4'hF, 4'hF, 4'hF,   4'hF, 4'hF, 4'hF);  // Y=15
        check_pixel(2'b01, 4'hF, 4'h0, 4'h0,   4'h4, 4'h4, 4'h4);  // 5*15/16 = 4
        check_pixel(2'b01, 4'h0, 4'hF, 4'h0,   4'h8, 4'h8, 4'h8);  // 9*15/16 = 8
        check_pixel(2'b01, 4'h0, 4'h0, 4'hF,   4'h1, 4'h1, 4'h1);  // 2*15/16 = 1

        // Sweep a few combinations and use the reference function
        for (i = 0; i < 16; i = i + 1) begin
            R = i[3:0];    G = i[3:0];    B = i[3:0];
            Yref = ref_luma(R, G, B);
            check_pixel(2'b01, R, G, B, Yref, Yref, Yref);
        end

        // ── Test 3: COLOUR INVERSION (sw = 10) ──────────────────────────
        // Per-channel:  C_out = 0xF - C_in
        $display("[Test 3] Colour inversion (sw=10)");
        check_pixel(2'b10, 4'h0, 4'h0, 4'h0,   4'hF, 4'hF, 4'hF);    // black -> white
        check_pixel(2'b10, 4'hF, 4'hF, 4'hF,   4'h0, 4'h0, 4'h0);    // white -> black
        check_pixel(2'b10, 4'hF, 4'h0, 4'h0,   4'h0, 4'hF, 4'hF);    // red   -> cyan
        check_pixel(2'b10, 4'h0, 4'hF, 4'h0,   4'hF, 4'h0, 4'hF);    // green -> magenta
        check_pixel(2'b10, 4'h0, 4'h0, 4'hF,   4'hF, 4'hF, 4'h0);    // blue  -> yellow
        check_pixel(2'b10, 4'hA, 4'h5, 4'h3,   4'h5, 4'hA, 4'hC);

        // ── Test 4: BINARY THRESHOLD (sw = 11) ─────────────────────────
        // luma >= 8 -> white;  otherwise black.
        $display("[Test 4] Binary threshold (sw=11)");
        check_pixel(2'b11, 4'h0, 4'h0, 4'h0,   4'h0, 4'h0, 4'h0);   // Y=0  -> black
        check_pixel(2'b11, 4'hF, 4'hF, 4'hF,   4'hF, 4'hF, 4'hF);   // Y=15 -> white
        check_pixel(2'b11, 4'h0, 4'hF, 4'h0,   4'hF, 4'hF, 4'hF);   // Y=8  -> white (boundary)
        check_pixel(2'b11, 4'h0, 4'h7, 4'h0,   4'h0, 4'h0, 4'h0);   // Y=3  -> black
        check_pixel(2'b11, 4'hF, 4'h0, 4'h0,   4'h0, 4'h0, 4'h0);   // Y=4  -> black
        check_pixel(2'b11, 4'hF, 4'hF, 4'h0,   4'hF, 4'hF, 4'hF);   // Y=13 -> white

        // ── Summary ──────────────────────────────────────────────────────
        $display("=========================================================");
        if (errors == 0) begin
            $display("  RESULT : PASS   (%0d / %0d checks OK)", checks, checks);
            all_pass = 1'b1;
        end else begin
            $display("  RESULT : FAIL   (%0d errors out of %0d checks)", errors, checks);
            all_pass = 1'b0;
        end
        $display("=========================================================");
        #10 $finish;
    end

endmodule
