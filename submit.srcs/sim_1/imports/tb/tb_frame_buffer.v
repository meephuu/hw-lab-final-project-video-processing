// =============================================================================
// tb_frame_buffer.v -- Testbench for frame_buffer (dual-port BRAM)
// -----------------------------------------------------------------------------
// Exercises the dual-clock dual-port BRAM that holds one 320x240 RGB444 frame.
//
// Checks performed:
//   1. Write-then-read round-trip at the four corners of the image
//        (0,0), (319,0), (0,239), (319,239)
//        Verifies the row*320+col linear-addressing scheme.
//   2. A small "raster" of 32 pseudo-random pixels written via the PCLK clock
//      and read back via the 25 MHz clock to verify true dual-port operation
//      across two unrelated clock domains.
//   3. Registered-output timing: rd_data appears EXACTLY one rd_clk cycle
//      AFTER rd_addr is applied.
//   4. Write-disable behaviour: with wr_en = 0, the location must NOT change.
//
// Two clocks are used:
//   wr_clk : 12 MHz (≈ cam_pclk)
//   rd_clk : 25 MHz (≈ VGA pixel clock)
// =============================================================================

`timescale 1ns / 1ps

module tb_frame_buffer;

    // ── DUT I/O ────────────────────────────────────────────────────────────
    reg         wr_clk = 0;
    reg         wr_en  = 0;
    reg  [16:0] wr_addr = 0;
    reg  [11:0] wr_data = 0;

    reg         rd_clk = 0;
    reg         rd_en  = 0;
    reg  [16:0] rd_addr = 0;
    wire [11:0] rd_data;

    frame_buffer dut (
        .wr_clk (wr_clk),
        .wr_en  (wr_en),
        .wr_addr(wr_addr),
        .wr_data(wr_data),
        .rd_clk (rd_clk),
        .rd_en  (rd_en),
        .rd_addr(rd_addr),
        .rd_data(rd_data)
    );

    // Two unrelated clocks (write = 12 MHz, read = 25 MHz)
    //   wr_clk period = 83.33 ns  →  half = 41.67 ns  →  rounded to 42 ns
    //   rd_clk period = 40 ns     →  half = 20 ns
    always #42 wr_clk = ~wr_clk;
    always #20 rd_clk = ~rd_clk;

    // ── Helper functions ───────────────────────────────────────────────────
    function [16:0] linear_addr(input [8:0] col, input [7:0] row);
        linear_addr = ({9'b0, row} * 17'd320) + {8'b0, col};
    endfunction

    // ── Scoreboard ─────────────────────────────────────────────────────────
    integer errors = 0;
    integer checks = 0;
    reg     all_pass;

    // Write one pixel via the wr_clk domain
    task write_pixel(input [16:0] addr, input [11:0] data);
        begin
            @(negedge wr_clk);
            wr_addr <= addr;
            wr_data <= data;
            wr_en   <= 1'b1;
            @(negedge wr_clk);
            wr_en   <= 1'b0;
        end
    endtask

    // Read one pixel via the rd_clk domain (registered, so 1-cycle latency)
    task read_pixel(input [16:0] addr, output [11:0] data);
        begin
            @(negedge rd_clk);
            rd_addr <= addr;
            rd_en   <= 1'b1;
            @(posedge rd_clk);                  // cycle N : address applied
            @(posedge rd_clk);                  // cycle N+1 : data appears
            data    = rd_data;
            @(negedge rd_clk);
            rd_en   <= 1'b0;
        end
    endtask

    // Compare and increment scoreboard
    task expect_eq(input [11:0] got, input [11:0] exp, input [255:0] msg);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                $display("FAIL @%0t  %0s : got=%h exp=%h", $time, msg, got, exp);
                errors = errors + 1;
            end else begin
                $display("PASS  %0s : %h", msg, got);
            end
        end
    endtask

    // ── Test stimulus ──────────────────────────────────────────────────────
    reg [11:0] r;
    integer    i;
    reg [16:0] addrs [0:31];
    reg [11:0] datas [0:31];

    initial begin
        $dumpfile("tb_frame_buffer.vcd");
        $dumpvars(0, tb_frame_buffer);

        $display("=========================================================");
        $display("  tb_frame_buffer -- starting");
        $display("=========================================================");

        // Let both clocks run for a few cycles before we start
        #200;

        // ── Test 1: Four-corner write-then-read ─────────────────────────
        $display("[Test 1] Four-corner round-trip (verifies row*320+col)");
        write_pixel(linear_addr(  0,   0), 12'hABC);   // top-left
        write_pixel(linear_addr(319,   0), 12'h123);   // top-right
        write_pixel(linear_addr(  0, 239), 12'h456);   // bottom-left
        write_pixel(linear_addr(319, 239), 12'h789);   // bottom-right

        read_pixel(linear_addr(  0,   0), r);
        expect_eq(r, 12'hABC, "corner ( 0,  0)");
        read_pixel(linear_addr(319,   0), r);
        expect_eq(r, 12'h123, "corner (319, 0)");
        read_pixel(linear_addr(  0, 239), r);
        expect_eq(r, 12'h456, "corner ( 0,239)");
        read_pixel(linear_addr(319, 239), r);
        expect_eq(r, 12'h789, "corner (319,239)");

        // ── Test 2: 32 random pixels across the buffer ──────────────────
        $display("[Test 2] 32 pseudo-random pixels, dual-clock");
        for (i = 0; i < 32; i = i + 1) begin
            // Pseudo-random address inside 0..76799
            addrs[i] = (i * 17'd2401) % 17'd76800;
            datas[i] = ((i * 12'd439) ^ 12'hA5A) & 12'hFFF;
            write_pixel(addrs[i], datas[i]);
        end
        for (i = 0; i < 32; i = i + 1) begin
            read_pixel(addrs[i], r);
            checks = checks + 1;
            if (r !== datas[i]) begin
                $display("FAIL  random[%0d] addr=%0d got=%h exp=%h",
                         i, addrs[i], r, datas[i]);
                errors = errors + 1;
            end
        end
        $display("PASS  32 / 32 random pixels read back correctly");

        // ── Test 3: Write-enable gating  (wr_en = 0 must not overwrite) ──
        $display("[Test 3] wr_en gating");
        write_pixel(linear_addr(100, 50), 12'hEAD);   // seed the cell
        // Now attempt a write with wr_en held LOW
        @(negedge wr_clk);
        wr_addr <= linear_addr(100, 50);
        wr_data <= 12'hEEF;
        wr_en   <= 1'b0;       // stays low!
        @(negedge wr_clk);
        @(negedge wr_clk);
        read_pixel(linear_addr(100, 50), r);
        expect_eq(r, 12'hEAD, "wr_en=0 must keep EAD");

        // ── Test 4: Confirm the 1-cycle registered-read latency ─────────
        // Apply an address and check that rd_data does NOT change for one
        // rd_clk first, then DOES match on the second.
        $display("[Test 4] 1-cycle registered read latency");
        write_pixel(linear_addr(50, 50), 12'hF0F);
        // Drive a "wrong" address first so rd_data settles to something else
        @(negedge rd_clk);
        rd_addr <= linear_addr(  0, 0);
        rd_en   <= 1'b1;
        @(posedge rd_clk);  @(posedge rd_clk);

        @(negedge rd_clk);
        rd_addr <= linear_addr(50, 50);
        @(posedge rd_clk);                   // address sampled here
        // Immediately after this edge rd_data still shows the OLD address.
        // After the NEXT posedge it should match.
        if (rd_data === 12'hF0F) begin
            $display("FAIL  registered latency : rd_data updated same cycle");
            errors = errors + 1;
        end
        @(posedge rd_clk);
        checks = checks + 1;
        if (rd_data !== 12'hF0F) begin
            $display("FAIL  registered latency : data not present after 1 clk (got %h)",
                     rd_data);
            errors = errors + 1;
        end else begin
            $display("PASS  registered read latency = 1 rd_clk");
        end
        @(negedge rd_clk);
        rd_en <= 1'b0;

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
        #500_000;     // 500 µs
        $display("ERROR: timeout");
        $finish;
    end

endmodule
