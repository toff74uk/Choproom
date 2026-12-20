#ifndef CHOP_AUDIO_H
#define CHOP_AUDIO_H
#include <stdint.h>
#include <stdbool.h>
#ifdef __APPLE__
#include <CoreMIDI/CoreMIDI.h>
// Use the original variable-length Core MIDI storage, rather than a Swift tuple copy.
static inline const MIDIEventPacket *cr_first_packet(const MIDIEventList *list) { return list->packet; }
static inline uint32_t cr_packet_word(const MIDIEventPacket *packet, unsigned i) { return packet->words[i]; }
#endif

enum { CR_RATE = 44100, CR_PADS = 64, CR_CLIPS = 32, CR_PATTERNS = 4, CR_BLOCK = 1024 };
typedef struct CREngine CREngine;
typedef struct CRPreparedAudio CRPreparedAudio;
typedef struct CRPreparedTimeline CRPreparedTimeline;
typedef struct {
    bool enabled;
    int32_t note,mode;
    float morph,ratio,index,attack,decay,sustain,release,cutoff,resonance;
    float harmonics[8];
    int32_t waveA,waveB,oscOctave,character,filterMode,voiceLimit;
    float oscMix,detuneCents,pulseWidth,subLevel,noiseLevel,characterDrive,drift;
    float envAmount,filterAttack,filterDecay,filterSustain,filterRelease;
    int32_t waveC,lfoTarget,lfoShape,wheelTarget;
    float oscMixC,oscTuneC,keyTrack,lfoRate,lfoAmount,wheelAmount;
    // Optional articulation. Zero preserves the original voice exactly.
    float pitchRise, fmDecay, hammer; // semitones over filter attack, ms, strike blend
    uint64_t wavetableKey; // zero selects the built-in morph table
} CRSynth;
// Offline mono factory hits at CR_RATE. Models 808, 909, 707 and 12.
bool cr_classic_drum(int kit, int voice, float *out, int frames);
// Producer-only immutable assets: 1024 samples per cycle, 1–32 cycles.
// Builds band-limited mipmaps off the audio callback; keys live until engine destruction.
bool cr_load_wavetable(CREngine *e,uint64_t key,const float *samples,int cycles);
bool cr_has_wavetable(const CREngine *e,uint64_t key);
typedef struct {
    int32_t clip, start, end, semitones, choke, midiNotePlusOne;
    float level, pan;
    bool reverse, gate, loop, muted, solo, isolated, stretch, polySample;
    float durationRatio;
    int32_t fitBeats, busPlusOne, fitFrames; // explicit musical duration for clip events
    CRSynth synth;
} CRPad;
typedef struct {
    bool enabled;
    float threshold, ratio, attackMS, releaseMS, kneeDB, makeupDB;
} CRCompressor;
typedef struct {
    bool enabled;
    float bits, rate, driveDB, cutoff;
} CRCrusher;
typedef struct {
    bool enabled;
    float decay, preDelayMS, size, damping, lowCut, width;
} CRReverb;
typedef struct {
    int32_t model;
    float driveDB,tone,outputDB,mix;
} CRSatBand;
typedef struct {
    bool enabled,multiband;
    int32_t model;
    float driveDB, tone, outputDB;
    float lowCrossover,highCrossover;
    CRSatBand bands[3];
} CRSaturation;
typedef struct {
    float mix, rate, depth, delayMS, feedback, width;
} CRModulation;
typedef struct {
    bool enabled,highOn,lowOn;
    int32_t model,highSlope,lowSlope;
    float highHz,lowHz,highRes,lowRes,driveDB;
} CRDualFilter;
typedef struct {
    float mix,rate,depth,centre,feedback,width;
} CRPhaser;
typedef struct {
    float mix,beats,phase;
    float curve[16]; // one loop, piecewise linear
} CRShape;
typedef struct {
    float hz, q; // Zero selects the legacy centre frequency and Q.
    int32_t shape; // 0 bell, 1 low shelf, 2 high shelf, 3 notch
    bool bypass;
} CREQBand;
typedef struct {
    CREQBand bands[4];
    int32_t highPassSlope, lowPassSlope; // dB/octave; zero selects 12.
    float trimDB;
    bool bypass;
} CREQOptions;
typedef struct {
    bool enabled,sync,pingPong;
    float timeMS,beats,feedback,lowCut,highCut,spreadMS,drive;
} CRDelay;
typedef struct {
    float cutoff, resonance, drive, crush, compression, delay, reverb;
    float eq[4],highPass,lowPass; // zero bypasses an EQ cut filter
    CRCompressor compressor;
    CRCrusher crusher;
    CRReverb room;
    CREQOptions equalizer;
    bool filterHighPass;
    int32_t filterSlope; // Zero retains the original 12 dB/oct low-pass and open-cutoff bypass.
    CRSaturation saturation;
    CRModulation chorus, flanger;
    CRDualFilter dual;
    CRPhaser phaser;
    CRShape shape;
    uint32_t bypassMask; // stage bits, applied after automation
    uint64_t effectOrder; // eleven 4-bit stage IDs plus one; zero preserves legacy order
    CRDelay echo;
} CRMix;
enum { CR_BYPASS_COMP=1u<<0, CR_BYPASS_SAT=1u<<1, CR_BYPASS_CRUSH=1u<<2,
       CR_BYPASS_FILTER=1u<<3, CR_BYPASS_EQ=1u<<4, CR_BYPASS_DELAY=1u<<5,
       CR_BYPASS_ROOM=1u<<6, CR_BYPASS_CHORUS=1u<<8, CR_BYPASS_FLANGER=1u<<9, CR_BYPASS_PHASER=1u<<10, CR_BYPASS_SHAPE=1u<<11 };

// Frequency magnitude in dB, or steady-state output amplitude for a transfer plot.
double cr_response(CRMix mix, bool graphic, double hz);
// Both curves and spectra use evenly spaced log-frequency points from 20 Hz to 20 kHz.
void cr_response_curve(CRMix mix, bool graphic, float *db, int count);
float cr_transfer(CRMix mix, int stage, float input);
void cr_room_envelope(float *bins,int count);
CREngine *cr_create(void);
void cr_destroy(CREngine *e);
// Copies interleaved stereo data. Slots are immutable once published.
bool cr_load(CREngine *e, int slot, const float *samples, int frames);
// Signed stereo extrema for the visible source frames, including at single-frame zoom.
bool cr_waveform(const CREngine *e,int slot,int start,int end,int columns,float *low,float *high);
// Search actual stereo PCM at an edit boundary, bounded by neighboring cuts.
// Returns the requested (clamped) frame if there is no crossing nearby.
int cr_zero_crossing(const CREngine *e,int slot,int frame,int minimum,int maximum,int radius);
typedef struct { int32_t frame; float strengthDB; } CRTransient;
// Offline onset analysis of interleaved stereo audio. Markers are chronological;
// strength is the level rise relative to the preceding envelope, in dB.
int cr_detect_transients(const float *samples,int frames,CRTransient *out,int capacity);
// The owner must outlive the borrower. Only immutable clip data is shared.
void cr_share_clips(CREngine *borrower, const CREngine *owner);
// Controls have one producer; cr_render has one consumer per engine.
bool cr_pad(CREngine *e, int pad, CRPad settings);
bool cr_pad_fx(CREngine *e, int pad, CRMix fx);
// A lane contains 128 sixteenth-note values. NaN denotes a step without a point.
// Momentary overrides are transient. NaN releases a control back to its current lane/base.
bool cr_perform(CREngine *e,int target,int parameter,float value);
bool cr_automation(CREngine *e,int target,int parameter,const float *points);
int cr_prepare_block(CREngine *e,int limit);
typedef struct { uint8_t velocity, chancePlusOne, repeats; } CRStepDetail;
bool cr_step_details(CREngine *e,int bank,int pad,const CRStepDetail details[128]);
bool cr_timed_lane(CREngine *e,int pattern,int pad,int beats,int interval,int gate,const uint16_t pages[8]);
bool cr_lane(CREngine *e, int pattern, int pad, int beats, const uint16_t pages[8]);
bool cr_pattern_beats(CREngine *e, int pattern, int beats);
bool cr_row(CREngine *e, int pattern, int pad, uint16_t steps);
bool cr_output_level(CREngine *e,float level);
// Target: pad 0–63, master 64, group slot 65–128; -1 disables capture.
void cr_scope_select(CREngine *e,int target);
typedef struct { float inLow,inHigh,outLow,outHigh; } CRWaveBin;
int cr_scope_read(const CREngine *e,int target,int stage,CRWaveBin *bins,int capacity);
typedef struct { float before, after; } CRSpectrumBin;
// Reads one completed stereo Hann window, analyzed on the caller's thread in peak dBFS.
bool cr_spectrum_read(CREngine *e, int target, int stage, CRSpectrumBin *bins, int count);
// Shape STFT: capacity phase columns, each containing bands logarithmic 20 Hz–20 kHz bins.
// lastSerial starts at zero; phases are normalized to the editable shape cycle.
bool cr_shape_wave_read(CREngine *e,int target,double cycleFrames,uint64_t *serial,
                        int32_t *lastColumn,CRWaveBin *bins,int count);
int cr_shape_spectrum_read(CREngine *e,int target,double cycleFrames,uint64_t *lastSerial,
                           CRSpectrumBin *bins,float *phases,int bands,int capacity);
bool cr_limiter(CREngine *e,bool enabled,float driveDB,float ceilingDB,float releaseMS);
// Reconstruction-aware limiter: factor 4/8/16, partition hop 128/192/256.
bool cr_limiter_tp(CREngine *e,bool enabled,float driveDB,float ceilingDB,float releaseMS,int factor,int hop);
bool cr_limiter_advanced(CREngine *e,bool enabled,float driveDB,float ceilingDB,float releaseMS,int factor,int hop,int style,float holdMS,float link,bool dc);
bool cr_limiter_monitor(CREngine *e,int mode); // normal, gain match, delta; live only
int cr_gr_read(const CREngine *e,float *reduction,int capacity);
bool cr_reset_meter(CREngine *e);
typedef struct { float momentary,integrated,truePeak,reduction,shortTerm; } CRLevels;
CRLevels cr_levels(const CREngine *e);
// Meter taps match scope target numbers and report post-fader sample peaks.
typedef struct { float left, right; } CRPeak;
// Live timeline monitor. Leave disabled on bounce/analysis engines (default).
void cr_metronome(CREngine *e, bool enabled, float volume);
void cr_monitor_peaks(CREngine *e, bool enabled);
CRPeak cr_channel_peak(const CREngine *e, int target);
void cr_scale_output(CREngine *e,float *left,float *right,int frames);
bool cr_mix(CREngine *e, CRMix settings);
bool cr_clock(CREngine *e, double bpm, double swing, int pattern);
bool cr_transport(CREngine *e, bool playing);
// Independent timeline. Install a sorted immutable event list only with the
// audio callback stopped. All events use absolute output sample frames.
typedef struct {
    int64_t frame;
    int32_t strip,token,note,clip,start,end,semitones;
    float velocity,durationRatio;
    int32_t fitFrames; // zero retains legacy stretch ratio
    bool release,reverse,stretch;
    // 0 = legacy/default 100%, 1 = 0%, 101 = 100%.
    uint8_t chancePlusOne;
} CRTrackEvent;
// Preparation is worker-safe: immutable sample data, no audio callback work.
// A successful prepare returns an owned plan. Install/queue consume ownership.
CRPreparedTimeline *cr_prepare_timeline(CREngine *e,const CRTrackEvent *events,int count,int64_t length,bool loop);
void cr_discard_timeline(CRPreparedTimeline *plan);
bool cr_install_timeline(CREngine *e,CRPreparedTimeline *plan); // suspended graph only
bool cr_queue_prepared_timeline(CREngine *e,CRPreparedTimeline *plan);
// Sound-only replacement: identical event times/count/tokens, next render block, no seek.
bool cr_queue_sound_edit(CREngine *e,CRPreparedTimeline *plan);
// Next-block Song/Jam replacement. Pass one unique stable positive token per
// on/off pair. Queue consumes the plan even on failure. Call off the audio thread.
// Tempo edits require the plan rendered at the target tempo (40...240 BPM).
bool cr_queue_live_edit(CREngine *e,CRPreparedTimeline *plan);
bool cr_queue_tempo_edit(CREngine *e,CRPreparedTimeline *plan,double bpm);
bool cr_sound_edit_pending(const CREngine *e);
bool cr_timeline_set(CREngine *e,const CRTrackEvent *events,int count,int64_t length,bool loop);
bool cr_timeline_play(CREngine *e);
// Producer submits a copy; the render thread adopts it at a bar or loop boundary.
bool cr_timeline_queue(CREngine *e,const CRTrackEvent *events,int count,int64_t length);
bool cr_timeline_pending(const CREngine *e);
void cr_timeline_stop(CREngine *e);
// Explicit seed for live playback. The default entry point is deterministic for bounces/tests.
bool cr_timeline_play_seeded(CREngine *e,uint32_t seed);
// Optional recording count-in (0 or 4 beats). Independent live monitor gain, 0...1.
bool cr_timeline_play_counted(CREngine *e,uint32_t seed,int beats,float volume);
// -1 stopped, -remainingFrames-1 during count-in, >=0 normal playback.
int64_t cr_timeline_frame(const CREngine *e);
bool cr_track_hit(CREngine *e,CRTrackEvent event);
bool cr_track_release(CREngine *e,int strip,int token,int note);
// A song is a sequence of existing scene/pattern slots, switched on audio-clock boundaries.
bool cr_arrange(CREngine *e,const int32_t *scenes,int count);
int cr_song_position(const CREngine *e);
bool cr_scene_automation(CREngine *e,int scene,int target,int param,const float *points);
bool cr_keyboard(CREngine *e, int pad, int channel, int note, int velocity);
// Transient performance controls are independent of the saved patch.
void cr_synth_perform(CREngine *e,int pad,float bendSemitones,float wheel);
bool cr_hit(CREngine *e, int pad, float velocity);
bool cr_release(CREngine *e, int pad);
// Prepare an exact-duration selected region outside the renderer. The caller
// may discard it or pass it to one prepared audition/hit, which consumes it.
CRPreparedAudio *cr_prepare_audio(CREngine *e,int clip,int start,int end,int semitones,bool reverse,int frames);
// Cache-only lookup: never performs spectral rendering.
CRPreparedAudio *cr_cached_audio(CREngine *e,int clip,int start,int end,int semitones,bool reverse,int frames);
void cr_discard_audio(CRPreparedAudio *audio);
bool cr_audition_prepared(CREngine *e,CRPad region,CRPreparedAudio *audio);
bool cr_track_hit_prepared(CREngine *e,CRTrackEvent event,CRPreparedAudio *audio);
bool cr_audition(CREngine *e, CRPad region);
bool cr_stop_audition(CREngine *e);
int cr_audition_frame(const CREngine *e);
int cr_step(const CREngine *e);
int cr_nearest_step(const CREngine *e);
typedef struct { int32_t offset, pad; uint8_t status, note, velocity; } CRMidiEvent;
// Begin one block (up to CR_BLOCK), process active pad buses, then sum them.
void cr_begin_block(CREngine *e, float *left, float *right, int frames);
float *cr_pad_buffer(CREngine *e, int pad, int channel);
bool cr_pad_isolated(const CREngine *e,int pad);
bool cr_shared_instrument_audible(const CREngine *e);
uint64_t cr_active_buses(const CREngine *e);
void cr_strip_fx(CREngine *e, int pad, int frames);
bool cr_group(CREngine *e,int slot,bool enabled,bool audible,float gain,CRMix fx,bool reset);
void cr_sum_groups(CREngine *e,float *left,float *right,int frames);
void cr_sum_strip(CREngine *e, int pad, float *left, float *right, int frames);
void cr_render_sources(CREngine *e, float *left, float *right, int frames);
void cr_process_master(CREngine *e, float *left, float *right, int frames);
int cr_midi_count(const CREngine *e);
const CRMidiEvent *cr_midi_events(const CREngine *e);
// AU callbacks may query tempo from a different thread than the audio renderer.
typedef struct CRHostClock CRHostClock;
typedef struct { double bpm, beat, samplePosition; int loopBeats; bool playing; } CRTime;
CRHostClock *cr_host_clock_create(void);
void cr_host_clock_destroy(CRHostClock *clock);
void cr_host_publish(CRHostClock *clock, const CREngine *e);
CRTime cr_host_time(const CRHostClock *clock);
void cr_render(CREngine *e, float *left, float *right, int frames);
#endif
