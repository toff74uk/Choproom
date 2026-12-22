# Light Studio

A native sampler and beat maker for iPhone and iPad. Open the song menu at the top left to start a song or explore an editable demo. Press Play to hear its arrangement. Stop playback before changing projects.

## Try the demos

| Project | Tempo | What to try |
| --- | --- | --- |
| Disco Circuit | 124 BPM | Open the disco-house arrangement and try the chord chops. |
| Night Bus · Hip-hop | 92 BPM | Listen for the swung hats and late snare. Solo Tine keys to hear how the attack fades into the chord. Try switching the patch while the hook loops. |
| Fault Line · Rock | 142 BPM | Solo the two rhythm guitars in turn. They use separate generated string takes. In the half-time section, try muting the second snare and listen for the change in weight. |

Night Bus has six tracks over 32 bars. Fault Line has seven tracks over 40 bars. Each four-bar phrase has a matching Jam row. The first time you open either song, Light Studio generates the audio locally. It saves your edits in that song’s own folder and reopens them next time.

## Edit a pattern

Open a part from Song or Jam. Drum Rack parts open in **Sequencer**, instruments in **Piano Roll**. Use the tabs under **Edit** to switch views while the music plays. Both views share the part, selected hits and current lane. Tap **?** to see the guide.

| View | Best for | How edits are kept |
| --- | --- | --- |
| **Piano Roll** | Draw, resize, box-select and fine-tune notes. | **DIRECT** updates the part immediately. If a draft exists, edits stay in that draft. |
| **Sequencer** | Tap steps, build rhythms and try arpeggios. | Edits create a **DRAFT**. Preview it in either view, then **Commit** or **Discard**. |

Commit before exporting, recording, switching projects or quitting. Switching tabs keeps playback running and clears each view’s local undo history.

The rack starts at the bottom left. Both editors put pad 1 on the bottom row by default. To reverse the rows, open the song menu → **Settings → Drum lane order → Top to bottom**. You can also use **?** in Edit. This device preference changes only the vertical drum rows. Samples, MIDI assignments and patterns stay in place.

## Find a sound

On a Light Synth instrument, choose **Edit → Sound → Bank**. Tap the category at the left, then use the arrows to see the rest of that category. Tap a sound to switch engines and parameters together. Play the keyboard or keep a part running to compare sounds. New notes use the selected patch. Use the save button to make your own copy.

The 64 new sounds include 12 keys, 8 pads, 8 basses, and 6 each of swells, risers, FX, leads, plucks and stabs. They use all four Light Synth engines and six new wavetables.

- **Piano 12** and **Piano 12 Short** suit offbeat house chords. Try a firmer key strike for a brighter attack. **Mixer → Hammer** changes the strike and the paired strings.
- **Midnight Tines** and **Quartz EP** use FM. **Operators → FM decay** sets how quickly the bright overtones recede. Zero holds the modulation index steady.
- **Velvet Ladder** layers three gently detuned oscillators under a moving low-pass filter. Try a held chord with the modulation wheel.
- Hold **Runway 2s** for two seconds to hear the full rise. In **Modulation**, set **Sweep** in semitones and **Filter attack** for the duration. A negative sweep falls. Releasing a key holds the current pitch during the release tail.

These are original sounds. The design references include [M1 house piano and organ](https://www.musicradar.com/news/how-to-create-classic-house-sounds-with-the-korg-m1-and-when-to-use-them), [Yamaha FM electric pianos](https://uk.yamaha.com/files/download/other_assets/4/314394/cp1_en_ig_a0.pdf) and [Minimoog oscillator and filter controls](https://api.moogmusic.com/sites/default/files/2022-11/Minimoog_Model_D_Manual.pdf).

## Original pad workspace

Existing sessions can add the demo from **Studio menu → Add disco-house demo**. It uses a free bank and pattern at the current session tempo.

The workspaces share flat charcoal panels, restrained blue selection states and plain text tabs: **Pads, Seq, Sample, Mix, Master**. Red indicates recording and green meters show audio level.

Tap **BPM** beside Play to type the session tempo or adjust it by one BPM, then tap **Set**.

## Make a beat

1. Play bank A or import a sample from Files using the folder button. Tap the mic to record, then tap Stop to keep the take.
2. Open **Sample** and choose **Transient** for attack detection, **Equal** for 1–16 equal slices, **Grid** for bars, half notes or quarter notes at the project tempo, or **Manual** to place cuts by tapping. Manual snap uses sixteenth notes. Pinch to zoom, drag to pan, and drag the START or END handle to trim. Split, merge and remove edit the selected slice. The Start and End knobs below the waveform set trim times. Drag up or down to adjust them, or use the + and − buttons under Slice to move one frame. In Transient mode, turn Sensitivity to change how many attacks become cuts. Undo reverses a whole drag in one step.
3. Use **Pads** to audition up to 16 regions, or **Slice** to nudge boundaries by one sample, reverse playback or choose One shot, Note on or Loop. Note on stops on release. Loop repeats while held. Choose a bank and tap **Send** to map the regions, or use **Send slice** for one destination. Moving a marker leaves previously mapped sounds playing their assigned ranges until you send again.
4. In **Edit pad**, sample pads default to **Stretch**. Set length to 25–400% or fit the slice to 1–32 beats at the tempo of the next hit. Pitch moves independently by up to two octaves. **Repitch** links speed and note like a traditional sampler. Previously tuned pads reopen in Repitch. Use the same editor for level, pan, semitone tuning, reverse, hold-to-play, mute and choke groups.
5. Open **Seq** for the step grid. Press a track name or pad number to select the track and preview its assigned sound, even during overdub. Hold gated sounds and release to stop. Tap **M** to mute, or tap a step to toggle a hit. Hold a step to edit velocity (1–127), chance (0–100%) and ratchets (1–4 evenly spaced hits). Changes apply immediately. Turn on **VEL** and drag vertically on the sequence blocks to change velocity. The waveform button previews and assigns samples or chops. The **Track** panel holds step interval (1/16 through 1/2), note length (Natural or 1–128 sixteenths), track loop length, pattern length, tempo, swing and automation. Each of the four patterns supports 1–32 beats; shorter tracks repeat within the pattern. The arrows page through eight steps on narrower screens or sixteen on wider screens, with a pinned inspector when space permits. Editing pauses playhead following; tap **Follow playhead** to resume. Chance is checked once per ratchet roll, with repeatable variation after starting transport. The record-circle button overdubs live pad hits onto the nearest sixteenth.
6. Use **Mixer** to set each pad’s volume, mute or solo across all four banks. Open a pad’s **FX → Add FX** for its own built-in processors and one stereo AUv3 insert. Choose **Enable instrument channel** on a mapped instrument pad to give its note an independent audio path. Use **Master → Add FX** to set low-pass or high-pass filtering, compression, saturation, bitcrushing, tempo delay and room reverb on the master bus.
7. Open **Studio menu → Plug-ins** or **Master → Add FX → AUv3 effect** for the master insert. Choose one installed AUv3 instrument and one stereo master insert. Loading the first instrument maps 16 chromatic notes to the last empty bank. Use the slot’s mapping control to choose another bank. The pads play notes on touch and release them on lift. Recorded step notes last one sixteenth including swing. **Open** shows the plug-in’s editor, or its published parameters and presets when a custom editor is unavailable.
8. **Export WAV** shares the full pattern of stereo 44.1 kHz, 16-bit audio with the effects printed. **Resample** puts the same pattern back in the library to chop again. Both use the live audio engine and end on the loop boundary.

Each mixer channel runs through its built-in FX, its AUv3 insert and its fader. Channels sum into the master rack and master AUv3 insert. Mute takes priority over solo; soloed pads in different banks play together. Export and resampling pause transport and render the full chain through the loaded plug-ins, preserving the active sound. Plug-ins receive the session tempo and loop position. The host supports stereo main-bus units at 44.1 kHz. Missing plug-ins are identified on restore and must be restored or removed before bouncing. The current session, plug-in state and audio files save locally. Playback uses up to 32 voices. A session holds up to 32 mono or stereo files, with a limit of two minutes per file and five minutes of decoded stereo audio in total. Light Studio supports both landscape directions on iPhone and iPad. On Pads, the Pads grid occupies half the screen. The studio menu lets you swap sides.

## Mixer and effects

**Mixer** shows eight vertical strips in landscape, plus a fixed Master fader. Use the arrows to page through channels and A–D to switch banks. Drag a pan knob sideways or tap a channel name for FX. Each strip has separate Mute and Solo buttons. Mute All and Solo All set or clear the corresponding buttons across every bank and bus. Choose **Pads → Bus channels** to ride your bus faders. Master output sits after the master effects in playback and WAV export.

Choose **Mixer → Create bus**, name it Drums or Instruments, and select pads across banks. You can also save an empty bus and add pads later. A grouped pad feeds its bus exclusively. The bus applies stock FX and its fader before sending the mix to Master. Ungrouped pads feed Master directly. Instrument pads gain an independent audio channel when assigned. Each pad shows its destination in the mixer.

Choose **Master → Filter** for a low-pass or high-pass with a selectable slope from 6 to 96 dB/octave. The cutoff and slope shape both playback and WAV export. Resonance is available from 12 dB/octave upwards. Saved low-pass filters open at their original cutoff, resonance and 12 dB/octave slope.

Choose **Master → Parametric EQ** for a live stereo spectrum from 20 Hz to 20 kHz. The dashed grey input and blue output spectra use the left dBFS scale. The gold curve uses the right EQ gain scale and the same coefficients as playback and WAV export. Tap a numbered node to select a band. Drag horizontally to tune frequency and vertically to adjust gain. Use the knobs for finer adjustment. Choose Bell, Low shelf, High shelf or Notch and adjust Q. The H and L handles set the high-pass and low-pass frequencies. Each cut has independent 6, 12, 18, 24, 30, 36, 48, 72 or 96 dB/octave Butterworth slopes. Earlier projects keep their original four bell frequencies, Q and 12 dB/octave cuts.

Use **Band on/off** to audition one band's contribution, **Bypass** for the entire EQ, and **A ⇄ B** to compare two EQ setups. The first switch copies the current setup to B. Each slot retains its band, slope and EQ output settings with the project. Tap Pre or Post to hide a trace, pause to freeze the spectrum while adjusting the EQ, and use the scales menu to change spectrum depth or EQ zoom. The analyser uses a 4,096-sample Hann window and combines stereo channel power. All stock Master panels show the actual spectra at their stage. Compressor keeps its input/output curve over the spectrum with its own threshold, knee and ratio axes. The same EQ and cut controls are available on pads and buses.

Compressor adds threshold, ratio, attack, release, soft knee, makeup gain and dry/wet. Room reverb adds decay, pre-delay, size, damping, low-cut, stereo width and dry/wet. Bitcrusher adds bit depth, sample rate reduction, input drive, low-pass and dry/wet. These controls affect the native DSP on pads, buses and master, including exported audio. Existing projects retain their original effect algorithms until you edit the new parameters. New effects start with the expanded controls. The new detailed parameters are saved with the session; performance/MIDI automation continues to use the existing macro controls.

Enable **Write automation**, play a pattern and move a pad volume, pan or stock FX control. Open **Seq → Track → Automation** to select a pad or the master, choose a control, and add, adjust or remove a point at a sixteenth-note step. The pattern holds each value until its next point, including across the loop boundary. Export and resample include those moves.

## Master limiter

Choose **Master → Add FX → Master limiter**. The stereo-linked limiter follows the master insert. It provides input gain in dB, a sample ceiling in dBFS and release in milliseconds. The output meters measure 4× reconstructed true peak, 400 ms momentary loudness and gated integrated loudness after the master fader. Reset measurements and play the entire arrangement to measure a pass. Intersample peaks can exceed the sample ceiling. Back off the ceiling if the true-peak reading exceeds your delivery target.

CD / PCM starts at −0.3 dBFS with a −9 LUFS reference, MP3 / lossy at −2 dBFS with a −14 LUFS reference, and Streaming at −1 dBFS with a −14 LUFS reference. These are editable mastering starting points. Loudness references do not change gain automatically. WAV export and resampling include the limiter. Check the decoded MP3 separately when delivering an encoded file.

## Perform (track studio)

The permanent **PERFORM** tab is a song controller surface. Open **Edit layout → Add** to place a knob, fader, toggle, momentary button, XY pad, instrument keyboard, sample trigger or transport button. Drag tiles to move them; tap an edited tile to name it, pick its destination, colour, range, position and size. Select **Done** to play. Knobs/faders control mixer levels, pan, native synth controls and stock FX macros; switches additionally support mute, solo and FX bypass. XY axes are separately assignable. A keyboard plays its instrument (including an AUv3 instrument), and its MIDI keys button routes incoming notes to that track. On-screen pitch and modulation are available for Light Synth.

Layouts save with the song. The layout menu creates, duplicates, renames, deletes and saves reusable presets. Loading a preset remaps tracks or buses only by existing UUID or unambiguous matching name; reassign missing destinations in Edit. MIDI mappings are project-local. Learn in **Mix**, **Rack Mix** or **Perform**: tap Learn, tap the target (X or Y for the XY pad), then move or press the hardware control. Continuous controls use pickup. Physical mappings to tracks and rack pads use stable track IDs, not the selected bank. The song's MIDI Settings show assigned targets and let you remove them. Perform controls affect the live mix and stored parameter settings; native track timeline parameter automation is not yet implemented. Record captures notes/hits into an existing recordable part.

**Original demo** now opens a separate track-based project. An existing original demo folder is copied once, without modifying the bank-based source; its notes, arrangement, source samples and stock mix are converted to the current track structure. Legacy scene automation is not converted into track automation. The old workspace remains labelled as an archive.

## Legacy Perform

Open **Perform** from Pads or the studio menu. French House and Hip Hop provide ready-mapped stock controls. **Load groove** adds an eight-beat stock rhythm to an empty pattern and sets its tempo. Choosing a sheet on its own keeps the current song playing. Drag a knob up or down, move a fader, or hold a switch and lift to release its effect. **Edit controls** lets you name each control, choose its pad or the master, select a parameter and set a switch’s held value. Set each control’s **Minimum** and **Maximum** by hand or capture either from the current mix. Rename pads in **Edit pad → Pad name**. **Custom** starts empty and saves with the session.

## Build and test

Open `LightStudio.xcodeproj` in Xcode 27, select **LightStudio**, then choose an iPhone or iPad simulator and run. Minimum deployment target is iOS/iPadOS 17. For a personal device, select your Apple development team in Signing & Capabilities. Use Product → Test to check import, pad mapping, resampling, export and session restore.

The SwiftUI interface uses AVFoundation for device I/O, capture and decoding. A C11 stereo engine provides sample playback, the sequencer and effects. Run the following checks on macOS or Linux with C11 and C++17 support.

```sh
out="$(mktemp -d)"
cc -std=c11 -Wall -Wextra -Werror -O2 -c Tests/audio_test.c -o "$out/test.o"
cc -std=c11 -Wall -Wextra -Werror -O2 -c AudioCore/ChopAudio.c -o "$out/engine.o"
c++ -std=c++17 -O3 -c AudioCore/StretchBridge.cpp -o "$out/stretch.o"
c++ "$out/test.o" "$out/engine.o" "$out/stretch.o" -lm -o "$out/light-studio-test"
"$out/light-studio-test"
```

GitHub Actions checks the audio engine on Linux before running the app integration tests on iPhone and iPad in parallel. New pushes cancel superseded checks on the same branch. The two simulators share an Xcode compilation cache, with a separate cache for device archives. Xcode checks the build inputs before reusing compiler outputs. The workspace-screenshots artifacts contain native landscape captures for reviewing the compact phone and wide tablet layouts.

## Feature direction

| Reference | In this build | Next candidates |
| --- | --- | --- |
| [Akai MPC](https://support.akaipro.com/en/support/solutions/articles/69000859300-mpc-series-convert-your-chopped-samples-into-a-drum-program) | 4×4 banks, waveform chops, auto-slice, pad conversion, choke groups and swing | Note repeat, 16 Levels and song arrangement |
| [Koala Sampler](https://koalasampler.com/) | Mic capture, beat overdubbing, master effects, resampling and WAV sharing | Momentary performance effects and time-stretch |
| [BeatMaker 3](https://intua.net/beatmaker3) | Per-pad tune, reverse, level and pan, AUv3 instrument and insert hosting | MIDI controller input and CC learn, multi-instrument tracks and per-pad effect sends |

### Editing step velocity

Turn on **Seq → VEL**, then drag vertically inside an existing step block. Its fill and number show velocity immediately. Turn VEL off for tap-to-toggle programming; hold a block for chance and repeat-hit controls. There is no separate velocity lane. Use the waveform button beside VEL to preview or assign the selected track sound.


## Light Studio DAW foundation (development)
Four bank-backed tracks and four scenes; edit, copy/move between empty scene slots, assemble a song, and export it. The menu opens Disco Circuit in an independent project folder. The editable native demo uses original generated chord chops, a mono FM bass, additive strings, the bundled drum kit, scene automation and stock effects. Native synth engines: analogue, eight-partial additive, FM and built-in wavetable morph. The filters are original analogue-inspired character approximations, not calibrated circuit emulations. This is not yet an unrestricted clip engine or the complete Serum-style instrument. The native reconstruction limiter and three-band saturation are integrated; the limiter is not an ITU-certified implementation and saturation remains native-rate.

Native reconstruction limiter: 4/8/16x finite-grid peak reconstruction and conservative overlapping partition gain guard, 0.4 dB internal reserve, aligned waveform and gain history, three-second short-term loudness, and delay-compensated CD-format export with TPDF dither. It does not yet implement the separate oversampled primary audio path of the offline reference, is not a certified meter, and requires on-device profiling. The limiter latency remains active when bypassed in true-peak mode.

Three-band saturation now uses phase-matched fourth-order Linkwitz-Riley crossovers and independent model, drive, tone, mix and level per band. The nonlinear stages still run at native sample rate; oversampled saturation, draggable crossover handles and dynamics/feedback controls remain future improvements.

## Track-first workspace
New projects open blank in Arrange. Add Instrument (Light Synth or per-track AUv3), One shot, Chops, or Audio; select/double-tap clips to edit. Independent IDs and absolute musical positions use a sample-clock timeline, not the old four-bank scene engine. Each track maps to one of the 64 audio strips; the clip shelf can audition multiple preselected loops, with one clip per track and a bounded common loop. Record is a quantised pass, committed on stop. Clips pin their sample regions and copy independently. Buses route tracks to existing stock effect racks. Previous bank-based sessions and the original demo remain accessible separately. New Disco Circuit converts the original generated song into track clips, retaining source regions and the stock bus effects; the original scene automation is available in the legacy demo, not migrated here. Current limits: 64 tracks, 32 sample assets, 32 sample/synth voices, 512 clips, 16,384 sixteenth-note ticks; Jam supports quantised clip switching. Cross-track drag and continuous timeline automation lanes remain unavailable.

## Event editing
Tap any existing note, one-shot hit or chop in the clip editor to select it. Drag its right edge to resize, or use the compact length control; velocity and chance are stored per event. Tap an empty step to add an event; use the trash button to remove the selected event. Gate lengths are in sixteenth-note steps. Sample hits default to full tails; editing a hit length enables its gate, with a Full tail toggle available. Audio clips also expose event velocity/probability and clip length. Chance 0% never plays and 100% always plays; intermediate values reroll independently on every scheduled note-on, including successive loop passes. Live transport uses a fresh seed; offline export uses a fixed seed for reproducibility. Note edits are audible on upcoming events during playback. Legacy sessions retain their existing playback when the optional event fields are absent.

## Light Synth: engine panels and personal patches

Light Synth has four alternative engines, not four simultaneous layers on one track. Analogue has three oscillators with a subtractive filter; Wavetable scans the built-in morph or an imported table; FM has a carrier and modulator (two operators); Additive mixes eight harmonic partials. Choose an engine using its coloured front-panel tab. Shared amp/filter/modulation pages remain available. Engine changes take effect on new notes; continuous position/ratio/index/partial changes update held notes within the same engine. Add multiple instrument tracks for layered sounds.

- The Wavetable page's **Load** button accepts uncompressed mono/stereo WAV or AIFF. Choose the source cycle size (256, 512, 1024, 2048 or 4096 samples). Import preserves cycle boundaries, uses the left channel for stereo, removes DC, resamples to 1024 samples per cycle and retains up to 32 evenly spaced scan frames, with band-limited playback. The original file is not required after import. A running audio engine can cache up to 32 distinct tables; reopen the project if the table cache fills.
- Choose a factory patch from the active engine or recall any saved patch from My patches. The save icon saves a named, independent copy of the full synth state, including imported table data. Save as new prevents accidental overwrites; Manage patches supports recall and deletion. The personal bank is shared across projects on the device (64 patches). Existing session files still decode without table or patch-name fields.
- The keyboard uses a larger responsive share of the available landscape height.

## Factory sounds

Choose **Drum Rack → Sound → Kit** for a full 16-pad set. Use the sound library to preview and load a single hit. The kits are generated locally from original synthesis. Each kit has different transients, pitch movement and decay.

| Kit | Character | Design reference |
| --- | --- | --- |
| Voltage 08 | Deep ringing kick, bright cowbell and metallic hats from six oscillators | [808 cymbal circuit analysis](https://pureadmin.qub.ac.uk/ws/portalfiles/portal/125044847/tr_808_cymbal_a_physically_informed_circuit_bendable_digital.pdf) |
| Circuit 09 | Swept punch kick, noisy attack and reduced-resolution cymbals | [Roland’s 909 developer interview](https://articles.roland.com/atsushi-hoshiai-tr-909/) |
| Pulse 07 | Two kicks, two snares and a 25 kHz digital stage with separate decay | [Roland’s TR-707 description](https://www.roland.com/us/products/rc_tr-707/) |
| Digital 12 | Crunchy drums, short reflections and different playback rates by voice | [Oberheim DMX manual](https://www.synthfool.com/docs/Oberheim/Oberheim_DMX_Owners_Manual.pdf) |

Existing songs keep their rendered kit files. The sound library lists previous versions under **Earlier sounds saved in this song**. Choose a kit again to load the new sounds. Replacing a populated rack asks for confirmation and keeps the notes, effects, levels and routing. Closed and open hats share a choke group. **Motion FX** and **House Hits** remain available.

## Light Sequence and Light Arp

Select a part in Edit, then **Sequencer**. Instrument, Drum Rack, One shot and Chops all use the same notes as Piano Roll. Jam, Song and export use the committed version unless a live draft is being auditioned during playback. The 16-column view pages through longer sequences (16/32/64/128 steps), at 1/16, 1/8, 1/4 or 1/2 resolution. Preview loops a temporary draft and Follow tracks playback. Edits including rhythm and arp generation stay in memory while the project is open. Commit saves the part to the project, and Discard reverts the draft. Moving away from Sequencer leaves playback running, including the active draft until you stop, discard, or commit. Save your draft with Commit before changing projects or quitting. Draw toggles events, Select enables editing multiple events, and Step in accepts MIDI note input or the on-screen keys, with automatic advance or chord entry. The inspector edits velocity, note duration, probability, ratchets, microtiming and gate; sample hits also have pitch, reverse and gate/tail controls. Tools includes swing, lane copy/paste, rotation, page duplication, Euclidean/random rhythm, lane cycle repetition and humanisation. Undo/redo is local to the open editor. Jam length changes can be auditioned live. Stop Song before changing arrangement length.

**Arp** opens a pattern generator with chord presets, manually chosen pitches, eight directions including two random modes, octave spread, gate, ratchets, velocity/timing variation, chance, density, rest mask and repeatable random seed. Generate stages editable events to the current page or the full part, replacing notes in that range; Undo restores the previous phrase. This is a part-based arpeggiator, not a live held-key MIDI effect. Short lane cycles are written as editable repeats, rather than independently running hidden loops. Previous sessions need no migration because the new fields are optional.


## Light Auto Master

Open Master → Auto Master. Select a sound profile (balanced, hot, max out, bright, pop, hip hop, jazz, house/dance, electronic, rock, acoustic, high dynamic range) and a separate delivery goal (CD, streaming, MP3, personal or vinyl premaster). Optionally import a reference audio file and match its measured spectral balance and optionally its estimated loudness; or enter a custom loudness target. The analyser renders the actual Song or the currently playing Jam to temporary floating-point PCM, excluding the master EQ/compressor/saturation/limiter being replaced. The temporary mix is removed afterwards. Reference files are analysed on-device, not added to the mix or uploaded. No service or neural model is used: the profiles are manually curated tonal/dynamics preferences, with signal-driven correction and conservative gain constraints.

Analyse suggests EQ, compressor, saturation and true-peak limiter settings without committing them. Measure suggested master renders another analysis pass. Apply replaces these mastering stages while retaining creative effects and the track/bus mix. Compare with the saved original master, or restore it. Previous master settings are persisted with the project until restored. Existing master AUv3 inserts and master FX automation must be removed/printed before analysis, avoiding mismatched signal paths. Loudness is an estimated, gated frequency-weighted energy measure, not an official integrated LUFS calculation. Confirm final readings in the limiter meters. Delivery goals do not change export encoding; vinyl is a conservative digital premaster only, not a cutting-ready guarantee.

## Live session workflow

- On the track transport, open the metronome menu for a monitor-only 4/4 click, level, optional one-bar count-in when starting a recording, record grid (1/16, 1/8 or 1/4), and timing offsets up to ±60 ms. Choose Cycle while stopped to loop all of Song, the selected part across tracks, or a bar range from the cursor. Cycles and click settings are session controls and do not trim or add sound to exports.
- During Song or Jam playback, trigger notes from a MIDI keyboard or Play keys in a playing part. The most recent 512 unarmed hits are held in memory. Use Capture MIDI in the metronome menu to add notes to the original part. Existing notes at the same pitch and position win. Clear recent notes to forget them. Step entry, previews, and recordings are excluded.
- Edit the piano roll, clip chops, rack swing, pitch, reverse, velocity, gate or tempo without stopping. Held sounds continue unless their notes are removed or their gates end. Source edits are audible at the next trigger. Large stretch operations may take longer. Arrangement changes, loading instruments and replacing sample assets still require stopped playback.
- In Sequencer open Arp, Rhythm or Tools → Lane cycle. The power control switches between the original phrase and a generated draft. Turn the knobs, play the note bank, change the 16-step mask or randomise. Keep draft returns to Sequencer. Commit writes the part. Cancel restores the phrase from when the tool opened. Generation changes the selected page or whole part, not a permanent MIDI effect chain.
- Master → Auto Master uses inline panels. During playback, analysis and track WAV export use an isolated render chain. If an AU cannot restore a separate instance, stop before rendering. Export uses the committed Song.


## TestFlight distribution

A push with app changes to `release/testflight` uploads an App Store Connect build. Edits confined to documentation, CI or tests skip the upload. Once Apple accepts the upload, a Linux job tracks processing. If only that job fails, use **Re-run failed jobs** to check the same build again without uploading it twice. The workflow checks that Apple reports `APP_STORE_ELIGIBLE` and logs the internal and external beta states. This step does not submit to the App Store or send external invitations.

In App Store Connect, open **Light Studio → TestFlight → Light Studio Beta Test → Builds**. Add the new build, enter the test notes and submit for Beta App Review if prompted. Earlier uploads marked Internal remain limited to internal groups.
