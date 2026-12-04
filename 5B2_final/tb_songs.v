// A songbook testbench: write a song, hear it, and check it.
//
//   clear_song;                              // start from a blank loop
//   set_note(0, G4);                         // shorthand: full, x1, no shift
//   set_beat(4, G4, 2'd1, 2'd1, 2'd2);       // beat 4: G4, 25%, 2x, +1 octave
//   set_beat(5, C5, 2'd3, 2'd0, 2'd0);       // beat 5: C5, full, x1, no shift
//   run_test("my song", 1'b1, "my_song.wav");
//
// set_beat(beat, note, vol, tempo, oct):
//   beat   0..31, which beat of the loop
//   note   G4 A4 B4 C5 D5 E5 F5, or EMPTY for a rest
//   vol    2'd0 = 0 %   2'd1 = 25 %   2'd2 = 50 %   2'd3 = 100 %
//   tempo  2'd0 = x1    2'd1 = x2     2'd2 = x/2 (2'd3 also gives x/2)
//   oct    2'd0 = as written  2'd1 = one octave down
//          2'd2 = one octave up  2'd3 = two octaves up
//
// There is no decay option: the envelope was removed from the design, so every
// beat holds a flat tone.
//
// run_test(name, do_render, wav_name):
//   erases the loop, records the song by pressing the buttons beat by beat,
//   listens to one full loop checking every beat, then, if do_render is 1,
//   writes the song to wav_name so it can be listened to. Add as many run_test
//   calls as you like; each one starts from a clean loop.
//
//   songs.vcd          a small waveform of the audio, the column, the pitch,
//                      note_on and the driven pins, for Inspect -> Open waves.
`timescale 1us / 1ns
`default_nettype none

module tb_songs;
    reg        clk = 1'b0;
    reg        rst_n = 1'b0;
    reg  [7:0] ui_in  = 8'h00;
    reg  [7:0] uio_in = 8'h03;   // volume 100 %, tempo x1, no octave shift
    wire [7:0] uo_out, uio_out, uio_oe;

    // 50 MHz clock: one tick every 20 nanoseconds (0.02 microseconds).
    always #0.01 clk = ~clk;

    // BPM is overridden to 6000, far above the design's own 240, so a whole 32
    // beat loop fits inside the time a run is given. Note pitches depend on
    // CLOCK_HZ alone, so they are unaffected.
    tt_um_music_loop #(.BPM(6000)) dut (
        .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in), .uio_out(uio_out),
        .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n)
    );

    wire audio = uo_out[0];

    // The note codes, the same as in the design. The code is also the button row.
    localparam G4 = 3'd0, A4 = 3'd1, B4 = 3'd2, C5 = 3'd3,
               D5 = 3'd4, E5 = 3'd5, F5 = 3'd6, EMPTY = 3'd7;

    // Signals the checks and the waveform look at.
    wire [4:0] column  = dut.column;
    wire [2:0] pitch   = dut.pitch;
    wire       note_on = dut.note_on;

    localparam BEATS = 32;
    integer errors = 0;

    // ---- the songbook ---------------------------------------------------------
    // One entry per beat. This is the whole song: write these, and the recording,
    // the checks and the WAV all follow from them.
    reg [2:0] song_note  [0:BEATS-1];   // the note on this beat (EMPTY = rest)
    reg [1:0] song_vol   [0:BEATS-1];   // volume while this beat plays
    reg [1:0] song_tempo [0:BEATS-1];   // tempo for this beat
    reg [1:0] song_oct   [0:BEATS-1];   // octave shift for this beat

    // The one call you write per beat.
    task set_beat;
        input integer b;
        input [2:0]   note;
        input [1:0]   vol;
        input [1:0]   tempo;
        input [1:0]   oct;
        begin
            song_note[b]  = note;
            song_vol[b]   = vol;
            song_tempo[b] = tempo;
            song_oct[b]   = oct;
        end
    endtask

    // A blank loop: every beat a rest, full volume, normal tempo and octave.
    task clear_song;
        integer b;
        begin
            for (b = 0; b < BEATS; b = b + 1)
                set_beat(b, EMPTY, 2'd3, 2'd0, 2'd0);
        end
    endtask

    // The common case in one call: a note at full volume, tempo x1, no octave
    // shift. Exactly set_beat(b, note, 2'd3, 2'd0, 2'd0), for songs whose settings
    // do not change from beat to beat.
    task set_note;
        input integer b;
        input [2:0]   note;
        begin
            set_beat(b, note, 2'd3, 2'd0, 2'd0);
        end
    endtask

    // ---- readable names -------------------------------------------------------
    function [8*3-1:0] note_name;
        input [2:0] code;
        begin
            case (code)
                G4:      note_name = "G4";
                A4:      note_name = "A4";
                B4:      note_name = "B4";
                C5:      note_name = "C5";
                D5:      note_name = "D5";
                E5:      note_name = "E5";
                F5:      note_name = "F5";
                default: note_name = "--";
            endcase
        end
    endfunction

    function integer vol_pct;
        input [1:0] level;
        begin
            case (level)
                2'd0:    vol_pct = 0;
                2'd1:    vol_pct = 25;
                2'd2:    vol_pct = 50;
                default: vol_pct = 100;
            endcase
        end
    endfunction

    function [8*4-1:0] tempo_name;
        input [1:0] t;
        begin
            case (t)
                2'd1:    tempo_name = "x2";
                2'd2:    tempo_name = "x/2";
                2'd3:    tempo_name = "x/2";
                default: tempo_name = "x1";
            endcase
        end
    endfunction

    function [8*3-1:0] oct_name;
        input [1:0] o;
        begin
            case (o)
                2'd1:    oct_name = "-1";
                2'd2:    oct_name = "+1";
                2'd3:    oct_name = "+2";
                default: oct_name = "0";
            endcase
        end
    endfunction

    // waveform 
    // Written by hand rather than with $dumpvars, so the 50 MHz clock does not
    // fill the file. Only the signals worth looking at are recorded.
    integer    vcd;
    integer    vcd_time = -1;
    wire [7:0] ui_in_w = ui_in;

    initial begin
        vcd = $fopen("songs.vcd", "w");
        $fwrite(vcd, "$timescale 1us $end\n");
        $fwrite(vcd, "$scope module tb_songs $end\n");
        $fwrite(vcd, "$var wire 1 a audio $end\n");
        $fwrite(vcd, "$var wire 5 c column $end\n");
        $fwrite(vcd, "$var wire 3 p pitch $end\n");
        $fwrite(vcd, "$var wire 1 n note_on $end\n");
        $fwrite(vcd, "$var wire 8 i ui_in $end\n");
        $fwrite(vcd, "$var wire 8 u uio_in $end\n");
        $fwrite(vcd, "$upscope $end\n$enddefinitions $end\n");
    end

    always @(audio or column or pitch or note_on or ui_in_w or uio_in) begin
        if ($time != vcd_time) begin
            $fwrite(vcd, "#%0d\n", $time);
            vcd_time = $time;
        end
        $fwrite(vcd, "%ba\nb%b c\n%b p\n%b n\nb%b i\nb%b u\n",
                audio, column, pitch, note_on, ui_in_w, uio_in);
    end

    // Rendering a listenable WAV 
    // The chip plays far too fast in simulation to record and listen to, so the
    // WAV is computed from the song directly: the same notes, at the real note
    // frequencies, at a quarter of a second a beat, four beats a second. It uses
    // the same arrays the checks use, so what is heard is what was tested. It
    // costs no simulation time.
    localparam SONG_RATE    = 20000;             // samples a second
    localparam BEAT_SAMPLES = SONG_RATE / 4;     // a quarter second a beat
    localparam [7:0] RENDER_MID  = 8'd128;       // silence sits in the middle
    localparam [7:0] RENDER_HIGH = 8'd248;       // a full note swings either side
    localparam [7:0] RENDER_LOW  = 8'd8;

    // Samples in half a cycle of a note, at the render rate. Zero means a rest.
    function integer half_samples;
        input [2:0] code;
        begin
            case (code)
                G4:      half_samples = SONG_RATE / (2*392);
                A4:      half_samples = SONG_RATE / (2*440);
                B4:      half_samples = SONG_RATE / (2*494);
                C5:      half_samples = SONG_RATE / (2*523);
                D5:      half_samples = SONG_RATE / (2*587);
                E5:      half_samples = SONG_RATE / (2*659);
                F5:      half_samples = SONG_RATE / (2*698);
                default: half_samples = 0;
            endcase
        end
    endfunction

    // Samples in a beat, from its tempo code, the same scaling the chip uses.
    function integer beat_samples_for;
        input [1:0] t;
        begin
            case (t)
                2'd1:    beat_samples_for = BEAT_SAMPLES / 2;   // x2
                2'd2:    beat_samples_for = BEAT_SAMPLES * 2;   // x/2
                2'd3:    beat_samples_for = BEAT_SAMPLES * 2;   // x/2 (was x/4)
                default: beat_samples_for = BEAT_SAMPLES;       // x1
            endcase
        end
    endfunction

    // Render the song to a wav. The octave shifts the half period and the volume
    // scales how far the samples swing from the middle, exactly as the design's
    // duty does, so the file sounds like the chip.
    task render_song;
        input [8*32-1:0] filename;
        integer file, beat, s, half, half_safe, amp, amp_eff, total, blen;
        reg     tone_bit;
        begin
            total = 0;
            for (beat = 0; beat < BEATS; beat = beat + 1)
                total = total + beat_samples_for(song_tempo[beat]);

            file = $fopen(filename, "wb");
            $fwrite(file, "%u", 32'h46464952);        // "RIFF"
            $fwrite(file, "%u", 36 + total);          // bytes that follow
            $fwrite(file, "%u", 32'h45564157);        // "WAVE"
            $fwrite(file, "%u", 32'h20746d66);        // "fmt "
            $fwrite(file, "%u", 32'd16);              // size of the format block
            $fwrite(file, "%u", 32'h00010001);        // plain samples, one channel
            $fwrite(file, "%u", SONG_RATE);           // samples a second
            $fwrite(file, "%u", SONG_RATE);           // bytes a second
            $fwrite(file, "%u", 32'h00080001);        // one byte a sample, 8 bits
            $fwrite(file, "%u", 32'h61746164);        // "data"
            $fwrite(file, "%u", total);               // bytes of sound

            for (beat = 0; beat < BEATS; beat = beat + 1) begin
                amp  = vol_pct(song_vol[beat]);
                blen = beat_samples_for(song_tempo[beat]);

                half = half_samples(song_note[beat]);
                case (song_oct[beat])
                    2'd1:    half = half * 2;   // one octave down
                    2'd2:    half = half / 2;   // one octave up
                    2'd3:    half = half / 4;   // two octaves up
                    default: ;                  // as written
                endcase
                half_safe = (half == 0) ? 1 : half;

                for (s = 0; s < blen; s = s + 1) begin
                    // The design's short silence at the end of every beat.
                    if (s >= blen - (blen >> 3))
                        tone_bit = 1'b0;
                    else
                        tone_bit = (half == 0) ? 1'b0 : (((s / half_safe) % 2) ? 1'b1 : 1'b0);

                    // No envelope: the design holds every beat at a flat volume.
                    amp_eff = amp;

                    $fwrite(file, "%c",
                        RENDER_MID + (tone_bit
                            ? ((amp_eff * (RENDER_HIGH - RENDER_MID)) / 100)
                            : ((amp_eff * (RENDER_LOW  - RENDER_MID)) / 100)));
                end
            end
            $fclose(file);
            $display("wrote %0s", filename);
        end
    endtask

    // driving the chip 
    task await_beat;
        input integer beat;
        begin
            wait (column == beat);
            repeat (200) @(posedge clk);
        end
    endtask

    // A proper press: held past the 1 ms debounce, then released, both inside one
    // beat. The row is the note code, because the code is also the button row.
    task press;
        input integer beat;
        input integer row;
        begin
            await_beat(beat);
            ui_in[row] = 1'b1;
            repeat (60000) @(posedge clk);
            ui_in[row] = 1'b0;
            repeat (60000) @(posedge clk);
        end
    endtask

    // Press the note that is playing on this beat again, to erase it. Called only
    // when a note is present, so the press toggles it off.
    task erase_all;
        integer b;
        begin
            for (b = 0; b < BEATS; b = b + 1) begin
                await_beat(b);
                if (note_on) press(b, pitch);
            end
        end
    endtask

    // Drive the setting pins for a beat, from the song arrays. uio_in is
    // { -, decay (unused), octave, tempo, volume }, with the decay bit tied low.
    task apply_uio;
        input integer b;
        begin
            uio_in = {2'b0, song_oct[b], song_tempo[b], song_vol[b]};
        end
    endtask

    // Check one beat: is a note playing, and is it the right one? Report the
    // settings that were active, pass or fail.
    task check_beat;
        input integer b;
        reg         want_on;
        reg [2:0]   want_pitch;
        integer     errs_before;
        begin
            want_on    = (song_note[b] != EMPTY);
            want_pitch = want_on ? song_note[b] : G4;
            errs_before = errors;

            if (note_on !== want_on) begin
                $display("beat %0d: FAIL note_on expected %0b got %0b",
                         b, want_on, note_on);
                errors = errors + 1;
            end else if (want_on && (pitch !== want_pitch)) begin
                $display("beat %0d: FAIL pitch expected %0s got %0s",
                         b, note_name(want_pitch), note_name(pitch));
                errors = errors + 1;
            end

            if (errors == errs_before)
                $display("beat %0d: pass note=%0s vol=%0d%% tempo=%0s oct=%0s",
                         b, note_name(want_on ? pitch : EMPTY), vol_pct(uio_in[1:0]),
                         tempo_name(uio_in[3:2]), oct_name(uio_in[5:4]));
        end
    endtask

    // step cursor 
    // The chip free-runs, so it cannot be stepped a beat at a time: the clock keeps
    // ticking and all a test can do is wait for the next beat to arrive. The cursor
    // is that wait with the new beat number kept in hand, which lets a test read as
    // a walk, advance then act, rather than naming every beat. It comes into its own
    // on the second and later passes round the loop, where a beat that already holds
    // a note is revisited to erase it (press its own note) or replace it (press a
    // different one).
    integer beat_cursor = 0;   // the beat the cursor is sitting on
    integer k;

    // Wait for the loop to move on to the next beat, then a little way in, clear of
    // the instant it changed. Wraps 31 -> 0 on its own.
    task next_beat;
        integer start;
        begin
            start = column;
            wait (column != start);
            repeat (200) @(posedge clk);
            beat_cursor = column;
        end
    endtask

    // Sit on a named beat, waiting for it to come round if it has to.
    task goto_beat;
        input integer beat;
        begin
            wait (column == beat);
            repeat (200) @(posedge clk);
            beat_cursor = beat;
        end
    endtask

    // Press a row on the beat the cursor is on. The press is over well inside a beat,
    // so it acts on exactly this one: the note already there, to erase it, or a
    // different note, to replace it.
    task press_here;
        input integer row;
        begin
            ui_in[row] = 1'b1;
            repeat (60000) @(posedge clk);
            ui_in[row] = 1'b0;
            repeat (60000) @(posedge clk);
        end
    endtask

    // Check the beat the cursor is on against what the song says should be there.
    task check_here;
        reg       want_on;
        reg [2:0] want_pitch;
        integer   errs_before;
        begin
            want_on    = (song_note[beat_cursor] != EMPTY);
            want_pitch = want_on ? song_note[beat_cursor] : G4;
            errs_before = errors;

            if (note_on !== want_on) begin
                $display("beat %0d: FAIL note_on expected %0b got %0b",
                         beat_cursor, want_on, note_on);
                errors = errors + 1;
            end else if (want_on && (pitch !== want_pitch)) begin
                $display("beat %0d: FAIL pitch expected %0s got %0s",
                         beat_cursor, note_name(want_pitch), note_name(pitch));
                errors = errors + 1;
            end

            if (errors == errs_before)
                $display("beat %0d: pass note=%0s",
                         beat_cursor, note_name(want_on ? pitch : EMPTY));
        end
    endtask

    // Erase the loop, record the song, listen and check every beat, then render
    task run_test;
        input [8*32-1:0] name;
        input            do_render;
        input [8*32-1:0] wav_name;
        integer b;
        begin
            $display("");
            $display("=== test: %0s ===", name);

            erase_all;   // start from a clean loop, whatever ran before

            for (b = 0; b < BEATS; b = b + 1)
                if (song_note[b] != EMPTY)
                    press(b, song_note[b]);

            $display("-- listening --");
            for (b = 0; b < BEATS; b = b + 1) begin
                await_beat(b);
                apply_uio(b);
                check_beat(b);
            end
            uio_in = 8'h03;   // back to defaults between tests

            if (do_render) render_song(wav_name);
        end
    endtask

    // songs
    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        // The memory is wiped for the first 32 clocks; the loop starts after that.
        wait (dut.state == 1'b1);
        repeat (10) @(posedge clk);

        // test 1: a whole tune, every feature at once 
        clear_song;
        // Bar 1, a held phrase at full volume, no shift.
        set_beat(0,  G4, 2'd3, 2'd0, 2'd0);
        set_beat(1,  B4, 2'd3, 2'd0, 2'd0);
        set_beat(2,  D5, 2'd3, 2'd0, 2'd0);
        set_beat(3,  E5, 2'd3, 2'd0, 2'd0);
        set_beat(4,  D5, 2'd3, 2'd0, 2'd0);
        set_beat(5,  B4, 2'd3, 2'd0, 2'd0);
        set_beat(6,  G4, 2'd3, 2'd0, 2'd0);
        // Bar 2, the same shape, softer and an octave up.
        set_beat(8,  A4, 2'd2, 2'd0, 2'd2);
        set_beat(9,  C5, 2'd2, 2'd0, 2'd2);
        set_beat(10, E5, 2'd2, 2'd0, 2'd2);
        set_beat(11, F5, 2'd2, 2'd0, 2'd2);
        set_beat(12, E5, 2'd2, 2'd0, 2'd2);
        set_beat(13, C5, 2'd2, 2'd0, 2'd2);
        set_beat(14, A4, 2'd2, 2'd0, 2'd2);
        // Bar 3, quiet, slow, one octave down.
        set_beat(16, G4, 2'd1, 2'd2, 2'd1);
        set_beat(17, B4, 2'd1, 2'd2, 2'd1);
        set_beat(18, D5, 2'd1, 2'd2, 2'd1);
        set_beat(19, G4, 2'd1, 2'd2, 2'd1);
        // Bar 4, a fast, loud run back down to G.
        set_beat(24, F5, 2'd3, 2'd1, 2'd0);
        set_beat(25, E5, 2'd3, 2'd1, 2'd0);
        set_beat(26, D5, 2'd3, 2'd1, 2'd0);
        set_beat(27, C5, 2'd3, 2'd1, 2'd0);
        set_beat(28, B4, 2'd3, 2'd1, 2'd0);
        set_beat(29, A4, 2'd3, 2'd1, 2'd0);
        set_beat(30, G4, 2'd3, 2'd1, 2'd0);
        run_test("whole tune", 1'b1, "song_tune.wav");

        // Songs from tb.v 
        // clear_song;
        // // Bar 1: G B D E D B G, beat 7 a rest
        // set_note(0,  G4);  set_note(1,  B4);  set_note(2,  D5);  set_note(3,  E5);
        // set_note(4,  D5);  set_note(5,  B4);  set_note(6,  G4);
        // // Bar 2: A C E F E C A, beat 15 a rest
        // set_note(8,  A4);  set_note(9,  C5);  set_note(10, E5);  set_note(11, F5);
        // set_note(12, E5);  set_note(13, C5);  set_note(14, A4);
        // // Bar 3: G B D G B D G, beat 23 a rest
        // set_note(16, G4);  set_note(17, B4);  set_note(18, D5);  set_note(19, G4);
        // set_note(20, B4);  set_note(21, D5);  set_note(22, G4);
        // // Bar 4: F E D C B A G, beat 31 a rest
        // set_note(24, F5);  set_note(25, E5);  set_note(26, D5);  set_note(27, C5);
        // set_note(28, B4);  set_note(29, A4);  set_note(30, G4);
        // run_test("melody (from tb.v)", 1'b1, "song_melody.wav");

        // test 2: setup song for the revisit test 
        // Load a small sequence with G4 on beat 0 and A4 on beat 1 so that
        // Test 4 has notes to erase and replace.
        clear_song;
        set_beat(0, G4, 2'd3, 2'd0, 2'd0);
        set_beat(1, A4, 2'd3, 2'd0, 2'd0);
        set_beat(2, B4, 2'd3, 2'd0, 2'd0);
        run_test("revisit setup", 1'b0, ""); // records the song into the chip without writing a wav

        // test 3: erase and replace on a revisit 
        // Beat 0 holds G4: press it again, to erase. Beat 1 holds A4: press F5, to
        // replace. Each press must act on its own beat and leave the other alone.
        $display("");
        $display("=== test: revisit beats ===");

        goto_beat(0);
        press_here(G4);                  // the note already there -> erase
        goto_beat(0);
        if (note_on !== 1'b0) begin
            $display("beat 0: FAIL pressing its own note should erase it, note_on=%0b",
                     note_on);
            errors = errors + 1;
        end else
            $display("beat 0: pass pressing G4 again erased it");

        goto_beat(1);
        if (note_on !== 1'b1 || pitch !== A4) begin
            $display("beat 1: FAIL neighbour changed, note_on=%0b pitch=%0s",
                     note_on, note_name(pitch));
            errors = errors + 1;
        end else
            $display("beat 1: pass neighbour still A4");

        goto_beat(1);
        press_here(F5);                  // a different note -> replace
        goto_beat(1);
        if (note_on !== 1'b1 || pitch !== F5) begin
            $display("beat 1: FAIL F5 should replace A4, note_on=%0b pitch=%0s",
                     note_on, note_name(pitch));
            errors = errors + 1;
        end else
            $display("beat 1: pass A4 replaced by F5");

        // ---- report -----------------------------------------------------------
        $fclose(vcd);
        $display("");
        if (errors == 0)
            $display("VULKOS_RESULT: PASS (all song tests passed)");
        else
            $display("VULKOS_RESULT: FAIL (%0d checks failed)", errors);
        $finish;
    end

    // Safety net: stop if something never finishes. Twenty seconds of chip time.
    initial begin
        #20000000;
        $fclose(vcd);
        $display("VULKOS_RESULT: FAIL (the loop did not finish in time)");
        $finish;
    end
endmodule
