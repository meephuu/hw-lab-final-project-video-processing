// =============================================================================
// img_filter.v  --  Hardware Image Filters
// Target : Basys 3 (Artix-7), runs in the 25 MHz VGA read domain
//
// PURPOSE
// -------
// Takes a 12-bit RGB444 pixel from the frame buffer and applies one of four
// processing modes selected by Basys3 slide switches SW[1:0]:
//
//   SW[1:0] = 00  -->  Raw  (pass-through, no processing)
//   SW[1:0] = 01  -->  Greyscale (luminance)
//   SW[1:0] = 10  -->  Colour inversion (negative)
//   SW[1:0] = 11  -->  Binary threshold
//
// All four filters are PURELY COMBINATIONAL — there is no pipeline latency
// and no internal state.  The output feeds directly into the VGA DAC
// registers in project_top.v, which add the 1-cycle delay needed to align
// with the registered BRAM read.
//
// ALGORITHM DETAILS
// -----------------
// ── Greyscale ─────────────────────────────────────────────────────────────
//   True BT.601 luminance:   Y = 0.299·R + 0.587·G + 0.114·B
//   We approximate with shift-and-add arithmetic (no DSP/multiplier required):
//
//     Y ≈ (5·R + 9·G + 2·B) / 16
//
//   Max sum = 5·15 + 9·15 + 2·15 = 240, which divided by 16 = 15.  Perfect
//   fit into a 4-bit output.  The absolute error vs true BT.601 coefficients
//   is at most 2 LSB on the 4-bit result — visually indistinguishable.
//   The same Y value is written to all three channels: R = G = B = Y.
//
// ── Colour inversion ──────────────────────────────────────────────────────
//   Per-channel:  C_out = 4'hF - C_in  (equivalent to bitwise NOT for 4 bits)
//
// ── Binary threshold ──────────────────────────────────────────────────────
//   Re-uses the same luminance Y computed for greyscale.
//     Y >= THRESH  -->  output white   (R=G=B=4'hF)
//     Y <  THRESH  -->  output black   (R=G=B=4'h0)
//   THRESH = 8 (mid-scale on a 4-bit value) gives a reasonable default for
//   typical indoor lighting.  Adjust by changing the localparam if you want
//   the threshold to be more or less sensitive.
// =============================================================================

module img_filter (
    input wire [1:0] sw,  // SW[1:0] -- filter select

    // Input pixel from the frame buffer in RGB444 packed form
    input wire [11:0] pixel_in,  // {R[3:0], G[3:0], B[3:0]}

    // Output pixel (combinational), to the VGA DAC registers
    output reg [3:0] r_out,
    output reg [3:0] g_out,
    output reg [3:0] b_out
);

    // ── Unpack the input pixel into individual channels ────────────────────
    wire [3:0] r_in = pixel_in[11:8];
    wire [3:0] g_in = pixel_in[7:4];
    wire [3:0] b_in = pixel_in[3:0];

    // ── Luminance for greyscale and threshold ──────────────────────────────
    // Computed once and reused.  Synthesised as a small adder tree, not a
    // multiplier, because 5/9/2 are small constants.
    //
    // luma_sum range: 0 .. 240  (8 bits wide is plenty)
    // luma         : top 4 bits of luma_sum = (5R + 9G + 2B) >> 4
    wire [7:0] luma_sum = (5 * r_in) + (9 * g_in) + (2 * b_in);
    wire [3:0] luma = luma_sum[7:4];  // divide-by-16 via bit slice

    // ── Threshold cut-off ─────────────────────────────────────────────────
    localparam [3:0] THRESH = 4'd8;  // mid-scale on a 4-bit value

    // ── Output multiplexer ────────────────────────────────────────────────
    // The case statement is decoded into a 4:1 mux per output channel.
    always @(*) begin
        case (sw)

            // ── 00 : Raw pass-through ─────────────────────────────────────
            2'b00: begin
                r_out = r_in;
                g_out = g_in;
                b_out = b_in;
            end

            // ── 01 : Greyscale ────────────────────────────────────────────
            // Drive the same luminance value onto all three channels.
            2'b01: begin
                r_out = luma;
                g_out = luma;
                b_out = luma;
            end

            // ── 10 : Colour inversion (photo negative) ────────────────────
            // 4'hF - C  is equivalent to ~C for 4-bit values; written this
            // way for clarity.
            2'b10: begin
                r_out = 4'hF - r_in;
                g_out = 4'hF - g_in;
                b_out = 4'hF - b_in;
            end

            // ── 11 : Binary threshold ─────────────────────────────────────
            // Black-or-white output based on luminance vs THRESH.
            2'b11: begin
                if (luma >= THRESH) begin
                    r_out = 4'hF;
                    g_out = 4'hF;
                    b_out = 4'hF;
                end else begin
                    r_out = 4'h0;
                    g_out = 4'h0;
                    b_out = 4'h0;
                end
            end

            // ── Default (should never happen because sw is 2 bits) ────────
            default: begin
                r_out = r_in;
                g_out = g_in;
                b_out = b_in;
            end

        endcase
    end

endmodule
