// Drives the looper the way a person would, playing a whole tune. Each song is
// written once, as a case in load_song below, and everything else is driven from
// it: the presses record it, the checks verify it beat by beat, and the listenable
// WAV renders it. So a new test means a new case and a render call, nothing else.
//
// It first taps a button for a few microseconds only (shorter than the debounce
// window) on beat 7 and checks that the note on that beat stays silent, then
// plays the whole melody in one pass, checks every one of the 32 beats, and
// finally presses the note on beat 2 again to erase it, checking its neighbours
// are untouched.
//
// The song is a 32 beat loop in C, four beats a second so the whole loop lasts 8
// seconds. Four bars of eight beats: two rising and falling phrases, an arpeggio,
// then a descending run that resolves to G:
//
//   beat   0   1   2   3   4   5   6   7   8   9  10  11  12  13  14  15
//   note  G4  B4  D5  E5  D5  B4  G4   .  A4  C5  E5  F5  E5  C5  A4   .
//
//   beat  16  17  18  19  20  21  22  23  24  25  26  27  28  29  30  31
//   note  G4  B4  D5  G4  B4  D5  G4   .  F5  E5  D5  C5  B4  A4  G4   .
//
// The clock is the chip's 50 MHz, but the tempo is overridden (BPM below) so the
// 32 beat loop fits inside the time a run is given. Pitches are set by the clock,
// not the tempo, so they are unaffected.
//
// The volume is driven on uio_in[1:0]: 00 = 0 %, 01 = 25 %, 10 = 50 %, 11 = 100 %,
// scaling the note. The checks report the level each beat plays at, and one
// rendered file sweeps through every level.
//
// The octave is driven on uio_in[5:4]: 00 = as written, 01 = one octave down,
// 10 = one octave up, 11 = two octaves up, shifting the pitch of every note. One
// rendered file steps through every octave, so the shift can be heard as well as
// read.
//
// The tempo is driven on uio_in[3:2]: 00 = BPM, 01 = 2x, 10 = x1/2 (11 also
// gives x1/2; the old x1/4 speed has been removed from the design). One rendered
// file steps through every speed, so the tempo can be heard as well as read.
//
// There is no decay envelope: it has been removed from the design, so every beat
// holds a flat tone.
//
//   music_loop.wav        the sound, recorded from the audio pin. Appears under
//                         Outputs: click it to listen. It plays faster than the
//                         real chip, because of the tempo override.
//   music_loop_slow.wav   the listenable render of the tune at full volume, kept
//                         for the old name.
//   music_dynamic.wav     one file whose volume changes beat by beat, a crescendo
//                         across the loop, so every volume can be heard in a
//                         single file.
//   music_oct_sweep.wav   one file whose octave changes each bar, so the whole
//                         octave range can be heard in a single file.
//   music_tempo_sweep.wav one file whose tempo changes every bar, so the whole
//                         tempo range can be heard in a single file.
//   music_scale.wav       a second, different song, rendered the same way, to show
//                         the renderer carries over to a new tune.
//   music_loop.vcd        a small waveform of the audio, the column, the pitch,
//                         note_on, btn_state, the ui_in pins and the drum gate,
//                         for Open waves.
`timescale 1us / 1ns
`default_nettype none

module tb;
    reg        clk = 1'b0;
    reg        rst_n = 1'b0;
    reg  [7:0] ui_in  = 8'h00;
    reg  [7:0] uio_in = 8'h03;   // volume input, uio_in[1:0]; 3 = 100 %
    wire [7:0] uo_out, uio_out, uio_oe;

    // 50 MHz clock: one tick every 20 nanoseconds (0.02 microseconds).
    always #0.01 clk = ~clk;

    // BPM is overridden to 6000, far above the design's own 240, so a whole 32
    // beat loop fits inside the time a run is given. The note pitches do not
    // change, because they depend on CLOCK_HZ alone.
    tt_um_music_loop #(.BPM(6000)) dut (
        .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n)
    );

    wire audio = uo_out[0];

    // The note codes, the same as in the design. The code is also the button row,
    // so code G4 means row 0, and so on.
    localparam G4 = 3'd0, A4 = 3'd1, B4 = 3'd2, C5 = 3'd3,
               D5 = 3'd4, E5 = 3'd5, F5 = 3'd6, EMPTY = 3'd7;

    integer errors = 0;
    integer i, v;

    // ---- note and volume names ------------------------------------------------
    // The two lookups the reports use, so a line reads "note=A4 volume=100%".
    // EMPTY maps to "--", which is how a rest is shown.
    function [8*2-1:0] note_name;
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

    // ---- the song -------------------------------------------------------------
    // One code per beat; EMPTY is a rest. The same table drives the presses, the
    // checks and the rendered WAV, so they can never drift apart.
    reg [2:0] tune [0:31];

    task load_song;
        input integer which;
        integer k;
        begin
            // Clear first, so a shorter song does not inherit the last one's tail.
            for (k = 0; k < 32; k = k + 1) tune[k] = EMPTY;

            case (which)
                0: begin
                    // Bar 1: G B D E D B G
                    tune[0]  = G4;  tune[1]  = B4;  tune[2]  = D5;  tune[3]  = E5;
                    tune[4]  = D5;  tune[5]  = B4;  tune[6]  = G4;  tune[7]  = EMPTY;
                    // Bar 2: A C E F E C A
                    tune[8]  = A4;  tune[9]  = C5;  tune[10] = E5;  tune[11] = F5;
                    tune[12] = E5;  tune[13] = C5;  tune[14] = A4;  tune[15] = EMPTY;
                    // Bar 3: G B D G B D G
                    tune[16] = G4;  tune[17] = B4;  tune[18] = D5;  tune[19] = G4;
                    tune[20] = B4;  tune[21] = D5;  tune[22] = G4;  tune[23] = EMPTY;
                    // Bar 4: F E D C B A G
                    tune[24] = F5;  tune[25] = E5;  tune[26] = D5;  tune[27] = C5;
                    tune[28] = B4;  tune[29] = A4;  tune[30] = G4;  tune[31] = EMPTY;
                end
                default: begin
                    // A rising run up the scale, one bar repeated four times: a
                    // second, different song, to show a new test is a new case.
                    for (k = 0; k < 32; k = k + 1)
                        case (k % 8)
                            0:       tune[k] = G4;
                            1:       tune[k] = A4;
                            2:       tune[k] = B4;
                            3:       tune[k] = C5;
                            4:       tune[k] = D5;
                            5:       tune[k] = E5;
                            6:       tune[k] = F5;
                            default: tune[k] = G4;   // back to the bottom, to repeat
                        endcase
                end
            endcase
        end
    endtask

    // ---- the waveform ---------------------------------------------------------
    // Written by hand rather than with $dumpvars, so the 50 MHz clock does not fill
    // the file. Only the signals worth looking at are recorded, and only when one
    // of them changes.
    integer    vcd;
    integer    vcd_time = -1;
    wire [4:0] column    = dut.column;
    wire [2:0] pitch     = dut.pitch;
    wire       note_on   = dut.note_on;
    wire [6:0] btn_state = dut.btn_state;
    wire [7:0] ui_in_w   = ui_in;      // the button and mode pins, as driven

    initial begin
        vcd = $fopen("music_loop.vcd", "w");
        $fwrite(vcd, "$timescale 1us $end\n");
        $fwrite(vcd, "$scope module tb $end\n");
        $fwrite(vcd, "$var wire 1 a audio $end\n");
        $fwrite(vcd, "$var wire 5 c column $end\n");
        $fwrite(vcd, "$var wire 3 p pitch $end\n");
        $fwrite(vcd, "$var wire 1 n note_on $end\n");
        $fwrite(vcd, "$var wire 7 b btn_state $end\n");
        $fwrite(vcd, "$var wire 8 i ui_in $end\n");
        $fwrite(vcd, "$upscope $end\n$enddefinitions $end\n");
    end

    always @(audio or column or pitch or note_on or btn_state or ui_in_w) begin
        // Several signals can change in the same instant, and a time may only be
        // written once.
        if ($time != vcd_time) begin
            $fwrite(vcd, "#%0d\n", $time);
            vcd_time = $time;
        end
        $fwrite(vcd, "%ba\nb%b c\n%b p\n%b n\nb%b b\nb%b i\n",
                audio, column, pitch, note_on, btn_state, ui_in_w);
    end

    // ---- recording ------------------------------------------------------------
    // The pin is sampled every 2500 clock ticks, 20,000 samples a second, one byte
    // a sample, a little above or below the middle. Very quiet on purpose: turn the
    // volume up rather than the recording.
    localparam [7:0] SAMPLE_HIGH = 8'd130;
    localparam [7:0] SAMPLE_LOW  = 8'd126;
    localparam SAMPLE_RATE = 20000;
    localparam MAX_SAMPLES = 2400000;   // two minutes

    reg [7:0] recording [0:MAX_SAMPLES - 1];
    integer   samples = 0;
    integer   divider = 0;

    always @(posedge clk) begin
        if (rst_n) begin
            divider <= (divider == 2499) ? 0 : divider + 1;
            if (divider == 0 && samples < MAX_SAMPLES) begin
                recording[samples] = audio ? SAMPLE_HIGH : SAMPLE_LOW;
                samples = samples + 1;
            end
        end
    end

    // A WAV file is a 44 byte header and then the samples. Every field of the header
    // is four bytes, written here as 32 bit words.
    task write_wav;
        integer file, i;
        begin
            file = $fopen("music_loop.wav", "wb");
            $fwrite(file, "%u", 32'h46464952);        // "RIFF"
            $fwrite(file, "%u", 36 + samples);        // bytes that follow
            $fwrite(file, "%u", 32'h45564157);        // "WAVE"
            $fwrite(file, "%u", 32'h20746d66);        // "fmt "
            $fwrite(file, "%u", 32'd16);              // size of the format block
            $fwrite(file, "%u", 32'h00010001);        // plain samples, one channel
            $fwrite(file, "%u", SAMPLE_RATE);         // samples a second
            $fwrite(file, "%u", SAMPLE_RATE);         // bytes a second
            $fwrite(file, "%u", 32'h00080001);        // one byte a sample, 8 bits
            $fwrite(file, "%u", 32'h61746164);        // "data"
            $fwrite(file, "%u", samples);             // bytes of sound
            for (i = 0; i < samples; i = i + 1) $fwrite(file, "%c", recording[i]);
            $fclose(file);
        end
    endtask

    // ---- a listenable copy of the song ----------------------------------------
    localparam SONG_RATE    = 20000;             // samples a second
    localparam BEAT_SAMPLES = SONG_RATE / 4;     // a quarter second a beat, 4 beats a second
    localparam SONG_LEN     = 32 * BEAT_SAMPLES; // the whole 8 second loop
    localparam PERC_SAMPLES = BEAT_SAMPLES >> 3; // the drum's hit, first eighth of a beat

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

    // The rendered files are software, so they are not limited to the pin's two
    // levels: the samples swing well either side of the middle and the level scales
    // how far. That makes the four volumes clearly audible, which the pin's own two
    // counts (130/126) are too fine to show.
    localparam integer RENDER_MID  = 128;
    localparam integer RENDER_HIGH = 224;   // 128 + 96
    localparam integer RENDER_LOW  = 32;    // 128 - 96

    // Amplitude in percent for each beat: 0 is silent, 100 is the full swing.
    // render_song reads this array, one entry per beat, so a single file can hold
    // a different volume on every beat rather than one level for the whole song.
    integer beat_amp [0:31];

    // Octave code per beat: 0 = as written, 1 = one octave down, 2 = one octave
    // up, 3 = two octaves up, the same codes the design reads on uio_in[5:4].
    // render_song reads this array too, so a single file can change octave from
    // beat to beat rather than holding one octave throughout.
    integer beat_oct [0:31];

    // Samples per beat: the default is BEAT_SAMPLES, a quarter second at four
    // beats a second. The design scales its beat the same way on uio_in[3:2] (x2
    // is half the samples, x1/4 is four times), so render_song reads this array
    // per beat and one file can change speed from bar to bar.
    integer beat_len [0:31];

    // The envelope on or off per beat, the same bit the design reads on uio_in[6].
    // render_song reads it per beat, so one file can hold both the held sound and
    // the plucked one.
    integer beat_decay [0:31];

    // Sensible defaults, so a render called before any set_* task still writes a
    // full length file at the normal tempo with no envelope.
    initial begin
        for (i = 0; i < 32; i = i + 1) begin
            beat_amp[i]   = 100;
            beat_oct[i]   = 0;
            beat_len[i]   = BEAT_SAMPLES;
            beat_decay[i] = 0;
        end
    end

    // Fill every beat with the same level, for a uniform render.
    task set_flat_vol;
        input [1:0] level;
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1) beat_amp[b] = vol_pct(level);
        end
    endtask

    // A crescendo: quiet on beat 0, full on the last beat, a straight line
    // between, so one file ramps through every volume.
    task set_ramp_vol;
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1) beat_amp[b] = (b * 100) / 31;
        end
    endtask

    // Fill every beat with the same octave, for a uniform render.
    task set_flat_oct;
        input [1:0] level;
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1) beat_oct[b] = level;
        end
    endtask

    // Step the octave through as written, one down, one up and two up, one bar of
    // eight beats each, so one file sweeps the whole range.
    task set_ramp_oct;
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1)
                case (b / 8)
                    0:       beat_oct[b] = 0;   // as written
                    1:       beat_oct[b] = 1;   // one octave down
                    2:       beat_oct[b] = 2;   // one octave up
                    default: beat_oct[b] = 3;   // two octaves up
                endcase
        end
    endtask

    // Fill every beat with the same tempo, for a uniform render. The codes are the
    // same as uio_in[3:2]: 0 = x1, 1 = x2, 2 = x1/2, 3 = x1/4.
    task set_flat_tempo;
        input [1:0] level;
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1)
                case (level)
                    2'd1:    beat_len[b] = BEAT_SAMPLES / 2;   // double speed
                    2'd2:    beat_len[b] = BEAT_SAMPLES * 2;   // half speed
                    2'd3:    beat_len[b] = BEAT_SAMPLES * 4;   // quarter speed
                    default: beat_len[b] = BEAT_SAMPLES;       // x1 (as written)
                endcase
        end
    endtask

    // Step the tempo through x1, x2, half and quarter speed, one bar of eight
    // beats each, so one file sweeps the whole range.
    task set_ramp_tempo;
        integer b;
        begin
            for (b = 0; b < 32; b = b + 1)
                case (b / 8)
                    0:       beat_len[b] = BEAT_SAMPLES;       // x1
                    1:       beat_len[b] = BEAT_SAMPLES / 2;   // x2
                    2:       beat_len[b] = BEAT_SAMPLES * 2;   // half speed
                    default: beat_len[b] = BEAT_SAMPLES * 4;   // quarter speed
                endcase
        end
    endtask

    // Render one song to a wav. The song is tune[] and the volume per beat is
    // beat_amp[], both set by the caller first (load_song and set_flat_vol /
    // set_ramp_vol). Reading the volume per beat, rather than one level for the
    // whole file, is what lets a single wav mix volumes.
    task render_song;
        input [8*32-1:0] filename;   // up to 31 characters, plus the terminator
        input            with_perc;  // 1 = mix the drum in, 0 = the tune on its own
        integer file, beat, s, half, half_safe, amp, amp_eff, total, blen;
        reg     tone_bit, drum, mixed;
        reg [15:0] rnd;
        begin

            // The file is as long as its beats add up to, so a file whose tempo
            // changes from bar to bar is still described honestly in its header.
            // With every beat at the default length this is SONG_LEN exactly, so
            // the uniform renders are unchanged.
            total = 0;
            for (beat = 0; beat < 32; beat = beat + 1) total = total + beat_len[beat];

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

            // The drum's noise source, the same maximal length LFSR as the design.
            // One step a sample rather than one a clock is far cheaper and sounds
            // the same at 20 kHz: the chip's faster stream aliases to white noise
            // at this rate in any case.
            rnd = 16'hACE1;

            for (beat = 0; beat < 32; beat = beat + 1) begin
                // This beat's height, so the volume can change from beat to beat,
                // and its length, so the tempo can change from beat to beat too.
                amp  = beat_amp[beat];
                blen = beat_len[beat];

                // Half a cycle of this beat's note, in samples, scaled by this
                // beat's octave the same way the design scales its half period.
                half = half_samples(tune[beat]);
                case (beat_oct[beat])
                    2'd1:    half = half * 2;   // one octave down
                    2'd2:    half = half / 2;   // one octave up
                    2'd3:    half = half / 4;   // two octaves up
                    default: ;                  // as written
                endcase

                // A rest has no half period, so keep the divisor non-zero for the
                // guard.
                half_safe = (half == 0) ? 1 : half;

                for (s = 0; s < blen; s = s + 1) begin
                    if (s >= blen - (blen >> 3))
                        tone_bit = 1'b0;   // the design's silence at the end of a beat
                    else
                        tone_bit = (half == 0) ? 1'b0 : (((s / half_safe) % 2) ? 1'b1 : 1'b0);

                    // The drum, mixed in the same way as the chip: ORed onto the
                    // note, and only inside the short hit at the start of a beat.
                    rnd  = {rnd[14:0], rnd[15] ^ rnd[13] ^ rnd[12] ^ rnd[10]};
                    drum = (with_perc && (s < PERC_SAMPLES)) ? rnd[0] : 1'b0;

                    // Centred samples: silence is the middle, a full note is
                    // RENDER_HIGH or RENDER_LOW, and the volume scales the distance
                    // from the middle, so both halves of the square shrink towards it.
                    // There is no envelope: the design holds every beat flat.
                    amp_eff = amp;

                    mixed = tone_bit | drum;
                    $fwrite(file, "%c", RENDER_MID + (mixed ? ((amp_eff * (RENDER_HIGH - RENDER_MID)) / 100)
                                                            : ((amp_eff * (RENDER_LOW  - RENDER_MID)) / 100)));
                end
            end
            $fclose(file);
        end
    endtask

    // Every file this run writes, from one place, so the list is easy to extend.
    task render_all;
        begin
            // The tune at full volume, at the written octave and at the normal
            // tempo: the plain render, kept under the old name.
            set_flat_oct(2'd0);
            set_flat_tempo(2'd0);
            set_flat_vol(2'd3);
            render_song("music_loop_slow.wav", 1'b0);

            // One file whose octave steps each bar, so the whole octave range can
            // be heard in a single render.
            set_ramp_oct;
            render_song("music_oct_sweep.wav", 1'b0);

            // One file whose tempo steps each bar, so the whole tempo range can be
            // heard in a single render.
            set_flat_oct(2'd0);
            set_ramp_tempo;
            render_song("music_tempo_sweep.wav", 1'b0);
        end
    endtask

    // ---- driving and checking -------------------------------------------------
    // Wait until the beat we want is playing, then a little way into it, so we are
    // clear of the instant it changed.
    task await_beat;
        input integer beat;
        begin
            wait (column == beat);
            repeat (200) @(posedge clk);
        end
    endtask

    // A proper press: hold the button long enough for the debounce to believe it.
    // 1.2 ms of holding and 1.2 ms of release both fit inside one 10 ms beat.
    task press;
        input integer beat;
        input integer row;
        begin
            await_beat(beat);
            ui_in[row] = 1'b1;
            repeat (60000) @(posedge clk);   // 1.2 ms, past the 1 ms debounce
            ui_in[row] = 1'b0;
            repeat (60000) @(posedge clk);   // let it settle back
        end
    endtask

    // A tap: 100 ns, far shorter than the debounce, so it must be ignored.
    task tap;
        input integer beat;
        input integer row;
        begin
            await_beat(beat);
            ui_in[row] = 1'b1;
            repeat (5) @(posedge clk);
            ui_in[row] = 1'b0;
            repeat (60000) @(posedge clk);
        end
    endtask

    // On a given beat, check whether a note plays and, if so, which one.
    task check_beat;
        input integer beat;
        input         want_on;
        input [2:0]   want_pitch;
        integer errs_before;
        begin
            await_beat(beat);
            errs_before = errors;
            if (note_on !== want_on) begin
                $display("beat %0d: note_on expected %0b got %0b", beat, want_on, note_on);
                errors = errors + 1;
            end else if (want_on && (pitch !== want_pitch)) begin
                $display("beat %0d: pitch expected %0d got %0d", beat, want_pitch, pitch);
                errors = errors + 1;
            end
            if (errors == errs_before)
                $display("beat %0d: ok   note=%s volume=%0d%%",
                         beat, note_name(note_on ? pitch : EMPTY), vol_pct(uio_in[1:0]));
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        // The memory is wiped for the first 32 clocks; wait for that to finish.
        repeat (64) @(posedge clk);

        load_song(0);

        // A tap on beat 7, which is a rest in the tune: it must leave that beat
        // empty, which the sweep below then checks.
        $display("tapping beat 7 (too short to count)");
        tap(7, 0);

        $display("recording the melody");
        for (i = 0; i < 32; i = i + 1)
            if (tune[i] != EMPTY)
                press(i, tune[i]);

        $display("listening to the whole loop");
        for (i = 0; i < 32; i = i + 1)
            check_beat(i, tune[i] != EMPTY, (tune[i] == EMPTY) ? G4 : tune[i]);

        $display("pressing beat 2 again to erase its note");
        press(2, tune[2]);
        check_beat(2,  1'b0, G4);              // gone
        check_beat(0,  1'b1, tune[0]);         // neighbours untouched
        check_beat(10, 1'b1, tune[10]);

        // A volume demo: step the input through all four levels and report what is
        // playing and how loudly, so the volume path is exercised and visible in
        // the log as well as in the wav files below.
        $display("stepping the volume input through all four levels");
        for (v = 0; v < 4; v = v + 1) begin
            uio_in[1:0] = v[1:0];
            await_beat(16 + v);
            $display("beat %0d: note=%s volume=%0d%%", 16 + v,
                     note_name(pitch), vol_pct(uio_in[1:0]));
        end
        uio_in[1:0] = 2'd3;   // back to full for the recording below
        repeat (700000) @(posedge clk);

        write_wav;
        render_all;
        // A dynamic render: one file whose volume changes beat by beat, a
        // crescendo from quiet to full, to show a single wav can mix volumes.
        set_flat_oct(2'd0);   // this file varies volume only, at the current octave
        set_flat_tempo(2'd0); // and at the normal tempo
        set_ramp_vol;
        render_song("music_dynamic.wav", 1'b0);
        // A second, different song rendered the same way, to show a new test is a
        // new load_song case and a render call, nothing more.
        load_song(1);
        set_flat_vol(2'd3);
        set_flat_oct(2'd0);
        set_flat_tempo(2'd0);
        render_song("music_scale.wav", 1'b0);
        $fclose(vcd);
        $display("Wrote music_loop.wav: %0d samples.", samples);
        $display("Wrote music_loop_slow.wav: the tune at full volume.");
        $display("Wrote music_dynamic.wav: one file, a crescendo across the beats.");
        $display("Wrote music_oct_sweep.wav: one file, octave changing each bar.");
        $display("Wrote music_tempo_sweep.wav: one file, tempo changing each bar.");
        $display("Wrote music_scale.wav: a second song, rendered the same way.");

        if (errors == 0) $display("VULKOS_RESULT: PASS (tap ignored, 32 notes recorded, played back and one erased)");
        else             $display("VULKOS_RESULT: FAIL (%0d checks failed)", errors);
        $finish;
    end

    // Safety net: stop if something never finishes. Ten seconds of chip time.
    initial begin
        #10000000;
        load_song(0);   // render something sensible even if the run was cut short
        write_wav;
        render_all;
        $fclose(vcd);
        $display("VULKOS_RESULT: FAIL (the loop did not finish in time)");
        $finish;
    end
endmodule
