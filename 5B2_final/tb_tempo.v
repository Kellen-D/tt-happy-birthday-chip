// Checks the looper's tempo at the real clock. It runs the design with its own
// defaults (CLOCK_HZ = 50 MHz, BPM = 240) and counts the clock ticks until the
// play column moves off beat 0. One beat should be BEAT_TICKS = 60 * (CLOCK_HZ /
// BPM) ticks, which at 20 ns a tick is 0.25 s, so the 32 beat loop lasts 8 s.
//
// BPM must match the design's own default of 240: the bench deliberately does not
// override it, so this is the only place the real tempo is tested. tb/tb.v and
// tb/tb_songs.v override BPM to 6000 to keep their simulations short.
//
//   tempo.vcd   a tiny waveform of the play column and the run state, for
//               Inspect -> Open waves.
`timescale 1us / 1ns
`default_nettype none

module tb_tempo;
    reg        clk = 1'b0;
    reg        rst_n = 1'b0;
    reg  [7:0] ui_in = 8'h00;
    wire [7:0] uo_out, uio_out, uio_oe;

    // 50 MHz clock: one tick every 20 nanoseconds (0.02 microseconds).
    always #0.01 clk = ~clk;

    // One beat at 240 BPM and 50 MHz, computed exactly as the design computes it.
    localparam integer BEAT_TICKS = 60 * (50000000 / 240);   // 12,499,980

    // No parameter override: the design runs at its own tempo.
    tt_um_music_loop dut (
        .ui_in(ui_in), .uo_out(uo_out), .uio_in(8'h00), .uio_out(uio_out),
        .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n)
    );

    integer errors = 0;
    integer cycles;

    // waveform
    // Written by hand rather than with $dumpvars, so the 50 MHz clock does not fill
    // the file. These two signals change only once or twice in the whole run.
    integer    vcd;
    integer    vcd_time = -1;
    wire [4:0] column = dut.column;

    initial begin
        vcd = $fopen("tempo.vcd", "w");
        $fwrite(vcd, "$timescale 1us $end\n");
        $fwrite(vcd, "$scope module tb_tempo $end\n");
        $fwrite(vcd, "$var wire 5 c column $end\n");
        $fwrite(vcd, "$var wire 1 s state $end\n");
        $fwrite(vcd, "$upscope $end\n$enddefinitions $end\n");
    end

    always @(column or dut.state) begin
        if ($time != vcd_time) begin
            $fwrite(vcd, "#%0d\n", $time);
            vcd_time = $time;
        end
        $fwrite(vcd, "b%b c\nb%b s\n", column, dut.state);
    end

    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;

        // The loop leaves the wipe state on its own; wait for it to be running.
        wait (dut.state == 1'b1);

        // Count the ticks until the play column moves off beat 0. Sample a little
        // after the edge, so the count sees the register's new value rather than the
        // old one and is not one short or one long.
        cycles = 0;
        while (dut.column == 5'd0) begin
            @(posedge clk);
            #1ns;   // past the edge: 1 us would step 50 clocks and undercount 50x
            cycles = cycles + 1;
        end

        $display("one beat is %0d clock ticks = %0.6f s (expected %0d)",
                 cycles, cycles * 20e-9, BEAT_TICKS);

        if (cycles !== BEAT_TICKS) begin
            $display("beat %0d is the wrong length", 0);
            errors = errors + 1;
        end else begin
            $display("so the %0d beat loop lasts %0.3f s", 32, cycles * 20e-9 * 32);
        end

        $fclose(vcd);
        if (errors == 0) $display("VULKOS_RESULT: PASS (beat is 0.25 s, 240 BPM)");
        else             $display("VULKOS_RESULT: FAIL (%0d checks failed)", errors);
        $finish;
    end

    // Safety net: stop if the beat never completes. Two seconds of chip time.
    initial begin
        #2000000;
        $fclose(vcd);
        $display("VULKOS_RESULT: FAIL (the beat did not complete in time)");
        $finish;
    end
endmodule
