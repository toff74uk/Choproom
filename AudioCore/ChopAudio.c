#include "ChopAudio.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "ClassicDrums.h"

enum { VOICES = 32, QUEUE = 4096, ECHO = 88201, COMB = 2000, DIFF = 600, PREDELAY = 8821 };
enum { PEAK_STRIDE = 64, LONG_ECHO = CR_RATE*12+CR_RATE*40/1000+4 };
typedef struct { float *data; int frames; bool owned; float *extrema; } Clip;
extern bool cr_hq_stretch(const float *source,int inputFrames,float *dest,int outputFrames,int semitones,bool reverse);
struct CRPreparedAudio {
    atomic_uint references; // plans, queued auditions and sounding voices
    int clip,start,end,semitones,frames;
    bool reverse;
    float *data;
};
typedef struct {CRTrackEvent event;CRPreparedAudio *audio;} PreparedEvent;
static void retain_audio(CRPreparedAudio *a) {if(a)atomic_fetch_add_explicit(&a->references,1,memory_order_relaxed);}
void cr_discard_audio(CRPreparedAudio *a) {if(a)atomic_fetch_sub_explicit(&a->references,1,memory_order_release);}
static void free_events(PreparedEvent *events,int count) {
    for(int i=0;i<count;i++)cr_discard_audio(events[i].audio);
    free(events);
}
enum { STRETCH_CACHE_ENTRIES=192 };
enum { WT_SIZE=1024, WT_LEVELS=10, WT_CAPACITY=32 };
typedef struct {
    uint64_t key;
    int cycles;
    float data[]; // level, cycle, phase
} WaveTable;
static void wt_fft(double *real,double *imag,bool inverse) {
    for(unsigned i=1,j=0;i<WT_SIZE;i++) {
        unsigned bit=WT_SIZE/2;
        for(;j&bit;bit>>=1)j^=bit;
        j^=bit;
        if(i<j){double r=real[i],v=imag[i];real[i]=real[j];imag[i]=imag[j];real[j]=r;imag[j]=v;}
    }
    for(int span=2;span<=WT_SIZE;span*=2){
        double angle=(inverse?1:-1)*6.283185307179586/span,stepR=cos(angle),stepI=sin(angle);
        for(int base=0;base<WT_SIZE;base+=span){
            double wr=1,wi=0;
            for(int k=0;k<span/2;k++){
                int a=base+k,b=a+span/2;
                double r=wr*real[b]-wi*imag[b],v=wr*imag[b]+wi*real[b];
                real[b]=real[a]-r;imag[b]=imag[a]-v;real[a]+=r;imag[a]+=v;
                double next=wr*stepR-wi*stepI;wi=wr*stepI+wi*stepR;wr=next;
            }
        }
    }
}
static float wt_sample(const WaveTable *t,double phase,float morph,double hz) {
    if(!t || hz<=0 || hz>=CR_RATE*.45)return 0;
    double limit=.45*CR_RATE/hz;
    int level=0;
    while(level<WT_LEVELS-1 && (WT_SIZE/2-1)/(1<<level)>limit)level++;
    // Fade in the brighter mip only when both mip levels are below Nyquist.
    int darker=level<WT_LEVELS-1?level+1:level;
    double upper=(double)((WT_SIZE/2-1)/(1<<level));
    float blend=(float)fmin(1,fmax(0,(limit-upper)/fmax(1,upper)));
    if(level==darker)blend=1;
    float at=fminf(1,fmaxf(0,morph))*(t->cycles-1);
    int a=(int)at,b=a<t->cycles-1?a+1:a;
    float between=at-a;
    double x=(phase-floor(phase))*WT_SIZE;
    int i=(int)x,j=(i+1)%WT_SIZE;
    float fraction=(float)(x-i),values[2];
    for(int k=0;k<2;k++){
        int l=k?darker:level;
        const float *u=t->data+((size_t)l*t->cycles+a)*WT_SIZE;
        const float *v=t->data+((size_t)l*t->cycles+b)*WT_SIZE;
        float pre=u[i]+(u[j]-u[i])*fraction,post=v[i]+(v[j]-v[i])*fraction;
        values[k]=pre+(post-pre)*between;
    }
    return values[1]+(values[0]-values[1])*blend;
}
typedef struct {
    CRPad pad; double cursor, rate; float left, right, envelope;
    int number, age, token, timelineNote; bool active, releasing;
    int outputFrames, hop, phase;
    CRPreparedAudio *preparedAudio;
    const WaveTable *wavetable;
    double pitch, grain, previousGrain,oscPhase,modPhase,frequency;
    float attackFrames,decayFrames,sustain,releaseCoeff,svfA,svfG,ic1,ic2,oscNorm;
    double oscBPhase,subPhase,oscBRate,driftRate;
    double oscCPhase,oscCRate,lfoPhase,performanceRate;
    float modBlend,modWidth,modDamping,modMorph;
    float filterEnv,filterEnvRelease,ic3,ic4,svfA2;
    double sweepRatio, sweepStep, stringA, stringB;
    int sweepFrames;
    float strikeVelocity, strikeBody, strikeNoise, fmTail, fmStep;
    uint32_t noiseState;
} Voice;
typedef enum { LIMITER, LIMITER_MONITOR, RESET_METER, GROUP, PERFORM, AUTO_LANE, SET_PAD, PAD_FX, ROW, LANE, DETAILS, PATTERN_LENGTH, OUTPUT_LEVEL, MIX, CLOCK, ARRANGE, TRANSPORT, TIMELINE_PLAY, TRACK_HIT, TRACK_RELEASE, KEYBOARD, HIT, RELEASE, AUDITION, STOP_AUDITION } Kind;
typedef struct {
    union { float points[128]; CRStepDetail details[128]; };
    uint16_t pages[8];
    Kind kind; int index, bank; double a, b; CRPad pad; CRMix mix; CRTrackEvent track;
    CRPreparedAudio *preparedAudio;
    float *longEcho;
} Command;
#include "Equalizer.inc"
static float clampf(float x, float lo, float hi) { return fminf(hi, fmaxf(lo, x)); }
// Apply bypass at the last stage of parameter evaluation so automation cannot
// accidentally turn a bypassed processor back on. Saved controls remain intact.
static CRMix effective_mix(CRMix m) {
    uint32_t b=m.bypassMask;
    if(b&CR_BYPASS_COMP)m.compression=0;
    if(b&CR_BYPASS_SAT)m.drive=0;
    if(b&CR_BYPASS_CRUSH)m.crush=0;
    if(b&CR_BYPASS_FILTER){m.cutoff=18000;m.resonance=0;m.filterSlope=0;m.filterHighPass=false;m.dual.highOn=false;m.dual.lowOn=false;}
    if(b&CR_BYPASS_EQ)m.equalizer.bypass=true;
    if(b&CR_BYPASS_DELAY)m.delay=0;
    if(b&CR_BYPASS_ROOM)m.reverb=0;
    if(b&CR_BYPASS_CHORUS)m.chorus.mix=0;
    if(b&CR_BYPASS_FLANGER)m.flanger.mix=0;
    if(b&CR_BYPASS_PHASER)m.phaser.mix=0;
    if(b&CR_BYPASS_SHAPE)m.shape.mix=0;
    return m;
}
static float compression_db(CRCompressor c,float db) {
    float over=db-clampf(c.threshold,-60,0), knee=clampf(c.kneeDB,0,24);
    float slope=1.f/clampf(c.ratio,1,20)-1;
    if(knee>0 && fabsf(over)<knee*.5f) return slope*(over+knee*.5f)*(over+knee*.5f)/(2*knee);
    return over>0 ? slope*over : 0;
}
// Original character models, not calibrated hardware emulations.
static float saturation_shape(int model,float x) {
    switch(model) {
        case 1: return tanhf(x+.25f)-tanhf(.25f); // asymmetric tube
        case 2: return atanf(x*1.4f)/1.4f;       // tape-like soft knee
        case 3: return x/(1+fabsf(x));          // transformer-like
        case 4: return clampf(x,-1,1);         // hard clip
        case 5: { float t=fmodf(x+1,4); if(t<0)t+=4; return 1-fabsf(t-2); }
        case 6: return copysignf(1-expf(-fabsf(x)*2),x); // fuzz
        case 7: return tanhf(x*.7f);           // gentle saturation
        default: return tanhf(x);
    }
}
float cr_transfer(CRMix m,int stage,float x) {
    if(stage>=0 && stage<=2 && (m.bypassMask&(1u<<stage)))return x;
    if(stage==0) {
        if(m.compressor.enabled) {
            float db=20*log10f(fmaxf(1e-10f,fabsf(x)));
            float gain=powf(10,(compression_db(m.compressor,db)+clampf(m.compressor.makeupDB,-12,24))/20);
            return x*(1+clampf(m.compression,0,1)*(gain-1));
        }
        float t=powf(10,(-6-24*m.compression)/20.f);
        return fabsf(x)>t ? x*powf(t/fabsf(x),.75f*m.compression) : x;
    }
    if(stage==1) {
        if(m.saturation.enabled) {
            float y=saturation_shape(m.saturation.model,x*powf(10,clampf(m.saturation.driveDB,0,36)/20));
            y*=powf(10,clampf(m.saturation.outputDB,-24,12)/20);
            return x+(y-x)*clampf(m.drive,0,1);
        }
        float g=1+14*m.drive;
        return x+(tanhf(x*g)/tanhf(g)-x)*m.drive;
    }
    if(m.crusher.enabled) {
        float levels=powf(2,clampf(m.crusher.bits,2,24)-1);
        float wet=clampf(x*powf(10,clampf(m.crusher.driveDB,0,24)/20),-1,1);
        return x+(roundf(wet*levels)/levels-x)*clampf(m.crush,0,1);
    }
    float levels=powf(2,15-11*m.crush);
    return m.crush>0 ? roundf(x*levels)/levels : x;
}
enum { MOD_BUFFER = 2048 };
typedef struct {
    float delay[2][MOD_BUFFER];
    int position;
    double phase;
} ModState;
static inline float mod_read(const ModState *s,int ch,float frames) {
    float pos=(float)s->position-clampf(frames,1,MOD_BUFFER-2);
    if(pos<0)pos+=MOD_BUFFER;
    int i=(int)pos; float f=pos-i;
    return s->delay[ch][i]+(s->delay[ch][(i+1)%MOD_BUFFER]-s->delay[ch][i])*f;
}
static float mod_sample(ModState *s,CRModulation m,int ch,float x,bool flange) {
    if(m.mix<=0)return x;
    const double pi=3.141592653589793;
    double phase=s->phase*2*pi+(ch?clampf(m.width,0,1)*pi:0);
    float base=clampf(m.delayMS,flange?.5f:5,flange?8:30);
    float depth=clampf(m.depth,0,flange?8:10);
    float ms=base+depth*(float)sin(phase);
    float wet=mod_read(s,ch,ms*CR_RATE/1000);
    if(!flange) {
        float second=mod_read(s,ch,(base+depth*(float)sin(phase+pi*.5))*CR_RATE/1000);
        wet=(wet+second)*.5f;
    }
    s->delay[ch][s->position]=x+wet*clampf(m.feedback,-.85f,.85f);
    return x+(wet-x)*clampf(m.mix,0,1);
}
static void mod_advance(ModState *s,CRModulation m) {
    if(m.mix<=0)return;
    s->position=(s->position+1)%MOD_BUFFER;
    s->phase+=clampf(m.rate,.01f,10)/CR_RATE;
    if(s->phase>=1)s->phase-=1;
}
typedef struct { double phase; float z[2][6],feedback[2]; } PhaserState;
static float phaser_sample(PhaserState *s,CRPhaser p,int ch,float x) {
    if(p.mix<=0)return x;
    const double pi=3.141592653589793;
    double phase=2*pi*s->phase+(ch?pi*clampf(p.width,0,1):0);
    double hz=clampf(p.centre,80,6000)*pow(2,2*clampf(p.depth,0,1)*sin(phase));
    float g=tanf((float)(pi*clampf((float)hz,40,16000)/CR_RATE));
    float a=(1-g)/(1+g),y=x+s->feedback[ch]*clampf(p.feedback,-.8f,.8f);
    for(int i=0;i<6;i++) {float v=-a*y+s->z[ch][i];s->z[ch][i]=y+a*v;y=v;}
    s->feedback[ch]=y;
    return x+(y-x)*clampf(p.mix,0,1);
}
static void phaser_advance(PhaserState *s,CRPhaser p) {
    if(p.mix<=0)return;
    s->phase+=clampf(p.rate,.01f,10)/CR_RATE;
    if(s->phase>=1)s->phase-=1;
}
static float shape_gain(CRShape p,double phase) {
    phase-=floor(phase);
    double index=phase*16;
    int i=(int)index;float f=(float)(index-i);
    float a=clampf(p.curve[i],0,1),b=clampf(p.curve[(i+1)%16],0,1);
    return 1-clampf(p.mix,0,1)*(1-(a+(b-a)*f));
}
typedef struct {
    EQState eq;
    CRMix mix;
    EQFilter filter,filterLow;
    double filterState[EQ_MAX_SECTIONS][2][2],filterLowState[EQ_MAX_SECTIONS][2][2];
    float dualDrive;
    float detector, driveGain, driveNorm;
    float satGain,satTrim,satLow[2],satPrevious[2],satDC[2];
    EQFilter satCross[4];
    double satCrossState[6][EQ_MAX_SECTIONS][2][2];
    float bandGain[3],bandTrim[3],bandLow[3][2],bandPrevious[3][2],bandDC[3][2];
    ModState chorus,flanger;
    PhaserState phaser;
    double shapePhase;
    float shapeGain;
    float echo[2][ECHO], comb[2][4][COMB], diffuser[2][2][DIFF];
    float *longEcho; // Optional producer-owned extended stereo ring.
    int echoPos, echoValid, combPos[2][4], diffPos[2][2];
    float echoLP[2],echoHP[2],echoLC,echoHC,echoDrive;
    double echoTime[2];
    float attack, release, makeup, crushLevels, crushDrive, crushFilter, crushState[2], held[2], phase;
    float predelay[2][PREDELAY], dampingState[2][4], roomHighPass[2];
    float roomFeedback[2][4], roomDamping, roomLowCut;
    int prePos, preFrames, roomLength[2][4];
} RackDSP;
typedef struct {
    RackDSP rack;
    float channels[2][CR_BLOCK],gain;
    bool wet,audible;
} Submix;
#include "EffectScope.inc"
#include "MasterLimiter.inc"
typedef struct {int32_t token,index;} LiveEventIndex;
struct CRPreparedTimeline {
    // Optional control-thread index of note-on/off pairs, ordered by token.
    LiveEventIndex *liveIndex;
    double liveTempo;
    bool live;
    PreparedEvent *events;
    int count;
    int64_t length;
    bool loop;
    uint64_t scheduleSignature;
    struct CRPreparedTimeline *next;
};
typedef CRPreparedTimeline TimelineSwap;
struct CREngine {
    MasterLimiter limiter;
    float sine[2049];
    EffectScope scope;
    atomic_bool monitorPeaks;
    atomic_int clickLevel;  // Live monitor only. Never copied to an offline engine.
    int clickAge,clickFrames,countInLevel;
    bool clickAccent;
    float clickBlock[CR_BLOCK];
    bool collectingPeaks;
    int peakFrames;
    CRPeak pendingPeaks[129];
    _Atomic uint64_t publishedPeaks[129];
    Clip clips[CR_CLIPS];
    _Atomic(WaveTable *) waveTables[WT_CAPACITY];
    atomic_flag stretchLock;
    CRPreparedAudio *stretchCache[STRETCH_CACHE_ENTRIES];
    size_t stretchBytes;
    CRPad pads[CR_PADS];
    uint16_t rows[CR_PATTERNS][CR_PADS][8];
    int patternBeats[CR_PATTERNS], laneBeats[CR_PATTERNS][CR_PADS];
    Voice voices[VOICES]; unsigned nextVoice;
    atomic_int synthBend[CR_PADS],synthWheel[CR_PADS];
    int synthBendSeen[CR_PADS];
    double synthBendRate[CR_PADS];
    Command queue[QUEUE]; atomic_uint head, tail;
    atomic_int visibleStep, nearest, auditionFrame, visibleSection;
    int song[128],songCount,section;
    CRMidiEvent events[1024];
    int eventCount, offset, held[CR_PADS];
    CRStepDetail details[CR_PATTERNS][CR_PADS][128];
    bool admitted[CR_PADS];
    uint64_t rollAt[12];
    float velocity[CR_PADS];
    unsigned nextPhase;
    uint32_t random;
    bool sequenced[CR_PADS];
    uint8_t spacing[CR_PATTERNS][CR_PADS], duration[CR_PATTERNS][CR_PADS], remainingGate[CR_PADS];
    int blockStart; double bpm, swing, position; int pattern, step; bool playing;
    Submix *allocatedGroups[64]; // Written by the control producer; freed after rendering stops.
    float *allocatedEcho[129]; // Pads 0...63, master 64, buses 65...128.
    Submix *groups[64]; // Published to the renderer through a GROUP command.
    uint64_t activeGroups;
    bool prepared;
    uint16_t automated[CR_PATTERNS][65], holding[65];
    float heldValue[65][15];
    float points[CR_PATTERNS][65][15][128];
    float outputLevel;
    CRMix baseMix[65];
    float baseLevel[64],basePan[64];
    RackDSP master, strips[CR_PADS];
    float bus[CR_PADS][2][CR_BLOCK];
    uint64_t active, wet, solos;
    PreparedEvent *timeline;
    _Atomic(TimelineSwap *) pendingTimeline, pendingSoundEdit, retiredTimeline;
    atomic_bool timelineStop,installedLoop;
    int timelineCount,timelineIndex;
    int64_t timelineLength,timelineFrame;
    bool timelineLoop,timelinePlaying;
    uint32_t timelineRandom;
    _Atomic int64_t visibleTimeline;
    _Atomic uint64_t visibleScheduleSignature;
    int32_t timelineNotes[CR_PADS][128];

};

// A fourth-order Linkwitz-Riley split: two identical Butterworth biquads.
// The low branch is phase-aligned by the all-pass sum of the second split.
static EQFilter sat_crossover(double hz,bool hp) {
    EQFilter f=cut_design(hz,hp,12,1);
    EQSection a=f.sections[0];f.sections[0]=a;f.sections[1]=a;f.count=2;
    return f;
}
// Keep the long buffer published for the lifetime of the rack/engine,
// including across automation, bypass, strip reuse and bus resets.
static void reset_rack(RackDSP *r) {
    float *extended=r->longEcho;
    memset(r,0,sizeof(*r));
    r->longEcho=extended;
    // Zeroed valid-history counter excludes stale samples without an RT
    // memset of the extended multi-megabyte delay buffer.
}
static void install_long_echo(RackDSP *r,float *extended) {
    if(extended && r->longEcho != extended) {
        r->longEcho=extended;
        r->echoPos=0;r->echoValid=0;
        memset(r->echoTime,0,sizeof(r->echoTime));
        memset(r->echoLP,0,sizeof(r->echoLP));
        memset(r->echoHP,0,sizeof(r->echoHP));
    }
}
static void apply_mix(RackDSP *e, CRMix fx) {
    fx=effective_mix(fx);
    if(e->mix.cutoff!=fx.cutoff || e->mix.resonance!=fx.resonance ||
       e->mix.filterSlope!=fx.filterSlope || e->mix.filterHighPass!=fx.filterHighPass || memcmp(&e->mix.dual,&fx.dual,sizeof(fx.dual)) || e->eq.gain==0) {
        EQFilter next=rack_filter_design(&fx);
        if(next.count!=e->filter.count || e->mix.filterHighPass!=fx.filterHighPass ||
           cut_order(e->mix.filterSlope)!=cut_order(fx.filterSlope))
            memset(e->filterState,0,sizeof(e->filterState));
        EQFilter low=fx.dual.enabled?dual_design(fx.dual,false):(EQFilter){0};
        if(low.count!=e->filterLow.count || e->mix.dual.model!=fx.dual.model)memset(e->filterLowState,0,sizeof(e->filterLowState));
        if(e->mix.dual.model!=fx.dual.model || e->mix.dual.enabled!=fx.dual.enabled)memset(e->filterState,0,sizeof(e->filterState));
        e->filter=next;e->filterLow=low;
        e->dualDrive=powf(10,clampf(fx.dual.driveDB,0,18)/20);
    }
    eq_update(&e->eq, &e->mix, &fx);
    if(e->mix.chorus.mix<=0 && fx.chorus.mix>0)memset(&e->chorus,0,sizeof(e->chorus));
    if(e->mix.flanger.mix<=0 && fx.flanger.mix>0)memset(&e->flanger,0,sizeof(e->flanger));
    if(e->mix.phaser.mix<=0 && fx.phaser.mix>0)memset(&e->phaser,0,sizeof(e->phaser));
    if(e->mix.shape.mix<=0 && fx.shape.mix>0){e->shapeGain=1;e->shapePhase=0;}
    if(fx.saturation.enabled && fx.saturation.multiband) {
        float low=clampf(fx.saturation.lowCrossover,40,2000),high=clampf(fx.saturation.highCrossover,low*2,16000);
        if(!e->mix.saturation.multiband || e->mix.saturation.lowCrossover!=fx.saturation.lowCrossover ||
           e->mix.saturation.highCrossover!=fx.saturation.highCrossover || !e->satCross[0].count) {
            e->satCross[0]=sat_crossover(low,false);e->satCross[1]=sat_crossover(low,true);
            e->satCross[2]=sat_crossover(high,false);e->satCross[3]=sat_crossover(high,true);
        }
        if(!e->mix.saturation.multiband || e->mix.drive<=0) {
            memset(e->satCrossState,0,sizeof(e->satCrossState));
            memset(e->bandLow,0,sizeof(e->bandLow));memset(e->bandPrevious,0,sizeof(e->bandPrevious));memset(e->bandDC,0,sizeof(e->bandDC));
        }
        for(int i=0;i<3;i++){
            e->bandGain[i]=powf(10,clampf(fx.saturation.bands[i].driveDB,0,36)/20);
            e->bandTrim[i]=powf(10,clampf(fx.saturation.bands[i].outputDB,-24,12)/20);
        }
    }
    if(e->mix.echo.enabled!=fx.echo.enabled) {
        memset(e->echoLP,0,sizeof(e->echoLP));memset(e->echoHP,0,sizeof(e->echoHP));memset(e->echoTime,0,sizeof(e->echoTime));
    }
    e->echoLC=1-expf(-6.2831853f*clampf(fx.echo.lowCut,20,2000)/CR_RATE);
    e->echoHC=1-expf(-6.2831853f*clampf(fx.echo.highCut,200,20000)/CR_RATE);
    e->echoDrive=1+3*clampf(fx.echo.drive,0,1);
    e->mix = fx;
    e->satGain=powf(10,clampf(fx.saturation.driveDB,0,36)/20);
    e->satTrim=powf(10,clampf(fx.saturation.outputDB,-24,12)/20);
    e->driveGain = 1 + fx.drive * 14;
    e->driveNorm = 1.f / tanhf(e->driveGain);
    e->attack=1-expf(-1/(CR_RATE*clampf(fx.compressor.attackMS,.1f,200)/1000));
    e->release=1-expf(-1/(CR_RATE*clampf(fx.compressor.releaseMS,10,2000)/1000));
    e->makeup=powf(10,clampf(fx.compressor.makeupDB,-12,24)/20);
    e->crushLevels=powf(2,clampf(fx.crusher.bits,2,24)-1);
    e->crushDrive=powf(10,clampf(fx.crusher.driveDB,0,24)/20);
    e->crushFilter=1-expf(-2*3.14159265f*clampf(fx.crusher.cutoff,200,20000)/CR_RATE);
    e->preFrames=(int)(clampf(fx.room.preDelayMS,0,200)*CR_RATE/1000);
    e->roomDamping=1-expf(-2*3.14159265f*clampf(fx.room.damping,500,18000)/CR_RATE);
    e->roomLowCut=1-expf(-2*3.14159265f*clampf(fx.room.lowCut,20,1000)/CR_RATE);
    static const int lengths[4]={1116,1188,1277,1356};
    for(int ch=0;ch<2;ch++) for(int i=0;i<4;i++) {
        int n=(int)(lengths[i]*clampf(fx.room.size,.5f,1.4f))+ch*23;
        e->roomLength[ch][i]=n;
        e->roomFeedback[ch][i]=powf(.001f,(float)n/(CR_RATE*clampf(fx.room.decay,.2f,12)));
        int limit=fx.room.enabled ? n : lengths[i]+ch*23;
        if(e->combPos[ch][i]>=limit) e->combPos[ch][i]=0;
    }
}
CREngine *cr_create(void) {
    CREngine *e = calloc(1, sizeof(*e));
    if (!e) return NULL;
    atomic_init(&e->head, 0); atomic_init(&e->tail, 0);
    atomic_flag_clear(&e->stretchLock);
    for(int i=0;i<WT_CAPACITY;i++)atomic_init(&e->waveTables[i],NULL);
    atomic_init(&e->pendingTimeline,NULL);atomic_init(&e->pendingSoundEdit,NULL);atomic_init(&e->visibleScheduleSignature,0);atomic_init(&e->retiredTimeline,NULL);atomic_init(&e->timelineStop,false);atomic_init(&e->installedLoop,false);
    atomic_init(&e->auditionFrame, -1); atomic_init(&e->visibleStep, -1);atomic_init(&e->visibleTimeline,-1); atomic_init(&e->nearest, 0);atomic_init(&e->visibleSection,-1);
    for (int i = 0; i < CR_PADS; i++) {
        e->pads[i].clip=-1;atomic_init(&e->synthBend[i],0);atomic_init(&e->synthWheel[i],0);e->synthBendRate[i]=1;
    }
    for (int b=0;b<CR_PATTERNS;b++) e->patternBeats[b]=4;
    for(int n=0;n<=64;n++) e->baseMix[n].cutoff=18000;
    atomic_init(&e->monitorPeaks, false);
    atomic_init(&e->clickLevel,0);
    for (int i=0; i<129; i++) atomic_init(&e->publishedPeaks[i], 0);
    scope_init(&e->scope);limiter_init(&e->limiter);
    for(int i=0;i<=2048;i++)e->sine[i]=sinf((float)(6.283185307179586*i/2048));
    e->outputLevel=1;
    e->bpm = 100;
    apply_mix(&e->master, (CRMix){.cutoff = 18000});
    return e;
}
static void free_timeline_swaps(TimelineSwap *p) {
    while(p){TimelineSwap *next=p->next;free_events(p->events,p->count);free(p->liveIndex);free(p);p=next;}
}
static void reap_timeline_swaps(CREngine *e) {
    free_timeline_swaps(atomic_exchange(&e->retiredTimeline,NULL));
}
static void cancel_timeline_swap(CREngine *e) {
    free_timeline_swaps(atomic_exchange(&e->pendingTimeline,NULL));
    free_timeline_swaps(atomic_exchange(&e->pendingSoundEdit,NULL));
    reap_timeline_swaps(e);
}
void cr_destroy(CREngine *e) {
    if (!e) return;
    for (int i = 0; i < CR_CLIPS; i++) if (e->clips[i].owned) { free(e->clips[i].data); free(e->clips[i].extrema); }
    for(int i=0;i<64;i++) free(e->allocatedGroups[i]);
    for(int i=0;i<129;i++) free(e->allocatedEcho[i]);
    cancel_timeline_swap(e);free_events(e->timeline,e->timelineCount);
    for(int i=0;i<WT_CAPACITY;i++)free(atomic_load(&e->waveTables[i]));
    for(int i=0;i<STRETCH_CACHE_ENTRIES;i++)if(e->stretchCache[i]){
        free(e->stretchCache[i]->data);free(e->stretchCache[i]);
    }
    free(e);
}
static const WaveTable *find_wavetable(const CREngine *e,uint64_t key) {
    if(!e || !key)return NULL;
    for(int i=0;i<WT_CAPACITY;i++){
        const WaveTable *t=atomic_load_explicit(&e->waveTables[i],memory_order_acquire);
        if(t && t->key==key)return t;
    }
    return NULL;
}
bool cr_has_wavetable(const CREngine *e,uint64_t key){return find_wavetable(e,key)!=NULL;}
bool cr_load_wavetable(CREngine *e,uint64_t key,const float *samples,int cycles) {
    if(!e||!key||!samples||cycles<1||cycles>32)return false;
    if(find_wavetable(e,key))return true;
    int slot=0;
    while(slot<WT_CAPACITY && atomic_load(&e->waveTables[slot]))slot++;
    if(slot==WT_CAPACITY)return false;
    for(int i=0;i<cycles*WT_SIZE;i++)if(!isfinite(samples[i])||fabsf(samples[i])>1.01f)return false;
    WaveTable *t=malloc(sizeof(*t)+(size_t)cycles*WT_SIZE*WT_LEVELS*sizeof(float));
    if(!t)return false;
    t->key=key;t->cycles=cycles;
    double real[WT_SIZE],imag[WT_SIZE],r[WT_SIZE],v[WT_SIZE];
    for(int c=0;c<cycles;c++){
        for(int i=0;i<WT_SIZE;i++){real[i]=samples[c*WT_SIZE+i];imag[i]=0;}
        wt_fft(real,imag,false);
        for(int level=0;level<WT_LEVELS;level++){
            int maxH=(WT_SIZE/2-1)/(1<<level);if(maxH<1)maxH=1;
            for(int i=0;i<WT_SIZE;i++){
                bool keep=i>0 && (i<=maxH || i>=WT_SIZE-maxH);
                r[i]=keep?real[i]:0;v[i]=keep?imag[i]:0;
            }
            wt_fft(r,v,true);
            float *dst=t->data+((size_t)level*cycles+c)*WT_SIZE;
            for(int i=0;i<WT_SIZE;i++)dst[i]=(float)(r[i]/WT_SIZE);
        }
    }
    atomic_store_explicit(&e->waveTables[slot],t,memory_order_release);
    return true;
}
bool cr_load(CREngine *e, int slot, const float *samples, int frames) {
    if (!samples || slot < 0 || slot >= CR_CLIPS || e->clips[slot].data || frames <= 0 || frames > CR_RATE * 600) return false;
    size_t bytes = (size_t)frames * 2 * sizeof(float);
    float *copy = malloc(bytes); if (!copy) return false;
    memcpy(copy, samples, bytes);
    int blocks=(frames+PEAK_STRIDE-1)/PEAK_STRIDE;
    float *extrema=malloc((size_t)blocks*2*sizeof(float));
    if (!extrema) { free(copy); return false; }
    for (int i=0;i<frames;i++) {
        float low=fminf(copy[2*i],copy[2*i+1]), high=fmaxf(copy[2*i],copy[2*i+1]);
        int bin=2*(i/PEAK_STRIDE);
        extrema[bin]=i%PEAK_STRIDE ? fminf(extrema[bin],low) : low;
        extrema[bin+1]=i%PEAK_STRIDE ? fmaxf(extrema[bin+1],high) : high;
    }
    e->clips[slot] = (Clip){copy, frames, true, extrema};
    return true;
}
bool cr_waveform(const CREngine *e,int slot,int start,int end,int columns,float *low,float *high) {
    if (!e || slot<0 || slot>=CR_CLIPS || !low || !high || columns<1) return false;
    const Clip *clip=&e->clips[slot];
    if (!clip->data || start<0 || end>clip->frames || end<=start) return false;
    for (int x=0;x<columns;x++) {
        int i=start+(int)((int64_t)(end-start)*x/columns);
        int stop=start+(int)((int64_t)(end-start)*(x+1)/columns);
        if (stop<=i) stop=i+1;
        float a=clip->data[2*i], b=a;
        while (i<stop) {
            if (i%PEAK_STRIDE==0 && stop-i>=PEAK_STRIDE) {
                int block=2*(i/PEAK_STRIDE);
                a=fminf(a,clip->extrema[block]); b=fmaxf(b,clip->extrema[block+1]); i+=PEAK_STRIDE;
            } else {
                a=fminf(a,fminf(clip->data[2*i],clip->data[2*i+1]));
                b=fmaxf(b,fmaxf(clip->data[2*i],clip->data[2*i+1])); i++;
            }
        }
        low[x]=a; high[x]=b;
    }
    return true;
}
// A cut is a boundary between two frames. Prefer a nearby crossing which is
// quiet on BOTH stereo channels; a zero in L+R alone can hide loud antiphase audio.
static bool sign_cross(float a,float b) {
    return (a<=0 && b>=0)||(a>=0 && b<=0);
}
int cr_zero_crossing(const CREngine *e,int slot,int frame,int minimum,int maximum,int radius) {
    if(!e||slot<0||slot>=CR_CLIPS||!e->clips[slot].data)return frame;
    const Clip *c=&e->clips[slot];
    int lo=minimum<0?0:minimum,hi=maximum>c->frames?c->frames:maximum;
    if(lo>hi)return frame;
    int target=frame<lo?lo:frame>hi?hi:frame;
    if(target==0||target==c->frames||radius<=0)return target;
    if(radius>CR_RATE/20)radius=CR_RATE/20;
    int first=target-radius;if(first<lo)first=lo;if(first<1)first=1;
    int last=target+radius;if(last>hi)last=hi;if(last>=c->frames)last=c->frames-1;
    if(first>last)return target;
    float localPeak=0;
    for(int i=first-1;i<=last;i++)
        localPeak=fmaxf(localPeak,fmaxf(fabsf(c->data[2*i]),fabsf(c->data[2*i+1])));
    if(localPeak<1e-7f)return target;
    float best=INFINITY;int chosen=target;
    for(int i=first;i<=last;i++){
        float l0=c->data[2*(i-1)],r0=c->data[2*(i-1)+1],l1=c->data[2*i],r1=c->data[2*i+1];
        bool lc=sign_cross(l0,l1),rc=sign_cross(r0,r1);
        if(!lc&&!rc)continue;
        float edge=fmaxf(fmaxf(fabsf(l0),fabsf(l1)),fmaxf(fabsf(r0),fabsf(r1)))/localPeak;
        // Keep rhythmic alignment: nearby quiet boundaries beat distant ones.
        float cost=edge+.28f*(float)abs(i-target)/radius;
        if(cost<best){best=cost;chosen=i;}
    }
    return chosen;
}
// A short broadband + first-difference envelope picks both drums and sharper
// musical attacks. The slow reference adapts to the local recording level.
// Markers are clustered within 30 ms, but do not rewrite any existing chops.
int cr_detect_transients(const float *samples,int frames,CRTransient *out,int capacity) {
    if(!samples||frames<2||!out||capacity<=0)return 0;
    enum { HOP=220, GAP=1323 };
    float slow=.002f,slowHF=.0008f,previous=.002f,previousHF=.0008f;
    float pl=0,pr=0;int count=0;
    for(int start=0;start<frames;start+=HOP){
        int end=start+HOP;if(end>frames)end=frames;
        double energy=0,high=0;float peak=0;
        for(int i=start;i<end;i++){
            float l=samples[2*i],r=samples[2*i+1];
            if(!isfinite(l))l=0;
            if(!isfinite(r))r=0;
            float dl=l-pl,dr=r-pr;pl=l;pr=r;
            energy+=(double)l*l+(double)r*r;high+=(double)dl*dl+(double)dr*dr;
            peak=fmaxf(peak,fmaxf(fabsf(l),fabsf(r)));
        }
        float rms=sqrtf((float)(energy/(2*(end-start))));
        float hf=sqrtf((float)(high/(2*(end-start))));
        float contrast=20*log10f((rms+.002f)/(slow+.002f));
        float hfContrast=20*log10f((hf+.001f)/(slowHF+.001f));
        float rise=20*log10f((rms+.002f)/(previous+.002f));
        float hfRise=20*log10f((hf+.001f)/(previousHF+.001f));
        float ampScore=fminf(contrast,rise+6),hfScore=fminf(hfContrast,hfRise+6);
        float strength=fminf(36,fmaxf(ampScore,hfScore));
        if(rms>.003f && (rise>2 || hfRise>3) && strength>=3){
            // Refine the onset within this short analysis block. Do not read
            // beyond the region or seek backwards into unrelated material.
            float threshold=fmaxf(.003f,fmaxf(peak*.12f,previous*1.25f));
            int at=start;
            for(int i=start;i<end;i++){
                if(fmaxf(fabsf(samples[2*i]),fabsf(samples[2*i+1]))>=threshold){at=i;break;}
            }
            if(at>0 && at<frames){
                if(count>0 && at-out[count-1].frame<GAP){
                    if(strength>out[count-1].strengthDB)out[count-1].strengthDB=strength;
                }else if(count<capacity){
                    out[count++]=(CRTransient){.frame=at,.strengthDB=strength};
                }else break;
            }
        }
        slow+=.13f*(rms-slow);slowHF+=.13f*(hf-slowHF);
        previous=rms;previousHF=hf;
    }
    return count;
}
void cr_share_clips(CREngine *borrower, const CREngine *owner) {
    for (int i = 0; i < CR_CLIPS; i++) {
        borrower->clips[i] = owner->clips[i]; borrower->clips[i].owned = false;
    }
}
// Cache access is producer/worker-only. Rendering holds an immutable reference
// supplied by its plan/command, and never locks, allocates or performs FFTs.
static void stretch_lock(CREngine *e){while(atomic_flag_test_and_set_explicit(&e->stretchLock,memory_order_acquire)){}}
static void stretch_unlock(CREngine *e){atomic_flag_clear_explicit(&e->stretchLock,memory_order_release);}
static CRPreparedAudio *find_audio(CREngine *e,int clip,int start,int end,int semitones,bool reverse,int frames) {
    for(int i=0;i<STRETCH_CACHE_ENTRIES;i++){
        CRPreparedAudio *a=e->stretchCache[i];
        if(a && a->clip==clip && a->start==start && a->end==end && a->semitones==semitones && a->reverse==reverse && a->frames==frames){
            retain_audio(a);return a;
        }
    }
    return NULL;
}
CRPreparedAudio *cr_cached_audio(CREngine *e,int clip,int start,int end,int semitones,bool reverse,int frames) {
    if(!e)return NULL;
    stretch_lock(e);CRPreparedAudio *a=find_audio(e,clip,start,end,semitones,reverse,frames);stretch_unlock(e);
    return a;
}
CRPreparedAudio *cr_prepare_audio(CREngine *e,int clip,int start,int end,int semitones,bool reverse,int frames) {
    const size_t limit=128u*1024u*1024u;
    if(!e||clip<0||clip>=CR_CLIPS||start<0||end<=start||frames<=0||
       semitones< -24||semitones>24||(size_t)frames>limit/(2*sizeof(float)))return NULL;
    const Clip source=e->clips[clip];
    if(!source.data||end>source.frames)return NULL;
    stretch_lock(e);
    CRPreparedAudio *found=find_audio(e,clip,start,end,semitones,reverse,frames);
    stretch_unlock(e);
    if(found)return found;
    // Expensive work happens outside the cache lock. Concurrent identical
    // requests are deduplicated when published.
    CRPreparedAudio *a=calloc(1,sizeof(*a));
    size_t bytes=(size_t)frames*2*sizeof(float);
    if(!a)return NULL;
    a->data=malloc(bytes);
    if(!a->data){free(a);return NULL;}
    if(!cr_hq_stretch(source.data+2*(size_t)start,end-start,a->data,frames,semitones,reverse)){
        free(a->data);free(a);return NULL;
    }
    a->clip=clip;a->start=start;a->end=end;a->semitones=semitones;a->reverse=reverse;a->frames=frames;
    atomic_init(&a->references,1);
    stretch_lock(e);
    found=find_audio(e,clip,start,end,semitones,reverse,frames);
    if(found){stretch_unlock(e);free(a->data);free(a);return found;}
    int slot=-1;
    for(int i=0;i<STRETCH_CACHE_ENTRIES;i++)if(!e->stretchCache[i]){slot=i;break;}
    // Only reclaim entries whose plans, voices and queued commands are all done.
    for(int i=0;i<STRETCH_CACHE_ENTRIES&&(slot<0||e->stretchBytes+bytes>limit);i++){
        CRPreparedAudio *old=e->stretchCache[i];
        if(old && atomic_load_explicit(&old->references,memory_order_acquire)==0){
            e->stretchBytes-=(size_t)old->frames*2*sizeof(float);
            free(old->data);free(old);e->stretchCache[i]=NULL;
            if(slot<0)slot=i;
        }
    }
    if(slot<0||e->stretchBytes+bytes>limit){
        stretch_unlock(e);free(a->data);free(a);return NULL;
    }
    e->stretchCache[slot]=a;e->stretchBytes+=bytes;
    stretch_unlock(e);return a;
}
static int stretch_frames(int start,int end,int explicitFrames,float ratio) {
    if(end<=start)return 0;
    if(explicitFrames>0)return explicitFrames;
    return (int)fmax(1,round((end-start)*clampf(ratio>0?ratio:1,.25f,4)));
}
static bool needs_audio(int clip,int start,int end,bool stretch,int pitch,int frames) {
    return clip>=0 && stretch && frames>0 && (frames!=end-start||pitch!=0);
}
static CRPreparedAudio *prepare_event(CREngine *e,CRTrackEvent v,bool *ok) {
    int frames=stretch_frames(v.start,v.end,v.fitFrames,v.durationRatio);
    if(v.release||!needs_audio(v.clip,v.start,v.end,v.stretch,v.semitones,frames))return NULL;
    CRPreparedAudio *a=cr_prepare_audio(e,v.clip,v.start,v.end,v.semitones,v.reverse,frames);
    if(!a)*ok=false;
    return a;
}
static bool send(CREngine *e, Command c) {
    unsigned head = atomic_load_explicit(&e->head, memory_order_relaxed);
    unsigned next = (head + 1) % QUEUE;
    if (next == atomic_load_explicit(&e->tail, memory_order_acquire)) return false;
    e->queue[head] = c; atomic_store_explicit(&e->head, next, memory_order_release);
    return true;
}
// Producer only: a synchronized delay must fit even at the minimum
// supported tempo (40 BPM). Never allocate in process_rack or recall.
static bool prepare_long_echo(CREngine *e,int target,CRMix fx) {
    CRDelay d=fx.echo;
    if(!d.enabled || e->allocatedEcho[target])return true;
    double maximumMS=d.sync ? 1500.*clampf(d.beats,.125f,8.f):clampf(d.timeMS,1,12000);
    if(maximumMS+40 <= (ECHO-2)*1000./CR_RATE)return true;
    e->allocatedEcho[target]=calloc((size_t)LONG_ECHO*2,sizeof(float));
    return e->allocatedEcho[target]!=NULL;
}
bool cr_group(CREngine *e,int slot,bool enabled,bool audible,float gain,CRMix fx,bool reset) {
    if(slot<0 || slot>=64) return false;
    if(enabled && !e->allocatedGroups[slot]) {
        e->allocatedGroups[slot]=calloc(1,sizeof(Submix));
        if(!e->allocatedGroups[slot]) return false;
    }
    if(enabled && !prepare_long_echo(e,65+slot,fx))return false;
    return send(e,(Command){.kind=GROUP,.index=slot,.bank=enabled,.a=gain,.b=audible,
                            .pad={.gate=reset},.mix=fx,.longEcho=e->allocatedEcho[65+slot]});
}
bool cr_perform(CREngine *e,int target,int param,float value) {
    if(target<0 || target>64 || param<0 || param>=15 || (target==64 && param<2)) return false;
    return send(e,(Command){.kind=PERFORM,.index=target,.bank=param,.a=value});
}
static bool enqueue_automation(CREngine *e,int scene,int target,int param,const float *points) {
    if(target<0 || target>64 || param<0 || param>=15 || (target==64 && param<2) || !points) return false;
    Command c={.kind=AUTO_LANE,.index=target,.bank=param,.a=scene};
    memcpy(c.points,points,sizeof(c.points)); return send(e,c);
}
bool cr_automation(CREngine *e,int target,int param,const float *points) {
    return enqueue_automation(e,-1,target,param,points);
}
bool cr_scene_automation(CREngine *e,int scene,int target,int param,const float *points) {
    return scene>=0 && scene<CR_PATTERNS && enqueue_automation(e,scene,target,param,points);
}
bool cr_pad(CREngine *e,int n,CRPad p) { return n>=0 && n<CR_PADS && send(e,(Command){.kind=SET_PAD,.index=n,.pad=p}); }
bool cr_pad_fx(CREngine *e,int n,CRMix fx) {
    return n>=0 && n<CR_PADS && prepare_long_echo(e,n,fx) &&
        send(e,(Command){.kind=PAD_FX,.index=n,.mix=fx,.longEcho=e->allocatedEcho[n]});
}
bool cr_pattern_beats(CREngine *e,int b,int beats) {
    return b>=0 && b<CR_PATTERNS && beats>=1 && beats<=32 &&
        send(e,(Command){.kind=PATTERN_LENGTH,.bank=b,.a=beats});
}
bool cr_lane(CREngine *e,int b,int n,int beats,const uint16_t pages[8]) {
    return cr_timed_lane(e,b,n,beats,1,0,pages);
}
bool cr_step_details(CREngine *e,int b,int n,const CRStepDetail details[128]) {
    if(b<0 || b>=CR_PATTERNS || n<0 || n>=CR_PADS || !details) return false;
    Command c={.kind=DETAILS,.index=n,.bank=b};memcpy(c.details,details,sizeof(c.details));return send(e,c);
}
bool cr_timed_lane(CREngine *e,int b,int n,int beats,int interval,int gate,const uint16_t pages[8]) {
    if (b<0 || b>=CR_PATTERNS || n<0 || n>=CR_PADS || beats<0 || beats>32 || !pages ||
        (interval!=1 && interval!=2 && interval!=4 && interval!=8) || gate<0 || gate>128) return false;
    Command c={.kind=LANE,.index=n,.bank=b,.a=beats,.b=interval,.points={gate}};
    memcpy(c.pages,pages,sizeof(c.pages));
    return send(e,c);
}
bool cr_row(CREngine *e,int b,int n,uint16_t bits) { return b>=0 && b<CR_PATTERNS && n>=0 && n<CR_PADS && send(e,(Command){.kind=ROW,.index=n,.bank=b,.a=bits}); }
bool cr_output_level(CREngine *e,float level) {
    return send(e,(Command){.kind=OUTPUT_LEVEL,.a=clampf(level,0,1)});
}
void cr_scope_select(CREngine *e,int target) {atomic_store(&e->scope.requested,target);}
int cr_scope_read(const CREngine *e,int target,int stage,CRWaveBin *bins,int capacity) {
    const EffectScope *s=&e->scope;
    if(!bins || capacity<1 || target<0 || stage<0 || stage>11 || atomic_load(&s->active)!=target) return 0;
    const ScopeTap *in=&s->taps[stage*2],*out=in+1;
    unsigned epoch=atomic_load(&s->epoch);
    unsigned aEnd=atomic_load(&in->completed),bEnd=atomic_load(&out->completed);
    unsigned end=aEnd<bEnd?aEnd:bEnd,start=end>(unsigned)capacity ? end-capacity : 0;
    if(end-start>SCOPE_BINS) start=end-SCOPE_BINS;
    for(unsigned j=start;j<end;j++) {
        unsigned k=j%SCOPE_BINS;
        uint64_t a=atomic_load(&in->bins[k]),b=atomic_load(&out->bins[k]);
        float pre[2],post[2];memcpy(pre,&a,sizeof(a));memcpy(post,&b,sizeof(b));
        bins[j-start]=(CRWaveBin){pre[0],pre[1],post[0],post[1]};
    }
    unsigned latestA=atomic_load(&in->completed),latestB=atomic_load(&out->completed);
    return atomic_load(&s->active)==target && atomic_load(&s->epoch)==epoch &&
        latestA-start<=SCOPE_BINS && latestB-start<=SCOPE_BINS ? (int)(end-start) : 0;
}
bool cr_spectrum_read(CREngine *e,int target,int stage,CRSpectrumBin *bins,int count) {
    if(!e || !bins || count<2 || count>2048 || target<0 || stage<0 || stage>11) return false;
    EffectScope *scope=&e->scope;
    unsigned epoch=atomic_load(&scope->epoch);
    if(atomic_load(&scope->active)!=target) return false;
    int index=stage*2;
    SpectrumTap *pre=&scope->taps[index].spectrum,*post=&scope->taps[index+1].spectrum;
    uint64_t serial=atomic_load(&post->published);
    if((serial>>32)!=epoch) return false;
    SpectrumWindow *before=spectrum_acquire(pre,serial);
    if(!before) return false;
    SpectrumWindow *after=spectrum_acquire(post,serial);
    if(!after) { atomic_store(&before->state,FFT_FREE); return false; }
    float a[FFT_SIZE/2+1],b[FFT_SIZE/2+1];
    spectrum_power(before,a);spectrum_power(after,b);
    atomic_store(&before->state,FFT_FREE);atomic_store(&after->state,FFT_FREE);
    double ratio=pow(1000.,1./(count-1)),half=sqrt(ratio),centre=20.*FFT_SIZE/CR_RATE;
    for(int i=0;i<count;i++,centre*=ratio) {
        double lo=fmax(1,centre/half), hi=fmin(FFT_SIZE/2,centre*half);
        bins[i]=(CRSpectrumBin){spectrum_level(a,centre,lo,hi),spectrum_level(b,centre,lo,hi)};
    }
    return atomic_load(&scope->epoch)==epoch && atomic_load(&scope->active)==target;
}
// Read paired stereo extrema in curve time without touching the audio callback.
bool cr_shape_wave_read(CREngine *e,int target,double cycleFrames,uint64_t *serial,
                        int32_t *lastColumn,CRWaveBin *bins,int count) {
    if(!e || !serial || !lastColumn || !bins || count<2 || count>2048 ||
       target<0 || !isfinite(cycleFrames) || cycleFrames<1)return false;
    EffectScope *s=&e->scope;
    unsigned epoch=atomic_load(&s->epoch);
    SpectrumTap *pre=&s->taps[22].spectrum,*post=&s->taps[23].spectrum;
    uint64_t now=atomic_load(&post->published);
    if(atomic_load(&s->active)!=target || !now || now==*serial || (now>>32)!=epoch)return false;
    SpectrumWindow *a=spectrum_acquire(pre,now);
    if(!a)return false;
    SpectrumWindow *b=spectrum_acquire(post,now);
    if(!b){atomic_store(&a->state,FFT_FREE);return false;}
    bool reset=!*serial || (*serial>>32)!=epoch || now<*serial;
    if(reset){memset(bins,0,(size_t)count*sizeof(*bins));*lastColumn=-1;}
    uint64_t hops=reset ? FFT_SIZE/FFT_HOP : now-*serial;
    int n=hops>=FFT_SIZE/FFT_HOP ? FFT_SIZE : (int)hops*FFT_HOP;
    double phase=b->phase,step=b->phaseStep;
    if(!isfinite(phase) || !isfinite(step) || fabs(step*cycleFrames-1)>0.02){
        step=1/cycleFrames;
        phase=(double)(now&UINT64_C(0xffffffff))*FFT_HOP*step;
    }
    for(int i=FFT_SIZE-n;i<FFT_SIZE;i++){
        double p=phase+(i-(FFT_SIZE-1))*step;
        int k=(int)((p-floor(p))*count);
        if(k<0 || k>=count)continue;
        CRWaveBin *v=&bins[k];
        if(k!=*lastColumn){*v=(CRWaveBin){0};*lastColumn=k;}
        for(int ch=0;ch<2;ch++){
            float x=a->samples[i][ch],y=b->samples[i][ch];
            v->inLow=fminf(v->inLow,x);v->inHigh=fmaxf(v->inHigh,x);
            v->outLow=fminf(v->outLow,y);v->outHigh=fmaxf(v->outHigh,y);
        }
    }
    atomic_store(&a->state,FFT_FREE);atomic_store(&b->state,FFT_FREE);
    if(atomic_load(&s->epoch)!=epoch || atomic_load(&s->active)!=target){*serial=0;return false;}
    *serial=now;
    return true;
}
// Phase-aligned short-time spectra from the actual shape input/output taps.
// All transforms run on the reader; no allocations, locks or FFTs in render.
// A serial prevents repeating a previously analyzed snapshot. Missing snapshots
// do not invent audio; the available overlapping windows are analyzed instead.
int cr_shape_spectrum_read(CREngine *e,int target,double cycleFrames,uint64_t *lastSerial,
                           CRSpectrumBin *bins,float *phases,int bands,int capacity) {
    if(!e || !lastSerial || !bins || !phases || target<0 || bands<2 || bands>128 ||
       capacity<1 || capacity>64 || !isfinite(cycleFrames) || cycleFrames<1) return 0;
    EffectScope *scope=&e->scope;
    unsigned epoch=atomic_load(&scope->epoch);
    if(atomic_load(&scope->active)!=target) return 0;
    SpectrumTap *pre=&scope->taps[22].spectrum,*post=&scope->taps[23].spectrum;
    uint64_t serial=atomic_load(&post->published);
    if(!serial || (serial>>32)!=epoch || serial==*lastSerial) return 0;
    SpectrumWindow *before=spectrum_acquire(pre,serial);
    if(!before) return 0;
    SpectrumWindow *after=spectrum_acquire(post,serial);
    if(!after) {atomic_store(&before->state,FFT_FREE);return 0;}
    int length=128;
    while(length<2048 && length*2<=cycleFrames/4)length*=2;
    int hop=length/2;
    uint64_t delta=(*lastSerial && (*lastSerial>>32)==epoch && serial>*lastSerial)
        ? serial-*lastSerial : FFT_SIZE/FFT_HOP;
    int advance=delta>=FFT_SIZE/FFT_HOP ? FFT_SIZE : (int)delta*FFT_HOP;
    int n=(advance+hop-1)/hop,available=(FFT_SIZE-length)/hop+1;
    if(n>available)n=available;
    if(n>capacity)n=capacity;
    float a[FFT_SIZE/2+1],b[FFT_SIZE/2+1];
    double ratio=pow(1000.,1./(bands-1)),half=sqrt(ratio);
    for(int k=0;k<n;k++) {
        int offset=FFT_SIZE-length-(n-1-k)*hop;
        double centreSample=offset+(length-1)*.5-(FFT_SIZE-1);
        double phase=after->phase+centreSample*after->phaseStep;
        // Bypassed/empty channels may use the dry scope path, which has no
        // processor phase. Use audio sample time in that case, not wall time.
        if(!isfinite(phase) || fabs(after->phaseStep*cycleFrames-1)>0.02)
            phase=((double)(serial&UINT64_C(0xffffffff))*FFT_HOP+centreSample)/cycleFrames;
        phases[k]=fminf(nextafterf(1,0),(float)(phase-floor(phase)));
        spectrum_power_range(before,offset,length,a);
        spectrum_power_range(after,offset,length,b);
        double centre=20.*length/CR_RATE;
        for(int j=0;j<bands;j++,centre*=ratio) {
            // Frequencies below the first resolved FFT bin are not measurable.
            if(centre<1) {bins[k*bands+j]=(CRSpectrumBin){-120,-120};continue;}
            double lo=fmax(1,centre/half),hi=fmin(length/2,centre*half);
            bins[k*bands+j]=(CRSpectrumBin){spectrum_level(a,centre,lo,hi),spectrum_level(b,centre,lo,hi)};
        }
    }
    atomic_store(&before->state,FFT_FREE);atomic_store(&after->state,FFT_FREE);
    if(atomic_load(&scope->epoch)!=epoch || atomic_load(&scope->active)!=target)return 0;
    *lastSerial=serial;
    return n;
}
bool cr_limiter(CREngine *e,bool on,float drive,float ceiling,float release) {
    return send(e,(Command){.kind=LIMITER,.bank=on,.a=drive,.b=ceiling,.points={release}});
}
bool cr_limiter_tp(CREngine *e,bool on,float drive,float ceiling,float release,int factor,int hop) {
    if((factor!=4 && factor!=8 && factor!=16)||(hop!=128 && hop!=192 && hop!=256))return false;
    return send(e,(Command){.kind=LIMITER,.bank=on,.a=drive,.b=ceiling,.points={release,(float)factor,(float)hop}});
}
bool cr_limiter_advanced(CREngine *e,bool on,float drive,float ceiling,float release,int factor,int hop,int style,float hold,float link,bool dc) {
    if((factor!=0 && factor!=4 && factor!=8 && factor!=16)||(hop!=128 && hop!=192 && hop!=256)||style<0||style>4)return false;
    return send(e,(Command){.kind=LIMITER,.bank=on,.a=drive,.b=ceiling,.points={release,(float)factor,(float)hop,(float)style,hold,link,dc?1:0,1}});
}
bool cr_limiter_monitor(CREngine *e,int mode) {
    return mode>=0 && mode<=2 && send(e,(Command){.kind=LIMITER_MONITOR,.index=mode});
}
int cr_gr_read(const CREngine *e,float *reduction,int capacity) {
    if(!e||!reduction||capacity<=0)return 0;
    const MasterLimiter *m=&e->limiter;
    unsigned end=atomic_load_explicit(&m->grCount,memory_order_acquire),count=end;
    if(count>GR_HISTORY)count=GR_HISTORY;
    if(count>(unsigned)capacity)count=(unsigned)capacity;
    for(unsigned i=0;i<count;i++)reduction[i]=atomic_load(&m->grHistory[(end-count+i)%GR_HISTORY])/100.f;
    return (int)count;
}
bool cr_reset_meter(CREngine *e) {return send(e,(Command){.kind=RESET_METER});}
CRLevels cr_levels(const CREngine *e) {
    const atomic_int *p=e->limiter.published;
    return (CRLevels){atomic_load(p)/100.f,atomic_load(p+1)/100.f,atomic_load(p+2)/100.f,atomic_load(p+3)/100.f,atomic_load(p+4)/100.f};
}
void cr_metronome(CREngine *e,bool enabled,float volume) {
    if(!e)return;
    int level=enabled && isfinite(volume) ? (int)lroundf(1000*clampf(volume,0,1)) : 0;
    atomic_store_explicit(&e->clickLevel,level,memory_order_relaxed);
}
void cr_monitor_peaks(CREngine *e, bool enabled) {
    atomic_store_explicit(&e->monitorPeaks, enabled, memory_order_relaxed);
}
CRPeak cr_channel_peak(const CREngine *e, int target) {
    if (target<0 || target>=129) return (CRPeak){0};
    uint64_t bits=atomic_load_explicit(&e->publishedPeaks[target], memory_order_relaxed);
    CRPeak peak;
    _Static_assert(sizeof(peak)==sizeof(bits), "Stereo meter format");
    memcpy(&peak,&bits,sizeof(peak));
    return peak;
}
static void collect_peak(CREngine *e, int target, const float *left, const float *right,
                         float gainL, float gainR, int frames) {
    if (!e->collectingPeaks) return;
    float l=0, r=0;
    for (int i=0; i<frames; i++) {
        l=fmaxf(l,fabsf(left[i])); r=fmaxf(r,fabsf(right[i]));
    }
    CRPeak *p=&e->pendingPeaks[target];
    p->left=fmaxf(p->left,l*gainL); p->right=fmaxf(p->right,r*gainR);
}
void cr_scale_output(CREngine *e,float *left,float *right,int frames) {
    if(e->limiter.enabled || e->limiter.factor) {
        limiter_render(&e->limiter,e->outputLevel,left,right,frames,atomic_load(&e->scope.active)==64 ? e->scope.taps+14 : NULL);
    } else {
        ScopeTap *scope=atomic_load(&e->scope.active)==64 ? e->scope.taps+14 : NULL;
        for(int i=0;i<frames;i++) {
            if(scope)scope_sample(scope,left[i],right[i]);
            left[i]*=e->outputLevel;right[i]*=e->outputLevel;
            if(scope)scope_sample(scope+1,left[i],right[i]);
        }
    }
    // Read project meters before adding the separate monitoring signal.
    if(e->collectingPeaks)collect_peak(e,64,left,right,1,1,frames);
    if(e->clickFrames==frames){
        for(int i=0;i<frames;i++){
            float tick=e->clickBlock[i];
            if(tick!=0){
                left[i]=clampf(left[i]+tick,-1,1);
                right[i]=clampf(right[i]+tick,-1,1);
            }
        }
    }
    e->clickFrames=0;
    if(!e->collectingPeaks)return;
    e->peakFrames+=frames;
    if (e->peakFrames>=CR_RATE/20) {
        for (int i=0; i<129; i++) {
            uint64_t bits;
            memcpy(&bits,&e->pendingPeaks[i],sizeof(bits));
            atomic_store_explicit(&e->publishedPeaks[i],bits,memory_order_relaxed);
        }
        memset(e->pendingPeaks,0,sizeof(e->pendingPeaks));
        e->peakFrames=0;
    }
}
bool cr_mix(CREngine *e,CRMix fx) {
    return prepare_long_echo(e,64,fx) && send(e,(Command){.kind=MIX,.mix=fx,.longEcho=e->allocatedEcho[64]});
}
bool cr_clock(CREngine *e,double bpm,double swing,int p) {
    return p>=0 && p<CR_PATTERNS && send(e,(Command){.kind=CLOCK,.index=p,.a=bpm,.b=swing});
}
bool cr_arrange(CREngine *e,const int32_t *scenes,int count) {
    if(count<0 || count>128 || (count && !scenes))return false;
    Command c={.kind=ARRANGE,.index=count};
    for(int i=0;i<count;i++){if(scenes[i]<0||scenes[i]>=CR_PATTERNS)return false;c.points[i]=(float)scenes[i];}
    return send(e,c);
}
int cr_song_position(const CREngine *e){return atomic_load(&e->visibleSection);}
bool cr_transport(CREngine *e,bool on) { return send(e,(Command){.kind=TRANSPORT,.a=on}); }
static bool timeline_valid(const CREngine *e,const CRTrackEvent *events,int count,int64_t length) {
    if(!e||count<0||count>131072||length<=0||length>(int64_t)CR_RATE*3600*4||(!events&&count))return false;
    for(int i=0;i<count;i++){
        CRTrackEvent v=events[i];
        if(v.frame<0||v.frame>length||(!v.release&&v.frame==length)||v.strip<0||v.strip>=CR_PADS||
            v.note<0||v.note>127||v.clip< -1||v.clip>=CR_CLIPS||
            (v.clip>=0&&(v.start<0||v.end<=v.start))||v.semitones< -24||v.semitones>24||
            !isfinite(v.velocity)||!isfinite(v.durationRatio)||v.fitFrames<0||v.chancePlusOne>101||(i&&events[i-1].frame>v.frame))return false;
    }
    return true;
}
CRPreparedTimeline *cr_prepare_timeline(CREngine *e,const CRTrackEvent *events,int count,int64_t length,bool loop) {
    if(!timeline_valid(e,events,count,length))return NULL;
    TimelineSwap *p=calloc(1,sizeof(*p));if(!p)return NULL;
    p->events=count?calloc((size_t)count,sizeof(*p->events)):NULL;
    if(count&&!p->events){free(p);return NULL;}
    p->count=count;p->length=length;p->loop=loop;
    // Compute off-thread so the callback can reject stale or structurally
    // changed plans in constant time without walking the event list.
    uint64_t signature=UINT64_C(14695981039346656037);
    signature=(signature^(uint64_t)length)*UINT64_C(1099511628211);
    signature=(signature^(uint64_t)loop)*UINT64_C(1099511628211);
    signature=(signature^(uint64_t)count)*UINT64_C(1099511628211);
    bool ok=true;
    for(int i=0;i<count;i++){
        CRTrackEvent v=events[i];
        const uint64_t keys[]={ (uint64_t)v.frame,(uint64_t)v.strip,(uint64_t)v.token,(uint64_t)v.note,(uint64_t)v.release,(uint64_t)v.chancePlusOne };
        for(unsigned k=0;k<sizeof(keys)/sizeof(keys[0]);k++)signature=(signature^keys[k])*UINT64_C(1099511628211);
        p->events[i].event=v;
        p->events[i].audio=prepare_event(e,events[i],&ok);
        if(!ok){free_timeline_swaps(p);return NULL;}
    }
    p->scheduleSignature=signature;
    return p;
}
void cr_discard_timeline(CRPreparedTimeline *plan){free_timeline_swaps(plan);}
bool cr_queue_prepared_timeline(CREngine *e,CRPreparedTimeline *p) {
    if(!p)return false;
    if(!e||!p->loop){free_timeline_swaps(p);return false;}
    free_timeline_swaps(atomic_exchange(&e->pendingSoundEdit,NULL));
    free_timeline_swaps(atomic_exchange(&e->pendingTimeline,p));reap_timeline_swaps(e);
    return true;
}
bool cr_timeline_queue(CREngine *e,const CRTrackEvent *events,int count,int64_t length) {
    return cr_queue_prepared_timeline(e,cr_prepare_timeline(e,events,count,length,true));
}
// A sound-only plan keeps the event order, count, tokens and musical times.
// The render thread adopts it without resetting the transport or releasing voices.
bool cr_queue_sound_edit(CREngine *e,CRPreparedTimeline *p) {
    if(!p)return false;
    if(!e||atomic_load(&e->pendingTimeline)||atomic_load(&e->timelineStop)||
       atomic_load(&e->visibleScheduleSignature)!=p->scheduleSignature){
        free_timeline_swaps(p);return false;
    }
    free_timeline_swaps(atomic_exchange(&e->pendingSoundEdit,p));reap_timeline_swaps(e);
    return true;
}
static int compare_live_events(const void *a,const void *b) {
    const LiveEventIndex *x=a,*y=b;
    if(x->token!=y->token)return x->token<y->token ? -1:1;
    return x->index-y->index;
}
// The control producer validates all pairs and builds the lookup before publication.
// A live edit and a sound-only edit occupy the same latest-wins queue. Never
// override a pending scene change, which intentionally has a different clock.
static bool queue_live(CREngine *e,TimelineSwap *p,double bpm) {
    if(!p)return false;
    if(!e || p->count%2 || p->loop!=atomic_load(&e->installedLoop) ||
       atomic_load(&e->pendingTimeline) || atomic_load(&e->timelineStop))goto invalid;
    if(p->count) {
        p->liveIndex=malloc((size_t)p->count*sizeof(*p->liveIndex));
        if(!p->liveIndex)goto invalid;
        for(int i=0;i<p->count;i++)p->liveIndex[i]=(LiveEventIndex){p->events[i].event.token,i};
        qsort(p->liveIndex,(size_t)p->count,sizeof(*p->liveIndex),compare_live_events);
        for(int i=0;i<p->count;i+=2) {
            CRTrackEvent a=p->events[p->liveIndex[i].index].event,b=p->events[p->liveIndex[i+1].index].event;
            if(a.token<=0 || a.token!=b.token || (i && p->liveIndex[i-1].token==a.token) ||
               a.release || !b.release || a.strip!=b.strip || a.note!=b.note || a.frame>=b.frame)goto invalid;
        }
    }
    p->live=true;p->liveTempo=bpm;
    free_timeline_swaps(atomic_exchange(&e->pendingSoundEdit,p));reap_timeline_swaps(e);
    return true;
invalid:
    free_timeline_swaps(p);return false;
}
bool cr_queue_live_edit(CREngine *e,CRPreparedTimeline *p) {return queue_live(e,p,0);}
bool cr_queue_tempo_edit(CREngine *e,CRPreparedTimeline *p,double bpm) {
    if(!isfinite(bpm) || bpm<40 || bpm>240){free_timeline_swaps(p);return false;}
    return queue_live(e,p,bpm);
}
bool cr_sound_edit_pending(const CREngine *e){return e && atomic_load(&e->pendingSoundEdit)!=NULL;}
bool cr_timeline_pending(const CREngine *e){return e && atomic_load(&e->pendingTimeline)!=NULL;}
void cr_timeline_stop(CREngine *e) {
    if(!e)return;
    cancel_timeline_swap(e);
    atomic_store(&e->timelineStop,true);
}
bool cr_install_timeline(CREngine *e,CRPreparedTimeline *p) {
    if(!p)return false;
    if(!e){free_timeline_swaps(p);return false;}
    cancel_timeline_swap(e);atomic_store(&e->timelineStop,false);
    free_events(e->timeline,e->timelineCount);
    e->timeline=p->events;e->timelineCount=p->count;e->timelineLength=p->length;e->timelineLoop=p->loop;
    atomic_store(&e->visibleScheduleSignature,p->scheduleSignature);
    atomic_store(&e->installedLoop,p->loop);
    free(p);e->timelineIndex=0;e->timelineFrame=0;e->timelinePlaying=false;
    atomic_store(&e->visibleTimeline,-1);return true;
}
bool cr_timeline_set(CREngine *e,const CRTrackEvent *events,int count,int64_t length,bool loop) {
    return cr_install_timeline(e,cr_prepare_timeline(e,events,count,length,loop));
}
bool cr_timeline_play_counted(CREngine *e,uint32_t seed,int beats,float volume) {
    if(!e || (beats!=0 && beats!=4) || !isfinite(volume))return false;
    return send(e,(Command){.kind=TIMELINE_PLAY,.a=seed?seed:0x51f15e5du,
                            .index=beats,.b=lroundf(1000*clampf(volume,0,1))});
}
bool cr_timeline_play_seeded(CREngine *e,uint32_t seed){
    return cr_timeline_play_counted(e,seed,0,0);
}
static void publish_song_frame(CREngine *e) {
    // Keep -1 reserved for stopped, including at the final count-in sample.
    atomic_store(&e->visibleTimeline,e->timelineFrame<0 ? e->timelineFrame-1 : e->timelineFrame);
}
bool cr_timeline_play(CREngine *e){return cr_timeline_play_seeded(e,0x51f15e5du);}
int64_t cr_timeline_frame(const CREngine *e){return atomic_load(&e->visibleTimeline);}
bool cr_track_hit_prepared(CREngine *e,CRTrackEvent v,CRPreparedAudio *a) {
    if(!e||v.strip<0||v.strip>=CR_PADS||v.note<0||v.note>127||v.clip< -1||v.clip>=CR_CLIPS||v.fitFrames<0||
       !send(e,(Command){.kind=TRACK_HIT,.track=v,.preparedAudio=a})){
        cr_discard_audio(a);return false;
    }
    return true;
}
bool cr_track_hit(CREngine *e,CRTrackEvent v){
    if(!e||v.strip<0||v.strip>=CR_PADS||v.note<0||v.note>127||v.clip< -1||v.clip>=CR_CLIPS||v.fitFrames<0)return false;
    bool ok=true;CRPreparedAudio *a=prepare_event(e,v,&ok);
    return ok && cr_track_hit_prepared(e,v,a);
}
bool cr_track_release(CREngine *e,int strip,int token,int note){
    if(strip<0||strip>=CR_PADS||note<0||note>127)return false;
    return send(e,(Command){.kind=TRACK_RELEASE,.track={.strip=strip,.token=token,.note=note,.release=true,.clip=-1}});
}
void cr_synth_perform(CREngine *e,int pad,float bend,float wheel) {
    if(!e||pad<0||pad>=CR_PADS||!isfinite(bend)||!isfinite(wheel))return;
    atomic_store(&e->synthBend[pad],(int)lrintf(clampf(bend,-12,12)*1000));
    atomic_store(&e->synthWheel[pad],(int)lrintf(clampf(wheel,0,1)*10000));
}
bool cr_keyboard(CREngine *e,int pad,int channel,int note,int velocity) {
    return pad>=0 && pad<CR_PADS && channel>=0 && channel<16 && note>=0 && note<128 && velocity>=0 && velocity<128 &&
        send(e,(Command){.kind=KEYBOARD,.index=pad,.bank=channel,.a=note,.b=velocity});
}
bool cr_hit(CREngine *e,int n,float v) { return n>=0 && n<CR_PADS && send(e,(Command){.kind=HIT,.index=n,.a=v}); }
bool cr_release(CREngine *e,int n) { return n>=0 && n<CR_PADS && send(e,(Command){.kind=RELEASE,.index=n}); }
bool cr_audition_prepared(CREngine *e,CRPad p,CRPreparedAudio *a) {
    if(!e||!send(e,(Command){.kind=AUDITION,.pad=p,.preparedAudio=a})){cr_discard_audio(a);return false;}
    return true;
}
bool cr_audition(CREngine *e,CRPad p) {
    int frames=stretch_frames(p.start,p.end,p.fitFrames,p.durationRatio);
    CRPreparedAudio *a=NULL;
    if(p.fitBeats==0 && needs_audio(p.clip,p.start,p.end,p.stretch,p.semitones,frames)){
        a=cr_prepare_audio(e,p.clip,p.start,p.end,p.semitones,p.reverse,frames);
        if(!a)return false;
    }
    return cr_audition_prepared(e,p,a);
}
bool cr_stop_audition(CREngine *e) { return send(e,(Command){.kind=STOP_AUDITION}); }
int cr_audition_frame(const CREngine *e) { return atomic_load_explicit(&e->auditionFrame,memory_order_relaxed); }
int cr_step(const CREngine *e) { return atomic_load_explicit(&e->visibleStep,memory_order_relaxed); }
int cr_nearest_step(const CREngine *e) { return atomic_load_explicit(&e->nearest,memory_order_relaxed); }

int cr_midi_count(const CREngine *e) { return e->eventCount; }
const CRMidiEvent *cr_midi_events(const CREngine *e) { return e->events; }
struct CRHostClock { _Atomic(uint64_t) value; };
CRHostClock *cr_host_clock_create(void) {
    CRHostClock *clock=malloc(sizeof(*clock));
    if (clock) atomic_init(&clock->value, ((uint64_t)100000 << 32)|((uint64_t)4 << 50));
    return clock;
}
void cr_host_clock_destroy(CRHostClock *clock) { free(clock); }
void cr_host_publish(CRHostClock *clock,const CREngine *e) {
    uint64_t tempo=(uint64_t)llround(e->bpm*1000);
    uint64_t value=(tempo<<32)|((uint64_t)e->patternBeats[e->pattern]<<50)|(uint32_t)e->blockStart|((uint64_t)(e->playing||e->timelinePlaying)<<63);
    atomic_store_explicit(&clock->value,value,memory_order_relaxed);
}
CRTime cr_host_time(const CRHostClock *clock) {
    uint64_t value=atomic_load_explicit(&clock->value,memory_order_relaxed);
    double bpm=((value>>32)&0x3ffff)/1000., frames=(uint32_t)value;
    return (CRTime){bpm, frames*bpm/(60.*CR_RATE), frames, (int)((value>>50)&63), (value>>63)!=0};
}
static void emit(CREngine *e,int pad,int status,int note,int velocity) {
    if (e->eventCount < 1023) {
        e->events[e->eventCount++]=(CRMidiEvent){e->offset,pad,(uint8_t)status,(uint8_t)note,(uint8_t)velocity};
    } else if (e->eventCount == 1023) {
        e->events[e->eventCount++]=(CRMidiEvent){e->offset,-1,0xb0,123,0};
        memset(e->held,0,sizeof(e->held));
    }
}
static void note_off(CREngine *e,int pad) {
    int key=e->held[pad]; e->held[pad]=0; e->sequenced[pad]=false;
    if (!key) return;
    if (!e->pads[pad].isolated)
        for (int i=0;i<CR_PADS;i++) if (!e->pads[i].isolated && e->held[i]==key) return;
    emit(e,pad,0x80,key-1,0);
}
static bool audible(const CREngine *e,int n) {
    return !e->pads[n].muted && (!e->solos || e->pads[n].solo);
}
static inline float osc_sine(const CREngine *e,double phase) {
    phase-=floor(phase);double at=phase*2048;int i=(int)at;
    return e->sine[i]+(e->sine[i+1]-e->sine[i])*(float)(at-i);
}
// Band-limited discontinuities for explicit analogue waveforms. The old
// additive morph stays available so saved projects retain their original sound.
static inline double poly_blep(double t,double dt) {
    if(dt<=0)return 0;
    if(t<dt){double x=t/dt;return x+x-x*x-1;}
    if(t>1-dt){double x=(t-1)/dt;return x*x+x+x+1;}
    return 0;
}
static float analogue_wave(const CREngine *e,int wave,double t,double dt,double width) {
    t-=floor(t);dt=fmin(.45,fmax(0,dt));
    switch(wave) {
        case 1:return osc_sine(e,t);
        case 2: {
            float x=0;
            int harmonics=dt>0?(int)fmin(15,floor(.45/dt)):15;
            for(int n=1;n<=harmonics;n+=2)x+=(n%4==1?1.f:-1.f)*osc_sine(e,t*n)/(n*n);
            return x*.81f;
        }
        case 3:return (float)(2*t-1-poly_blep(t,dt));
        case 4:width=.5;break;
        case 5:width=fmax(.05,fmin(.95,width));break;
        default:return osc_sine(e,t);
    }
    double edge=t-width;if(edge<0)edge+=1;
    return (float)((t<width?1.:-1.)+poly_blep(t,dt)-poly_blep(edge,dt)-(2*width-1));
}
static inline float synth_soft(float x) {
    return x/(1+.30f*fabsf(x));
}
static float synth_damping(CRSynth s) {
    float r=clampf(s.resonance,0,1);
    switch(s.character) {
        case 1:return 1.41421356f-.95f*r;
        case 2:return 1.8f-1.55f*r;
        case 3:return 2.25f-1.85f*r;
        default:return 2-1.8f*r;
    }
}
static void synth_filter_coeff(Voice *v,CRSynth s,float cutoff) {
    v->svfG=tanf(3.14159265f*clampf(cutoff,20,18000)/CR_RATE);
    v->svfA=1/(1+v->svfG*(v->svfG+synth_damping(s)));
    v->svfA2=1/(1+v->svfG*(v->svfG+1.41421356f));
}
static void synth_modulation(CREngine *e,Voice *v,CRSynth s) {
    float wheel=v->number>=0?atomic_load(&e->synthWheel[v->number])/10000.f:0;
    int bend=v->number>=0?atomic_load(&e->synthBend[v->number]):0;
    if(v->number>=0 && bend!=e->synthBendSeen[v->number]){
        e->synthBendSeen[v->number]=bend;e->synthBendRate[v->number]=exp2(bend/12000.);
    }
    double base=v->number>=0?e->synthBendRate[v->number]:1;
    float wave=osc_sine(e,v->lfoPhase);
    if(s.lfoShape==1)wave=(float)(1-4*fabs(v->lfoPhase-.5));
    if(s.lfoShape==2)wave=v->lfoPhase<.5?1:-1;
    v->lfoPhase+=32*clampf(s.lfoRate,.1f,20)/CR_RATE;v->lfoPhase-=floor(v->lfoPhase);
    float value[5]={0};
    if(s.lfoTarget>=0&&s.lfoTarget<5)value[s.lfoTarget]+=clampf(s.lfoAmount,0,1)*wave;
    if(s.wheelTarget>=0&&s.wheelTarget<5)
        value[s.wheelTarget]+=wheel*clampf(s.wheelAmount,0,1)*(s.wheelTarget==0?wave:1);
    v->performanceRate=base*(value[0]==0?1:exp2(clampf(value[0],-1,1)/6.));
    v->modBlend=clampf(s.oscMix+.65f*value[3],0,1);
    v->modMorph=clampf(s.morph+.65f*value[3],0,1);
    v->modWidth=clampf(s.pulseWidth+.35f*value[4],.05f,.95f);
    s.resonance=clampf(s.resonance+.7f*value[2],0,1);
    v->modDamping=synth_damping(s);
    float octave=clampf(s.envAmount,-4,4)*v->filterEnv+2*value[1]+clampf(s.keyTrack,0,1)*(s.note-60)/12.f;
    synth_filter_coeff(v,s,s.cutoff*(octave==0?1:exp2f(octave)));
}
// Slightly stretched unison strings and a brief hammer strike. The bright
// partials recede independently of the patch's amplitude and filter envelopes.
static inline float struck_tone(const CREngine *e,Voice *v,float x,double f,float amount) {
    float level=clampf(amount,0,1), touch=.25f+.75f*v->strikeVelocity;
    float body=.22f*(osc_sine(e,v->stringA)+osc_sine(e,v->stringB));
    float edge=0;
    if(f*2.01<.45*CR_RATE)edge+=.30f*osc_sine(e,2*v->stringB);
    if(f*3.01<.45*CR_RATE)edge+=.23f*osc_sine(e,3*v->stringA);
    if(f*5.02<.45*CR_RATE)edge+=.14f*osc_sine(e,5*v->stringB);
    if(f*7.03<.45*CR_RATE)edge+=.08f*osc_sine(e,7*v->stringA);
    v->stringA+=f*.99865/CR_RATE;v->stringA-=floor(v->stringA);
    v->stringB+=f*1.00195/CR_RATE;v->stringB-=floor(v->stringB);
    uint32_t r=v->noiseState;r^=r<<13;r^=r>>17;r^=r<<5;v->noiseState=r;
    float tap=((float)(r>>8)/8388607.5f-1)*v->strikeNoise;
    v->strikeNoise*=.9966f; // roughly 7 ms
    v->strikeBody*=.999855f;
    if(v->strikeNoise<1.e-7f)v->strikeNoise=0;
    if(v->strikeBody<1.e-7f)v->strikeBody=0;
    return (x+level*(body+touch*(edge*v->strikeBody+.21f*tap)))/(1+.68f*level);
}
static float fm_tail_step(float ms) {
    return ms>0 ? expf(-2.525729f/(clampf(ms,1,5000)*CR_RATE/1000)) : 1;
}
static float synth_sample(CREngine *e,Voice *v) {
    CRSynth s=v->pad.synth;
    if(s.envAmount!=0) {
        if(v->releasing)v->filterEnv*=v->filterEnvRelease;
        else {
            float a=fmaxf(1,clampf(s.filterAttack,.5f,5000)*CR_RATE/1000);
            float d=fmaxf(1,clampf(s.filterDecay,1,5000)*CR_RATE/1000);
            float sustain=clampf(s.filterSustain,0,1);
            v->filterEnv=v->age<a?fminf(1,(v->age+1)/a):sustain+(1-sustain)*fmaxf(0,1-(v->age-a)/d);
        }
    }
    if((v->age&31)==0)synth_modulation(e,v,s);
    // The sweep moves continuously in semitones and holds at key-up.
    double f=v->frequency*v->performanceRate;
    if(s.pitchRise!=0) {
        f*=v->sweepRatio;
        if(!v->releasing && v->age<v->sweepFrames)v->sweepRatio*=v->sweepStep;
        f=fmin(f,.44*CR_RATE);
    }
    float x=0;
    if(s.mode==0 && s.waveA>0) {
        double rate=f/CR_RATE*v->driftRate;
        double rateB=f/CR_RATE*v->oscBRate;
        float a=rate<.45?analogue_wave(e,s.waveA,v->oscPhase,rate,v->modWidth):0;
        float b=0;
        if(v->modBlend>0 && rateB<.45)b=analogue_wave(e,s.waveB,v->oscBPhase,rateB,v->modWidth);
        float mix=v->modBlend,mixC=clampf(s.oscMixC,0,1);
        double rateC=f/CR_RATE*v->oscCRate;
        float third=mixC>0 && rateC<.45?analogue_wave(e,s.waveC,v->oscCPhase,rateC,v->modWidth):0;
        x=.72f*((1-mixC)*((1-mix)*a+mix*b)+mixC*third);
        v->oscCPhase+=rateC;v->oscCPhase-=floor(v->oscCPhase);
        v->oscBPhase+=rateB;v->oscBPhase-=floor(v->oscBPhase);
        if(s.subLevel>0) {
            x+=.45f*clampf(s.subLevel,0,1)*osc_sine(e,v->subPhase);
            v->subPhase+=rate*.5;v->subPhase-=floor(v->subPhase);
        }
        if(s.noiseLevel>0) {
            uint32_t r=v->noiseState;r^=r<<13;r^=r>>17;r^=r<<5;v->noiseState=r;
            x+=.18f*clampf(s.noiseLevel,0,1)*((float)(r>>8)/8388607.5f-1);
        }
        x/=1+.45f*clampf(s.subLevel,0,1)+.18f*clampf(s.noiseLevel,0,1);
    } else if(s.mode==3 && v->wavetable) {
        x=.72f*wt_sample(v->wavetable,v->oscPhase,v->modMorph,f);
    } else if(s.mode==2) {
        double ratio=clampf(s.ratio,.25f,16);
        double index=fmin(clampf(s.index,0,12),fmax(0,(.44*CR_RATE/f-1)/ratio-1));
        if(s.fmDecay>0){
            index*=.025+.975*v->fmTail;
            v->fmTail*=v->fmStep;
            if(v->fmTail<1.e-7f)v->fmTail=0;
        }
        x=osc_sine(e,v->oscPhase+index*osc_sine(e,v->modPhase)/6.283185307179586);
        v->modPhase+=f*ratio/CR_RATE;v->modPhase-=floor(v->modPhase);
    } else {
        int maxH=(int)fmin(s.mode==1?8:16,floor(.45*CR_RATE/f));
        float morph=s.mode==3?v->modMorph:clampf(s.morph,0,1);
        for(int n=1;n<=maxH;n++) {
            float w,saw=(n%2?1.f:-1.f)/n,pulse=n%2?1.f/n:0;
            if(s.mode==1)w=clampf(s.harmonics[n-1],-1,1);
            else if(s.mode==3) {
                float tri=n%2?(n%4==1?1.f:-1.f)/(n*n):0;
                w=morph<.5f?tri+(saw-tri)*2*morph:saw+(pulse-saw)*(2*morph-1);
            } else w=saw+(pulse-saw)*morph;
            x+=w*osc_sine(e,v->oscPhase*n);
        }
        x*=v->oscNorm;
    }
    v->oscPhase+=f/CR_RATE*(s.mode==0 && s.waveA>0?v->driftRate:1);v->oscPhase-=floor(v->oscPhase);
    if(s.hammer>0)x=struck_tone(e,v,x,f,s.hammer);
    float drive=clampf(s.characterDrive,0,1);
    if(drive>0) {
        float amount=1+drive*3;
        if(s.character==2) x=(synth_soft(x*amount+.15f*drive)-synth_soft(.15f*drive))/(1+.7f*drive);
        else x=synth_soft(x*amount)/(1+.7f*drive);
    }
    float v3=x-v->ic2,v1=v->svfA*(v->ic1+v->svfG*v3),v2=v->ic2+v->svfG*v1;
    v->ic1=2*v1-v->ic1;v->ic2=2*v2-v->ic2;
    float filtered=v2;
    if(s.character==1) {
        // Two cascaded low-pass sections: a warm 24 dB/oct response, not a
        // circuit-calibrated model of any commercial synthesizer.
        float y=v2-v->ic4;
        float b=v->svfA2*(v->ic3+v->svfG*y);
        float l=v->ic4+v->svfG*b;
        v->ic3=2*b-v->ic3;v->ic4=2*l-v->ic4;
        filtered=l;
    } else if(s.filterMode==1)filtered=v1;
    else if(s.filterMode==2) {
        filtered=x-v->modDamping*v1-v2;
    }
    if(s.character==2)filtered=synth_soft(filtered*(1+.6f*drive));
    if(v->releasing)v->envelope*=v->releaseCoeff;
    else if(v->age<v->attackFrames)v->envelope=fminf(1,(v->age+1)/v->attackFrames);
    else v->envelope=v->sustain+(1-v->sustain)*fmaxf(0,1-(v->age-v->attackFrames)/v->decayFrames);
    v->age++;
    if(v->releasing && v->envelope<.0001f)v->active=false;
    return filtered*v->envelope;
}
static Voice *trigger_prepared(CREngine *e,int number,CRPad p,float velocity,CRPreparedAudio *audio) {
    if (p.muted || (number>=0 && !audible(e,number))) return NULL;
    if (number>=0 && p.midiNotePlusOne>0 && p.midiNotePlusOne<=128) {
        note_off(e,number);
        if (p.level<=0 && !p.isolated) return NULL;
        int key=(int)clampf(p.midiNotePlusOne+p.semitones,1,128);
        e->held[number]=key;
        emit(e,number,0x90,key-1,(int)clampf(roundf(velocity*(p.isolated?1.f:p.level)*127),1,127));
        return NULL;
    }
    if(p.synth.enabled && number>=0) {
        for(int i=0;i<VOICES;i++) {
            Voice *old=&e->voices[i];
            if(old->active && ((old->number==number && (!old->pad.synth.enabled || old->pad.synth.note==p.synth.note)) ||
                (p.choke && old->pad.choke==p.choke))) {
                old->releasing=true;
                if(old->pad.synth.enabled && p.choke)old->releaseCoeff=.96f;
            }
        }
        unsigned slot=e->nextVoice;
        int limit=p.synth.voiceLimit, count=0, oldest=-1, released=-1;
        if(limit>0) {
            for(int i=0;i<VOICES;i++) {
                Voice *old=&e->voices[i];
                if(!old->active || !old->pad.synth.enabled || old->number!=number)continue;
                count++;
                if(oldest<0 || old->age>e->voices[oldest].age)oldest=i;
                if(old->releasing && (released<0 || old->age>e->voices[released].age))released=i;
            }
        }
        if(limit>0 && count>=limit && oldest>=0)slot=(unsigned)(released>=0?released:oldest);
        else for(int i=0;i<VOICES;i++){slot=(e->nextVoice+i)%VOICES;if(!e->voices[slot].active)break;}
        e->nextVoice=(slot+1)%VOICES;
        Voice *v=&e->voices[slot];
        float voiceGain=clampf(velocity,0,1);
        if(limit>1)voiceGain*=sqrtf(2.f/fmaxf(2,limit));
        cr_discard_audio(v->preparedAudio);
        *v=(Voice){.pad=p,.number=number,.active=true,.left=voiceGain,.right=voiceGain};
        v->frequency=440*pow(2,(clampf(p.synth.note+p.semitones,0,127)-69)/12.);
        v->sweepRatio=1;
        if(p.synth.pitchRise!=0){
            v->sweepFrames=(int)fmaxf(1,clampf(p.synth.filterAttack,.5f,5000)*CR_RATE/1000);
            v->sweepStep=exp2(clampf(p.synth.pitchRise,-36,36)/(12.*v->sweepFrames));
        }
        v->strikeVelocity=clampf(velocity,0,1);
        v->strikeNoise=v->strikeBody=1;
        v->fmTail=1;
        v->fmStep=fm_tail_step(p.synth.fmDecay);
        v->wavetable=p.synth.mode==3?find_wavetable(e,p.synth.wavetableKey):NULL;
        v->attackFrames=fmaxf(1,clampf(p.synth.attack,.5f,5000)*CR_RATE/1000);
        v->decayFrames=fmaxf(1,clampf(p.synth.decay,1,5000)*CR_RATE/1000);
        v->sustain=clampf(p.synth.sustain,0,1);
        v->releaseCoeff=expf(-6.907755f/(clampf(p.synth.release,1,5000)*CR_RATE/1000));
        synth_filter_coeff(v,p.synth,p.synth.cutoff);
        v->noiseState=0x51f15e5du ^ (uint32_t)(slot*2654435761u) ^ (uint32_t)(p.synth.note*97);
        double offset=((double)((v->noiseState>>8)&65535)/32767.5-1)*clampf(p.synth.drift,0,1)*8;
        v->driftRate=exp2(offset/1200);
        v->oscBRate=exp2((clampf(p.synth.detuneCents,-50,50)-offset*.7)/1200+clampf(p.synth.oscOctave,-2,2));
        v->oscCRate=exp2(clampf(p.synth.oscTuneC,-24,24)/12.);
        v->performanceRate=1;v->modBlend=clampf(p.synth.oscMix,0,1);v->modMorph=clampf(p.synth.morph,0,1);
        v->modWidth=clampf(p.synth.pulseWidth,.05f,.95f);v->modDamping=synth_damping(p.synth);
        v->filterEnvRelease=expf(-6.907755f/(clampf(p.synth.filterRelease,1,5000)*CR_RATE/1000));
        float norm=0;for(int i=0;i<8;i++)norm+=fabsf(clampf(p.synth.harmonics[i],-1,1));
        v->oscNorm=p.synth.mode==1?1/fmaxf(1,norm):.55f;
        return v;
    }
    if (p.clip < 0 || p.clip >= CR_CLIPS) return NULL;
    Clip c = e->clips[p.clip];
    if (!c.data || p.end > c.frames || p.start < 0 || p.end <= p.start) return NULL;
    for (int i=0;i<VOICES;i++) {
        Voice *old=&e->voices[i];
        if (old->active && ((old->number==number && !p.polySample) || (p.choke && old->pad.choke==p.choke))) old->releasing=true;
    }
    unsigned slot=e->nextVoice;
    for (int i=0;i<VOICES;i++) { slot=(e->nextVoice+i)%VOICES; if (!e->voices[slot].active) break; }
    e->nextVoice=(slot+1)%VOICES;
    float gain=clampf((number<0?p.level:1.f)*velocity,0,1.5f);
    cr_discard_audio(e->voices[slot].preparedAudio);
    retain_audio(audio);
    e->voices[slot]=(Voice){.pad=p,.number=number,.active=true,.envelope=1,.preparedAudio=audio,
        .cursor=p.reverse?p.end-1:p.start,.rate=pow(2.,p.semitones/12.)*(p.reverse?-1:1),
        .left=gain*(number<0?sqrtf(1-clampf(p.pan,0,1)):1),.right=gain*(number<0?sqrtf(1+clampf(p.pan,-1,0)):1)};
    if (p.stretch && !audio) {
        Voice *v=&e->voices[slot];
        int length=p.end-p.start;
        double duration=p.fitFrames>0 ? p.fitFrames : p.fitBeats>0 ? clampf(p.fitBeats,1,32)*60.*CR_RATE/e->bpm :
            length*clampf(p.durationRatio>0?p.durationRatio:1,.25f,4);
        v->outputFrames=(int)fmax(1,round(duration));
        v->pitch=fabs(v->rate);
        // At unity the original interpolation path is sample-exact.
        if (v->outputFrames!=length || p.semitones!=0) {
            v->hop=(int)fmax(1,fmin(512,floor((length-1)/(2*v->pitch))));
        }
    }
    return &e->voices[slot];
}
static Voice *trigger(CREngine *e,int number,CRPad p,float velocity) {
    return trigger_prepared(e,number,p,velocity,NULL);
}
// The track event overrides the region or note, not the mixer strip. This
// allows multiple independent clip instances to share a source without sharing edits.
static void track_event(CREngine *e,CRTrackEvent v,CRPreparedAudio *audio) {
    int n=v.strip;CRPad p=e->pads[n];
    if(v.release) {
        if(p.midiNotePlusOne>0 && e->timelineNotes[n][v.note] && e->timelineNotes[n][v.note]==v.token){
            e->timelineNotes[n][v.note]=0;emit(e,n,0x80,v.note,0);
        }
        for(int i=0;i<VOICES;i++)if(e->voices[i].active&&e->voices[i].number==n&&e->voices[i].token==v.token)e->voices[i].releasing=true;
        return;
    }
    if(!audible(e,n))return;
    if(p.midiNotePlusOne>0&&!p.synth.enabled) {
        if(e->timelineNotes[n][v.note])emit(e,n,0x80,v.note,0);
        e->timelineNotes[n][v.note]=v.token;emit(e,n,0x90,v.note,(int)clampf(roundf(v.velocity*127),1,127));return;
    }
    if(p.synth.enabled)p.synth.note=v.note;
    else if(v.clip>=0){p.clip=v.clip;p.start=v.start;p.end=v.end;p.semitones=v.semitones;p.reverse=v.reverse;
        p.stretch=v.stretch;p.durationRatio=v.durationRatio>0?v.durationRatio:1;p.fitBeats=0;p.fitFrames=v.fitFrames;p.loop=false;p.polySample=true;}
    Voice *voice=trigger_prepared(e,n,p,v.velocity,audio);
    if(voice){voice->token=v.token;voice->timelineNote=v.note;}
}
static void timeline_notes_off(CREngine *e) {
    for(int n=0;n<CR_PADS;n++)for(int k=0;k<128;k++)if(e->timelineNotes[n][k]) {
        e->timelineNotes[n][k]=0;emit(e,n,0x80,k,0);
    }
    for(int i=0;i<VOICES;i++)if(e->voices[i].active&&e->voices[i].token>0)e->voices[i].releasing=true;
}
static bool timeline_chance(CREngine *e,uint8_t chance) {
    if(!chance||chance>=101)return true;
    if(chance==1)return false;
    uint32_t x=e->timelineRandom;
    x^=x<<13;x^=x>>17;x^=x<<5;e->timelineRandom=x;
    return (uint64_t)x*100/((uint64_t)UINT32_MAX+1)<(unsigned)(chance-1);
}
static void retire_timeline(CREngine *e,TimelineSwap *p) {
    TimelineSwap *retired=atomic_load(&e->retiredTimeline);
    do {p->next=retired;} while(!atomic_compare_exchange_weak(&e->retiredTimeline,&retired,p));
}
// Keep only the voices whose original hit still surrounds the next frame.
// Each lookup costs at most 17 comparisons, irrespective of song duration.
static bool live_note_held(const TimelineSwap *p,int token,int strip,int note,int64_t frame) {
    int lo=0,hi=p->count/2;
    while(lo<hi) {
        int mid=lo+(hi-lo)/2;
        const LiveEventIndex *key=&p->liveIndex[2*mid];
        if(key->token<token)lo=mid+1;
        else if(key->token>token)hi=mid;
        else {
            const CRTrackEvent *on=&p->events[key[0].index].event;
            const CRTrackEvent *off=&p->events[key[1].index].event;
            return on->strip==strip && on->note==note && on->frame<frame && off->frame>=frame;
        }
    }
    return false;
}
static void apply_live_edit(CREngine *e,TimelineSwap *p) {
    int64_t frame=e->timelineFrame;
    if(p->liveTempo>0 && p->liveTempo!=e->bpm) {
        frame=(int64_t)llround((double)frame*e->bpm/p->liveTempo);
        e->bpm=p->liveTempo;
    }
    if(p->loop && frame>=0)frame%=p->length;
    // Never replay the past. Events exactly on this block boundary are due.
    int lo=0,hi=p->count;
    while(lo<hi) {
        int mid=lo+(hi-lo)/2;
        if(p->events[mid].event.frame<frame)lo=mid+1;else hi=mid;
    }
    for(int n=0;n<CR_PADS;n++)for(int k=0;k<128;k++) {
        int token=e->timelineNotes[n][k];
        if(token>0 && !live_note_held(p,token,n,k,frame)) {
            e->timelineNotes[n][k]=0;emit(e,n,0x80,k,0);
        }
    }
    for(int i=0;i<VOICES;i++) {
        Voice *v=&e->voices[i];
        if(v->active && !v->releasing && v->token>0 &&
           !live_note_held(p,v->token,v->number,v->timelineNote,frame))v->releasing=true;
    }
    PreparedEvent *old=e->timeline;int oldCount=e->timelineCount;
    e->timeline=p->events;e->timelineCount=p->count;e->timelineLength=p->length;
    e->timelineFrame=frame;e->timelineIndex=lo;
    atomic_store(&e->visibleScheduleSignature,p->scheduleSignature);
    p->events=old;p->count=oldCount;
}
static void apply_sound_edit(CREngine *e) {
    TimelineSwap *p=atomic_exchange(&e->pendingSoundEdit,NULL);
    if(!p)return;
    if(p->live) {
        if(e->timelinePlaying && p->loop==e->timelineLoop && !atomic_load(&e->pendingTimeline))
            apply_live_edit(e,p);
    }else if(e->timelinePlaying && !atomic_load(&e->pendingTimeline) &&
       p->length==e->timelineLength && p->loop==e->timelineLoop && p->count==e->timelineCount &&
       atomic_load(&e->visibleScheduleSignature)==p->scheduleSignature) {
        // A sound edit must not insert, remove or retime events. Existing tokens
        // and release events remain aligned; sounding voices retain their audio.
        PreparedEvent *old=e->timeline;
        e->timeline=p->events;p->events=old;
    }
    retire_timeline(e,p);
}
static void timeline_tick(CREngine *e) {
    if(!e->timelinePlaying || e->timelineFrame<0)return;
    if(e->timelineLoop && atomic_load(&e->pendingTimeline)) {
        int64_t bar=(int64_t)llround(CR_RATE*240./e->bpm);
        if(e->timelineFrame>=e->timelineLength || (e->timelineFrame>0 && e->timelineFrame%bar==0)) {
            TimelineSwap *p=atomic_exchange(&e->pendingTimeline,NULL);
            if(p) {
                timeline_notes_off(e);
                PreparedEvent *old=e->timeline;int oldCount=e->timelineCount;
                e->timeline=p->events;e->timelineCount=p->count;e->timelineLength=p->length;
                atomic_store(&e->visibleScheduleSignature,p->scheduleSignature);
                e->timelineFrame=0;e->timelineIndex=0;p->events=old;p->count=oldCount;
                // No malloc/free in the render callback. Producer reclaims replaced plans.
                retire_timeline(e,p);
            }
        }
    }
    if(e->timelineFrame>=e->timelineLength) {
        timeline_notes_off(e);
        if(!e->timelineLoop){e->timelinePlaying=false;atomic_store(&e->visibleTimeline,-1);return;}
        e->timelineFrame=0;e->timelineIndex=0;
    }
    while(e->timelineIndex<e->timelineCount&&e->timeline[e->timelineIndex].event.frame<=e->timelineFrame) {
        PreparedEvent prepared=e->timeline[e->timelineIndex++];
        CRTrackEvent event=prepared.event;
        // Decide exactly once per note-on, per pass. Release always uses the original
        // event token, so a skipped note cannot release another playing voice.
        if(event.release||timeline_chance(e,event.chancePlusOne))track_event(e,event,prepared.audio);
    }
}
static double step_length(const CREngine *e) {
    return CR_RATE * 15. / e->bpm * (1 + (e->step % 2 ? -1 : 1) * e->swing);
}
static bool has_fx(CRMix m) {
    m=effective_mix(m);
    return filter_active(&m) || m.drive || m.crush || m.delay || m.reverb ||
           m.compression || m.chorus.mix>0 || m.flanger.mix>0 || m.phaser.mix>0 || m.shape.mix>0 || eq_active(&m);
}
static void set_rack(CREngine *e,int n,CRMix m) {
    if(n==64) {apply_mix(&e->master,m);return;}
                uint64_t bit=UINT64_C(1)<<n;
                if (has_fx(m)) {
                    apply_mix(&e->strips[n],m); e->wet |= bit;
                } else if (e->wet & bit) {
                    reset_rack(&e->strips[n]); e->wet &= ~bit;
                }
}
static void recall(CREngine *e,int n) {
    CRMix m=e->baseMix[n];
    if(n<64) {e->pads[n].level=e->baseLevel[n]; e->pads[n].pan=e->basePan[n];}
    int length=4*e->patternBeats[e->pattern];
    unsigned mask=(e->playing ? e->automated[e->pattern][n] : 0) | e->holding[n];
    while(mask) {
        int p=__builtin_ctz(mask); mask &= mask-1;
        const float *points=e->points[e->pattern][n][p];
        float v=NAN;
        if(e->holding[n] & (1u<<p)) v=e->heldValue[n][p];
        else for(int k=0;k<length;k++) {
            v=points[(e->step+length-k)%length]; if(isfinite(v)) break;
        }
        if(!isfinite(v)) continue;
        switch(p) {
        case 0:e->pads[n].level=v;break; case 1:e->pads[n].pan=v;break;
        case 2:m.cutoff=v;if(m.dual.enabled){if(m.dual.lowOn)m.dual.lowHz=v;else m.dual.highHz=v;}break;
        case 3:m.resonance=v;if(m.dual.enabled){if(m.dual.lowOn)m.dual.lowRes=v;else m.dual.highRes=v;}break;
        case 4:m.compression=v;break;
        case 5:m.drive=v;break;case 6:m.crush=v;break;case 7:m.delay=v;break;
        case 8:m.reverb=v;break;
        case 13:if(m.highPass || (e->holding[n] & (1u<<p))) m.highPass=v;break;
        case 14:if(m.lowPass || (e->holding[n] & (1u<<p))) m.lowPass=v;break;
        default:m.eq[p-9]=v;
        }
    }
    set_rack(e,n,m);
}
static void recall_all(CREngine *e) {
    for(int n=0;n<=64;n++) {
        unsigned mask=e->holding[n];
        for(int b=0;b<CR_PATTERNS;b++)mask|=e->automated[b][n];
        if(mask)recall(e,n);
    }
}
static void sequence_hit(CREngine *e,int pad) {
    trigger(e,pad,e->pads[pad],e->velocity[pad]);
    e->sequenced[pad]=e->held[pad]!=0;
    int gate=e->duration[e->pattern][pad];
    e->remainingGate[pad]=gate ? gate : ((e->sequenced[pad] || e->pads[pad].loop || e->pads[pad].synth.enabled) ? 1 : 0);
}
static bool play_chance(CREngine *e,unsigned encoded) {
    if(!encoded || encoded>=101) return true;
    if(encoded==1) return false;
    uint32_t x=e->random;
    x^=x<<13;x^=x>>17;x^=x<<5;e->random=x;
    return (uint64_t)x*100/((uint64_t)UINT32_MAX+1)<encoded-1;
}
static void step_on(CREngine *e) {
    memset(e->rollAt,0,sizeof(e->rollAt));
    recall_all(e);
    atomic_store_explicit(&e->visibleStep,e->step,memory_order_relaxed);
    for(int i=0;i<CR_PADS;i++) if(e->remainingGate[i] && --e->remainingGate[i]==0) {
        if(e->sequenced[i]) note_off(e,i);
        for(int j=0;j<VOICES;j++) if(e->voices[j].active && e->voices[j].number==i) e->voices[j].releasing=true;
    }
    for (int i=0;i<CR_PADS;i++) {
        int beats=e->laneBeats[e->pattern][i];
        int local=beats ? e->step%(4*beats) : e->step;
        int spacing=e->spacing[e->pattern][i];
        if(!spacing) spacing=1;
        int index=local/spacing, offset=local%spacing;
        if (!(e->rows[e->pattern][i][index/16] & (1u<<(index%16)))) continue;
        CRStepDetail d=e->details[e->pattern][i][index];
        if(!offset) e->admitted[i]=play_chance(e,d.chancePlusOne);
        if(!e->admitted[i]) continue;
        e->velocity[i]=(d.velocity ? d.velocity : 127)/127.f;
        int repeats=d.repeats>=2 && d.repeats<=4 ? d.repeats : 1;
        for(int r=0;r<repeats;r++) {
            int phase=12*spacing*r/repeats-12*offset;
            if(phase==0) sequence_hit(e,i);
            else if(phase>0 && phase<12) e->rollAt[phase]|=UINT64_C(1)<<i;
        }
    }
    for(e->nextPhase=1;e->nextPhase<12 && !e->rollAt[e->nextPhase];e->nextPhase++) {}
}
static void stop_song(CREngine *e) {
    e->timelinePlaying=false;timeline_notes_off(e);atomic_store(&e->visibleTimeline,-1);
    e->playing=false;
    for(int i=0;i<CR_PADS;i++)note_off(e,i);
    for(int i=0;i<VOICES;i++)e->voices[i].releasing=true;
    memset(e->remainingGate,0,sizeof(e->remainingGate));
    recall_all(e);
    atomic_store(&e->visibleStep,-1);
    atomic_store(&e->visibleSection,-1);
}
static void advance_step(CREngine *e) {
    e->position-=step_length(e);
    if(++e->step>=4*e->patternBeats[e->pattern]) {
        e->step=0;
        if(e->songCount) {
            if(++e->section>=e->songCount) {stop_song(e);return;}
            e->pattern=e->song[e->section];
            atomic_store(&e->visibleSection,e->section);
            memset(e->admitted,0,sizeof(e->admitted));
        }
    }
    step_on(e);
}
static void consume(CREngine *e) {
    unsigned tail=atomic_load_explicit(&e->tail,memory_order_relaxed);
    unsigned head=atomic_load_explicit(&e->head,memory_order_acquire);
    while (tail!=head) {
        Command c=e->queue[tail]; tail=(tail+1)%QUEUE;
        switch(c.kind) {
            case GROUP: {
                uint64_t bit=UINT64_C(1)<<c.index;
                if(!c.bank) {e->activeGroups &= ~bit;e->groups[c.index]=NULL;break;}
                Submix *g=e->allocatedGroups[c.index];e->groups[c.index]=g;
                bool wet=has_fx(c.mix);
                if(c.pad.gate || (g->wet && !wet))reset_rack(&g->rack);
                install_long_echo(&g->rack,c.longEcho);
                g->wet=wet;g->audible=c.b!=0;g->gain=clampf(c.a,0,1);
                if(wet) apply_mix(&g->rack,c.mix);
                e->activeGroups |= bit;break;
            }
            case PERFORM: {
                unsigned bit=1u<<c.bank;
                if(isfinite(c.a)) {e->holding[c.index]|=bit; e->heldValue[c.index][c.bank]=(float)c.a;}
                else e->holding[c.index]&=~bit;
                recall(e,c.index);break;
            }
            case AUTO_LANE: {
                int scene=c.a<0?e->pattern:(int)c.a;
                memcpy(e->points[scene][c.index][c.bank],c.points,sizeof(c.points));
                uint16_t bit=1u<<c.bank; e->automated[scene][c.index] &= ~bit;
                for(int i=0;i<128;i++) if(isfinite(c.points[i])) {e->automated[scene][c.index]|=bit;break;}
                if(scene==e->pattern)recall(e,c.index);
                break;
            }
            case SET_PAD: {
                uint64_t bit=UINT64_C(1)<<c.index;
                uint64_t previous=e->solos;
                if (c.pad.solo) e->solos |= bit; else e->solos &= ~bit;
                if (e->pads[c.index].midiNotePlusOne!=c.pad.midiNotePlusOne || c.pad.isolated!=e->pads[c.index].isolated || c.pad.muted || (!c.pad.isolated && c.pad.level<=0)) note_off(e,c.index);
                if(c.pad.synth.enabled && e->pads[c.index].synth.enabled) {
                    for(int i=0;i<VOICES;i++) {
                        Voice *v=&e->voices[i];
                        if(!v->active || v->number!=c.index || !v->pad.synth.enabled)continue;
                        CRSynth *old=&v->pad.synth, next=c.pad.synth;
                        // Pitch and engine changes take effect on new notes. Continuous tone
                        // controls follow held notes as well as the next trigger.
                        if(old->character!=next.character) {v->ic3=0;v->ic4=0;}
                        old->cutoff=next.cutoff;old->resonance=next.resonance;old->character=next.character;
                        old->characterDrive=next.characterDrive;old->filterMode=next.filterMode;
                        old->oscMix=next.oscMix;old->pulseWidth=next.pulseWidth;old->subLevel=next.subLevel;old->noiseLevel=next.noiseLevel;
                        old->envAmount=next.envAmount;
                        if(old->mode==3 && next.mode==3 && old->wavetableKey==next.wavetableKey)old->morph=next.morph;
                        if(old->mode==2 && next.mode==2){
                            old->ratio=next.ratio;old->index=next.index;
                            if(old->fmDecay!=next.fmDecay){
                                old->fmDecay=next.fmDecay;
                                v->fmStep=fm_tail_step(next.fmDecay);
                                v->fmTail=powf(v->fmStep,(float)v->age);
                            }
                        }
                        if(old->mode==1 && next.mode==1){float sum=0;for(int k=0;k<8;k++){old->harmonics[k]=next.harmonics[k];sum+=fabsf(next.harmonics[k]);}v->oscNorm=1/fmaxf(1,sum);}
                        old->oscMixC=next.oscMixC;old->keyTrack=next.keyTrack;
                        old->lfoRate=next.lfoRate;old->lfoAmount=next.lfoAmount;old->lfoTarget=next.lfoTarget;old->lfoShape=next.lfoShape;
                        old->wheelTarget=next.wheelTarget;old->wheelAmount=next.wheelAmount;
                        old->waveC=next.waveC;old->oscTuneC=next.oscTuneC;
                        v->oscCRate=exp2(clampf(next.oscTuneC,-24,24)/12.);
                        synth_filter_coeff(v,*old,old->cutoff*exp2f(clampf(old->envAmount,-4,4)*v->filterEnv));
                    }
                }
                e->pads[c.index]=c.pad; e->baseLevel[c.index]=c.pad.level; e->basePan[c.index]=c.pad.pan;
                if(e->automated[e->pattern][c.index] || e->holding[c.index]) recall(e,c.index);
                if (previous!=e->solos)
                    for (int n=0;n<CR_PADS;n++) if (e->held[n] && !audible(e,n)) note_off(e,n);
                break;
            }
            case PAD_FX: {
                install_long_echo(&e->strips[c.index],c.longEcho);
                e->baseMix[c.index]=c.mix; recall(e,c.index);
                break;
            }
            case DETAILS:
                memcpy(e->details[c.bank][c.index],c.details,sizeof(c.details));break;
            case LANE:
                memcpy(e->rows[c.bank][c.index],c.pages,sizeof(c.pages));
                e->laneBeats[c.bank][c.index]=(int)c.a;
                e->spacing[c.bank][c.index]=(int)c.b;e->duration[c.bank][c.index]=(int)c.points[0];
                break;
            case PATTERN_LENGTH:
                e->patternBeats[c.bank]=(int)c.a;
                if (c.bank==e->pattern) e->step %= 4*e->patternBeats[c.bank];
                break;
            case ROW: e->rows[c.bank][c.index][0]=(uint16_t)c.a; break;
            case RESET_METER: meter_reset(&e->limiter);break;
            case LIMITER: {
                MasterLimiter *m=&e->limiter;
                int factor=(int)c.points[1],hop=factor?(int)c.points[2]:128;
                if(m->factor!=factor||m->guardHop!=hop){guard_reset(m,factor,hop);meter_reset(m);m->gain=1;m->gainR=1;m->holdLeft[0]=m->holdLeft[1]=0;}
                else if(m->enabled!=(bool)c.bank){meter_reset(m);m->gain=1;m->gainR=1;m->holdLeft[0]=m->holdLeft[1]=0;}
                m->enabled=c.bank;m->drive=powf(10,clampf(c.a,-12,24)/20);
                m->ceiling=powf(10,clampf(c.b,-12,0)/20);
                m->release=expf(-1000/(CR_RATE*clampf(c.points[0],10,2000)));
                m->style=(int)c.points[3];m->holdSamples=(int)(clampf(c.points[4],0,200)*CR_RATE/1000);
                m->link=c.points[7]?clampf(c.points[5],0,1):1;
                bool dc=c.points[6]>0;
                if(dc!=m->dc){memset(m->dcPrev,0,sizeof(m->dcPrev));memset(m->dcState,0,sizeof(m->dcState));}
                m->dc=dc;
                break;
            }
            case LIMITER_MONITOR:e->limiter.monitorMode=c.index;break;
            case OUTPUT_LEVEL:e->outputLevel=(float)c.a;break;
            case MIX: install_long_echo(&e->master,c.longEcho);e->baseMix[64]=c.mix; recall(e,64); break;
            case CLOCK: {
                if(e->pattern!=c.index) {memset(e->admitted,0,sizeof(e->admitted));e->nextPhase=12;}
                double phase=e->position/step_length(e);
                e->bpm=clampf(c.a,40,240); e->swing=clampf(c.b,0,.5); e->pattern=c.index; e->step %= 4*e->patternBeats[e->pattern];
                e->position=phase*step_length(e); recall_all(e); break;
            }
            case ARRANGE:
                if(!e->playing) {
                    e->songCount=c.index;
                    for(int i=0;i<c.index;i++)e->song[i]=(int)c.points[i];
                    e->section=0;atomic_store(&e->visibleSection,-1);
                }
                break;
            case TIMELINE_PLAY:
                stop_song(e);
                if(e->timelineLength>0){
                    // The queued CLOCK command has been consumed. Start one bar
                    // before the first event on the same sample clock.
                    e->timelinePlaying=true;e->timelineIndex=0;
                    e->timelineFrame=-llround(c.index*60.*CR_RATE/e->bpm);
                    e->countInLevel=(int)c.b;e->clickAge=CR_RATE;
                    e->timelineRandom=(uint32_t)c.a;
                    if(!e->timelineRandom)e->timelineRandom=0x51f15e5du;
                    publish_song_frame(e);
                }
                break;
            case TRACK_HIT:track_event(e,c.track,c.preparedAudio);cr_discard_audio(c.preparedAudio);break;
            case TRACK_RELEASE:track_event(e,c.track,NULL);break;
            case TRANSPORT:
                if(e->timelinePlaying){e->timelinePlaying=false;timeline_notes_off(e);atomic_store(&e->visibleTimeline,-1);}
                e->random=0x51f15e5du;memset(e->admitted,0,sizeof(e->admitted));
                memset(e->remainingGate,0,sizeof(e->remainingGate));
                e->playing=c.a!=0; e->step=0; e->position=0;
                if (e->playing) {
                    e->section=0;
                    if(e->songCount)e->pattern=e->song[0];
                    atomic_store(&e->visibleSection,e->songCount?0:-1);
                    step_on(e);
                } else stop_song(e);
                break;
            case KEYBOARD: {
                CRPad p=e->pads[c.index];
                if(p.synth.enabled) {
                    if(c.b>0){p.synth.note=(int)c.a;trigger(e,c.index,p,(float)c.b/127);}
                    else for(int i=0;i<VOICES;i++) {
                        Voice *v=&e->voices[i];
                        if(v->active && v->number==c.index && v->pad.synth.enabled && v->pad.synth.note==(int)c.a)v->releasing=true;
                    }
                    break;
                }
                if (!c.b || (audible(e,c.index) && (p.isolated || p.level>0)))
                    emit(e,c.index,(c.b ? 0x90 : 0x80)|c.bank,(int)c.a,c.b ? (int)clampf(roundf(c.b*(p.isolated?1:p.level)),1,127):0);
                break;
            }
            case HIT: e->remainingGate[c.index]=0;trigger(e,c.index,e->pads[c.index],c.a); break;
            case AUDITION: trigger_prepared(e,-1,c.pad,1,c.preparedAudio);cr_discard_audio(c.preparedAudio);break;
            case STOP_AUDITION:
                for (int i=0;i<VOICES;i++)
                    if (e->voices[i].number<0) e->voices[i].releasing=true;
                break;
            case RELEASE:
                if (!e->sequenced[c.index]) note_off(e,c.index);
                for (int i=0;i<VOICES;i++)
                    if (e->voices[i].number==c.index && e->voices[i].pad.gate) e->voices[i].releasing=true;
                break;
        }
    }
    atomic_store_explicit(&e->tail,tail,memory_order_release);
    if(atomic_exchange(&e->timelineStop,false))stop_song(e);
}
static float room(RackDSP *e,int ch,float input) {
    static const int lengths[4]={1116,1188,1277,1356};
    static const int diffLengths[2]={556,441};
    bool advanced=e->mix.room.enabled;
    if(advanced) {
        e->roomHighPass[ch]+=e->roomLowCut*(input-e->roomHighPass[ch]);
        input-=e->roomHighPass[ch];
        e->predelay[ch][e->prePos]=input;
        input=e->predelay[ch][(e->prePos+PREDELAY-e->preFrames)%PREDELAY];
    }
    float sum=0;
    for (int j=0;j<4;j++) {
        int *pos=&e->combPos[ch][j]; float *cell=&e->comb[ch][j][*pos];
        float tap=*cell;
        e->dampingState[ch][j]+=e->roomDamping*(tap-e->dampingState[ch][j]);
        *cell=input+(advanced ? e->dampingState[ch][j]*e->roomFeedback[ch][j] : tap*.76f); sum+=tap*.25f;
        if (++*pos>=(advanced ? e->roomLength[ch][j] : lengths[j]+ch*23)) *pos=0;
    }
    for (int j=0;j<2;j++) {
        int *pos=&e->diffPos[ch][j]; float *cell=&e->diffuser[ch][j][*pos];
        float tap=*cell; *cell=sum+tap*.5f; sum=tap-sum*.5f;
        if (++*pos>=diffLengths[j]+ch*17) *pos=0;
    }
    return sum;
}
void cr_room_envelope(float *bins,int count) {
    if(!bins || count<=0) return;
    memset(bins,0,(size_t)count*sizeof(float));
    RackDSP *rack=calloc(1,sizeof(*rack));
    if(!rack) return;
    for(int i=0;i<CR_RATE;i++) {
        int k=(int)((int64_t)i*count/CR_RATE);
        float a=room(rack,0,i==0), b=room(rack,1,i==0);
        bins[k]=fmaxf(bins[k],.65f*fmaxf(fabsf(a),fabsf(b)));
    }
    free(rack);
}
// Overlap-add uses the same grain positions in both channels, including reverse playback.
static double source_position(const Voice *v,double offset) {
    double last=v->pad.end-v->pad.start-1;
    offset=fmin(last,fmax(0,offset));
    return v->pad.reverse ? v->pad.end-1-offset : v->pad.start+offset;
}
static float interp(const float *src,int end,double position,int ch) {
    int i=(int)position, j=i+1<end?i+1:i;
    return src[2*i+ch]+(float)(position-i)*(src[2*j+ch]-src[2*i+ch]);
}
static void next_grain(Voice *v,const float *src) {
    int length=v->pad.end-v->pad.start;
    v->previousGrain=v->grain+v->hop*v->pitch;
    // Anchor to absolute output time so alignment adjustments never accumulate tempo drift.
    int last=(int)fmax(0,length-1-(2*v->hop-1)*v->pitch);
    int target=(int)fmin(last,(double)v->age*length/v->outputFrames);
    int lo=target>96?target-96:0, hi=target+96<last?target+96:last;
    double best=-2;
    v->grain=target;
    // Compare a short stereo window; bounded work and no allocation on the render thread.
    for (int candidate=lo;candidate<=hi;candidate+=3) {
        double dot=0, power=0;
        for (int k=0;k<24;k++) {
            double delta=(k*v->hop/24)*v->pitch;
            int a=2*(int)source_position(v,v->previousGrain+delta);
            int b=2*(int)source_position(v,candidate+delta);
            dot+=src[a]*src[b]+src[a+1]*src[b+1];
            power+=src[b]*src[b]+src[b+1]*src[b+1];
        }
        double score=dot/sqrt(power+1e-12)-1e-6*abs(candidate-target);
        if (score>best) { best=score; v->grain=candidate; }
    }
    v->phase=0;
}
int cr_prepare_block(CREngine *e,int limit) {
    e->eventCount=0; e->offset=0; consume(e); e->prepared=true;
    // A new plan can change the number of frames left in this block.
    apply_sound_edit(e);
    if(e->timelinePlaying) {
        // Split exactly at the downbeat for AU hosts and level changes.
        if(e->timelineFrame<0)return -e->timelineFrame<limit ? (int)-e->timelineFrame:limit;
        int64_t remaining=e->timelineLength-e->timelineFrame;
        if(e->timelineLoop && atomic_load(&e->pendingTimeline)) {
            int64_t bar=(int64_t)llround(CR_RATE*240./e->bpm);
            int64_t next=bar-e->timelineFrame%bar;
            if(next>0 && next<remaining)remaining=next;
        }
        if(remaining>0&&remaining<limit)return (int)remaining;
        return limit;
    }
    if(!e->playing) return limit;
    if(e->position>=step_length(e)) {
        advance_step(e);
        if(!e->playing)return limit;
    }
    int remaining=(int)ceil(step_length(e)-e->position);
    return remaining<limit ? remaining : limit;
}
void cr_begin_block(CREngine *e,float *left,float *right,int frames) {
    bool monitor=atomic_load_explicit(&e->monitorPeaks,memory_order_relaxed);
    if (monitor && !e->collectingPeaks) {
        e->peakFrames=0;
        memset(e->pendingPeaks,0,sizeof(e->pendingPeaks));
        for(int i=0;i<129;i++) atomic_store_explicit(&e->publishedPeaks[i],0,memory_order_relaxed);
    }
    e->collectingPeaks=monitor;
    scope_begin(&e->scope);
    e->active=0;
    for (int n=0;n<CR_PADS;n++) {
        memset(e->bus[n][0],0,sizeof(float)*frames);
        memset(e->bus[n][1],0,sizeof(float)*frames);
    }
    if(!e->prepared) {e->eventCount=0;e->offset=0;consume(e);apply_sound_edit(e);}
    e->prepared=false;
    for(uint64_t mask=e->activeGroups;mask;mask &= mask-1) {
        Submix *g=e->groups[__builtin_ctzll(mask)];
        memset(g->channels[0],0,frames*sizeof(float));memset(g->channels[1],0,frames*sizeof(float));
    }
    double stepFrames=CR_RATE*15./e->bpm;
    double barFrame=(e->step+(e->step%2?e->swing:0))*stepFrames+e->position;
    // Host clocks store unsigned positions. Show an advancing 0...4 beat
    // preroll, followed by the actual song position from the first downbeat.
    int64_t hostFrame=e->timelineFrame;
    if(hostFrame<0)hostFrame+=llround(16*stepFrames);
    e->blockStart=e->timelinePlaying?(int)(hostFrame>0 ? hostFrame%INT32_MAX:0):
        e->playing?(int)fmod(barFrame,stepFrames*4*e->patternBeats[e->pattern]):0;
    int auditionFrame=-1;
    const int clickLevel=atomic_load_explicit(&e->clickLevel,memory_order_relaxed);
    e->clickFrames=(clickLevel || (e->timelineFrame<0 && e->countInLevel)) &&
                   e->timelinePlaying && frames<=CR_BLOCK ? frames : 0;
    const double beatFrames=4*stepFrames;
    int64_t beat=e->clickFrames ? llround(e->timelineFrame/beatFrames):0;
    int64_t nextBeat=llround(beat*beatFrames);
    if(nextBeat<e->timelineFrame)nextBeat=llround((++beat)*beatFrames);
    if(!e->clickFrames)e->clickAge=CR_RATE;
    for (int f=0;f<frames;f++) {
        e->offset=f;
        timeline_tick(e);
        if(e->clickFrames){
            // Read the actual frame after loop/launch handling. Rounding absolute
            // beat offsets, rather than summing intervals, prevents tempo drift.
            if(e->timelineFrame==0){beat=0;nextBeat=0;}
            if(e->timelinePlaying && e->timelineFrame==nextBeat){
                e->clickAccent=(beat%4)==0;
                e->clickAge=e->limiter.factor ? -4*e->limiter.guardHop : 0;
                nextBeat=llround((++beat)*beatFrames);
            }
            float tick=0;
            if(e->timelinePlaying && e->clickAge<882){
                int age=e->clickAge++;
                if(age>=0){
                    float env=1.f-age/882.f;
                    double pitch=e->clickAccent ? 1760.:1175.;
                    float gain=e->clickAccent ? .28f:.17f;
                    int level=e->timelineFrame<0 ? e->countInLevel:clickLevel;
                    tick=osc_sine(e,pitch*age/CR_RATE)*env*env*env*gain*(level*.001f);
                }
            }
            e->clickBlock[f]=tick;
        }
        if (e->playing && e->position>=step_length(e)) {
            advance_step(e);
        }
        if(e->playing && e->nextPhase<12 && e->position*12>=e->nextPhase*step_length(e)) {
            for(uint64_t mask=e->rollAt[e->nextPhase];mask;mask &= mask-1) sequence_hit(e,__builtin_ctzll(mask));
            do {e->nextPhase++;} while(e->nextPhase<12 && !e->rollAt[e->nextPhase]);
        }
        float pair[2]={0,0};
        for (int i=0;i<VOICES;i++) {
            Voice *v=&e->voices[i]; if (!v->active) continue;
            if(v->pad.synth.enabled) {
                float x=synth_sample(e,v);
                if(v->number>=0) {
                    e->bus[v->number][0][f]+=x*v->left;e->bus[v->number][1][f]+=x*v->right;
                    e->active|=UINT64_C(1)<<v->number;
                }
                continue;
            }
            const float *src=e->clips[v->pad.clip].data;
            double position=v->cursor, previous=position;
            float blend=1;
            double remaining;
            if (v->preparedAudio) {
                remaining=v->preparedAudio->frames-v->age;
                double sourceOffset=(double)v->age*(v->pad.end-v->pad.start)/v->preparedAudio->frames;
                position=source_position(v,sourceOffset);
            } else if (v->hop) {
                if (v->phase==v->hop) next_grain(v,src);
                double delta=v->phase*v->pitch;
                position=source_position(v,v->grain+delta);
                if (v->age>=v->hop) {
                    previous=source_position(v,v->previousGrain+delta);
                    blend=(float)v->phase/v->hop;
                }
                remaining=v->outputFrames-v->age;
                v->phase++;
            } else {
                remaining=(v->rate>0?v->pad.end-v->cursor:v->cursor-v->pad.start+1)/fabs(v->rate);
            }
            float edge=fminf(1,fminf((v->age+1)/32.f,(float)remaining/32.f));
            for (int ch=0;ch<2;ch++) {
                float sample=v->preparedAudio ? v->preparedAudio->data[2*(size_t)v->age+ch] : interp(src,v->pad.end,position,ch);
                if (blend<1) {
                    float old=interp(src,v->pad.end,previous,ch);
                    sample=old+(sample-old)*blend;
                }
                float value=sample*edge*v->envelope*(ch?v->right:v->left);
                if (v->number<0) pair[ch]+=value;
                else {
                    e->bus[v->number][ch][f]+=value;
                    e->active |= UINT64_C(1)<<v->number;
                }
            }
            v->cursor+=v->rate; v->age++;
            if (v->releasing) v->envelope*=.96f;
            bool finished=v->preparedAudio ? v->age>=v->preparedAudio->frames : v->hop ? v->age>=v->outputFrames : (v->cursor<v->pad.start || v->cursor>=v->pad.end);
            if (finished && v->pad.loop && !v->releasing) {
                v->cursor=v->pad.reverse ? v->pad.end-1 : v->pad.start;
                v->age=0; v->phase=0; v->grain=0; v->previousGrain=0;
            } else if (finished || v->envelope<.0001f) {
                v->active=false;cr_discard_audio(v->preparedAudio);v->preparedAudio=NULL;
            }
            if (f==frames-1 && v->number<0 && v->active && !v->releasing) auditionFrame=(int)position;
        }
        left[f]=pair[0]; right[f]=pair[1];
        if (e->playing) e->position++;
        if(e->timelinePlaying)e->timelineFrame++;
    }
    if(e->timelinePlaying)publish_song_frame(e);
    atomic_store_explicit(&e->auditionFrame,auditionFrame,memory_order_relaxed);
    if (e->playing) atomic_store_explicit(&e->nearest,(e->step+(e->position>=step_length(e)/2))%(4*e->patternBeats[e->pattern]),memory_order_relaxed);
}
static float multiband_sat(RackDSP *e,int ch,float input) {
    double low=filter_process(&e->satCross[0],e->satCrossState[0],ch,input);
    double high=filter_process(&e->satCross[1],e->satCrossState[1],ch,input);
    // All three outputs share the phase of both crossover sums.
    float band[3]={
        (float)(filter_process(&e->satCross[2],e->satCrossState[2],ch,low)+filter_process(&e->satCross[3],e->satCrossState[3],ch,low)),
        (float)filter_process(&e->satCross[2],e->satCrossState[4],ch,high),
        (float)filter_process(&e->satCross[3],e->satCrossState[5],ch,high)
    };
    float dry=0,wet=0;
    for(int i=0;i<3;i++){
        CRSatBand b=e->mix.saturation.bands[i];
        float x=band[i],y=saturation_shape(b.model,x*e->bandGain[i]);
        float dc=y-e->bandPrevious[i][ch]+.999f*e->bandDC[i][ch];
        e->bandPrevious[i][ch]=y;e->bandDC[i][ch]=dc;
        e->bandLow[i][ch]+=.1328f*(dc-e->bandLow[i][ch]);
        float tone=clampf(b.tone,-1,1)*.5f;
        y=(e->bandLow[i][ch]*(1-tone)+(dc-e->bandLow[i][ch])*(1+tone))*e->bandTrim[i];
        dry+=x;wet+=x+(y-x)*clampf(b.mix,0,1);
    }
    return dry+(wet-dry)*clampf(e->mix.drive,0,1);
}
// Decode a complete permutation; malformed data must never skip or repeat DSP.
static void rack_order(uint64_t packed,int order[11]) {
    static const int legacy[11]={0,1,2,3,4,5,6,8,9,10,11};
    memcpy(order,legacy,sizeof(legacy));
    if(!packed || packed>>44)return;
    unsigned seen=0;
    int next[11];
    for(int i=0;i<11;i++) {
        int stage=(int)((packed>>(4*i))&15)-1;
        if(stage<0 || stage>11 || stage==7 || (seen&(1u<<stage)))return;
        seen|=1u<<stage;next[i]=stage;
    }
    memcpy(order,next,sizeof(next));
}
static void process_rack(RackDSP *e,double bpm,double beatStart,float *left,float *right,int frames,bool master,ScopeTap *scope) {
    int order[11];rack_order(e->mix.effectOrder,order);
    int echoFrames=(int)(CR_RATE*30./bpm);
    int echoSize=e->longEcho?LONG_ECHO:ECHO;
    float *echo[2]={e->longEcho?e->longEcho:e->echo[0],
                    e->longEcho?e->longEcho+LONG_ECHO:e->echo[1]};
    float levels=powf(2,15-11*e->mix.crush);
    float threshold=powf(10,(-6-24*e->mix.compression)/20.f);
    for (int f=0;f<frames;f++) {
        double shapePhase=NAN,shapeStep=0;
        if(e->mix.shape.mix>0 || scope) {
            double beats=clampf(e->mix.shape.beats,.0625f,16);
            double phase=beatStart>=0?(beatStart+f*bpm/(60.*CR_RATE))/beats:e->shapePhase;
            shapePhase=phase+e->mix.shape.phase;
            shapeStep=bpm/(60.*CR_RATE*beats);
            if(e->mix.shape.mix>0) {
                float target=shape_gain(e->mix.shape,shapePhase);
                e->shapeGain+=.045f*(target-e->shapeGain);
                e->shapePhase+=shapeStep;
                if(e->shapePhase>=1)e->shapePhase-=1;
            }else if(beatStart<0){shapePhase=NAN;shapeStep=0;}
        }
        float pair[2]={left[f],right[f]};
        bool capture=e->phase<=0;
        if(capture) e->phase+=1;
        e->phase-=clampf(e->mix.crusher.rate,200,CR_RATE)/CR_RATE;
        int read=(e->echoPos+echoSize-echoFrames)%echoSize;
        for(int slot=0;slot<11;slot++) {
            int stage=order[slot];
            // Scope taps follow the effect identity, not its position in the rack.
            if(scope) {
                if(stage==11)scope_sample_phase(scope+22,pair[0],pair[1],shapePhase,shapeStep);
                else scope_sample(scope+2*stage,pair[0],pair[1]);
            }
            switch(stage) {
            case 0: {
                float peak=fmaxf(fabsf(pair[0]),fabsf(pair[1]));
                bool compressor=e->mix.compressor.enabled;
                e->detector+=(peak-e->detector)*(peak>e->detector ? (compressor ? e->attack : .005f) : (compressor ? e->release : .00035f));
                float gain=1;
                if(e->mix.compression>0) {
                    if(compressor) {
                        float db=20*log10f(fmaxf(1e-10f,e->detector));
                        float wet=powf(10,compression_db(e->mix.compressor,db)/20)*e->makeup;
                        gain=1+clampf(e->mix.compression,0,1)*(wet-1);
                    } else if(e->detector>threshold) gain=powf(threshold/e->detector,.75f*e->mix.compression);
                }
                pair[0]*=gain;pair[1]*=gain;
                break;
            }
            case 1:
                if(e->mix.drive>0)for(int ch=0;ch<2;ch++) {
                    float x=pair[ch];
                    if(e->mix.saturation.enabled && e->mix.saturation.multiband)x=multiband_sat(e,ch,x);
                    else if(e->mix.saturation.enabled) {
                        float shaped=saturation_shape(e->mix.saturation.model,x*e->satGain);
                        float dc=shaped-e->satPrevious[ch]+.999f*e->satDC[ch];
                        e->satPrevious[ch]=shaped;e->satDC[ch]=dc;
                        e->satLow[ch]+=.1328f*(dc-e->satLow[ch]);
                        float tone=clampf(e->mix.saturation.tone,-1,1)*.5f;
                        float y=(e->satLow[ch]*(1-tone)+(dc-e->satLow[ch])*(1+tone))*e->satTrim;
                        x+=(y-x)*clampf(e->mix.drive,0,1);
                    } else x+=(tanhf(x*e->driveGain)*e->driveNorm-x)*e->mix.drive;
                    pair[ch]=x;
                }
                break;
            case 2:
                if(e->mix.crush>0)for(int ch=0;ch<2;ch++) {
                    float x=pair[ch];
                    if(e->mix.crusher.enabled) {
                        if(capture) e->held[ch]=roundf(clampf(x*e->crushDrive,-1,1)*e->crushLevels)/e->crushLevels;
                        e->crushState[ch]+=e->crushFilter*(e->held[ch]-e->crushState[ch]);
                        x+=(e->crushState[ch]-x)*clampf(e->mix.crush,0,1);
                    } else x=roundf(x*levels)/levels;
                    pair[ch]=x;
                }
                break;
            case 3:
                for(int ch=0;ch<2;ch++) {
                    float x=pair[ch];
                    if(e->mix.dual.enabled && (e->mix.dual.highOn || e->mix.dual.lowOn)) {
                        if(e->mix.dual.model && e->dualDrive>0) {
                            float z=x*e->dualDrive;
                            x=e->mix.dual.model==1 ? (tanhf(z+.12f)-tanhf(.12f))/e->dualDrive :
                                e->mix.dual.model==2 ? atanf(z)/e->dualDrive : tanhf(z)/e->dualDrive;
                        }
                        x=(float)filter_process(&e->filter,e->filterState,ch,x);
                        x=(float)filter_process(&e->filterLow,e->filterLowState,ch,x);
                    } else x=(float)filter_process(&e->filter,e->filterState,ch,x);
                    pair[ch]=x;
                }
                break;
            case 4:
                for(int ch=0;ch<2;ch++)pair[ch]=eq_process(&e->eq,ch,pair[ch]);
                break;
            case 5:
                if(e->mix.echo.enabled) {
                    CRDelay d=e->mix.echo;
                    if(e->mix.delay>0 && !(e->mix.bypassMask&CR_BYPASS_DELAY)) {
                        float wet[2],dry[2]={pair[0],pair[1]};
                        double frames=d.sync ? CR_RATE*60./bpm*clampf(d.beats,.125f,8.f) : CR_RATE*clampf(d.timeMS,1,12000)/1000.;
                        for(int ch=0;ch<2;ch++) {
                            double target=fmax(1,fmin(echoSize-2,frames+(ch&&!d.pingPong?CR_RATE*clampf(d.spreadMS,0,40)/1000.:0)));
                            if(e->echoTime[ch]<=0)e->echoTime[ch]=target;
                            e->echoTime[ch]+=.001*(target-e->echoTime[ch]);
                            int delay=(int)e->echoTime[ch];double frac=e->echoTime[ch]-delay;
                            int a=(e->echoPos+echoSize-delay)%echoSize,b=(a+echoSize-1)%echoSize;
                            float newer=delay<=e->echoValid?echo[ch][a]:0;
                            float older=delay+1<=e->echoValid?echo[ch][b]:0;
                            float tap=(float)(newer*(1-frac)+older*frac);
                            e->echoHP[ch]+=e->echoLC*(tap-e->echoHP[ch]);
                            e->echoLP[ch]+=e->echoHC*(tap-e->echoHP[ch]-e->echoLP[ch]);
                            wet[ch]=e->echoLP[ch];
                        }
                        float feedback=clampf(d.feedback,0,.95f),mix=clampf(e->mix.delay,0,1);
                        for(int ch=0;ch<2;ch++){
                            float input=d.pingPong?(ch==0?(dry[0]+dry[1])*.5f:0):dry[ch];
                            float f=wet[d.pingPong?1-ch:ch]*feedback;
                            if(d.drive>0)f=tanhf(f*e->echoDrive)/e->echoDrive;
                            echo[ch][e->echoPos]=clampf(input+f,-4,4);
                            pair[ch]=dry[ch]*(1-mix)+wet[ch]*mix;
                        }
                    } else for(int ch=0;ch<2;ch++){echo[ch][e->echoPos]=0;e->echoHP[ch]=0;e->echoLP[ch]=0;}
                } else {
                    for(int ch=0;ch<2;ch++){
                        float x=pair[ch],wet=echoFrames<=e->echoValid?echo[ch][read]:0;
                        echo[ch][e->echoPos]=x*e->mix.delay+wet*.38f;
                        pair[ch]=(e->mix.bypassMask&CR_BYPASS_DELAY)?x:x+wet;
                    }
                }
                break;
            case 6: {
                float reverberated[2];
                for(int ch=0;ch<2;ch++)reverberated[ch]=room(e,ch,e->mix.room.enabled ? pair[ch] : pair[ch]*e->mix.reverb)*.65f;
                for(int ch=0;ch<2;ch++) {
                    float x=pair[ch];
                    if(e->mix.room.enabled) {
                        float mid=(reverberated[0]+reverberated[1])*.5f;
                        float wet=mid+(reverberated[ch]-mid)*clampf(e->mix.room.width,0,1);
                        x+=(wet-x)*clampf(e->mix.reverb,0,1);
                    } else if(!(e->mix.bypassMask&CR_BYPASS_ROOM))x+=reverberated[ch];
                    pair[ch]=x;
                }
                break;
            }
            case 8:
                for(int ch=0;ch<2;ch++)pair[ch]=mod_sample(&e->chorus,e->mix.chorus,ch,pair[ch],false);
                break;
            case 9:
                for(int ch=0;ch<2;ch++)pair[ch]=mod_sample(&e->flanger,e->mix.flanger,ch,pair[ch],true);
                break;
            case 10:
                for(int ch=0;ch<2;ch++)pair[ch]=phaser_sample(&e->phaser,e->mix.phaser,ch,pair[ch]);
                break;
            case 11:
                if(e->mix.shape.mix>0){pair[0]*=e->shapeGain;pair[1]*=e->shapeGain;}
                break;
            }
            if(scope) {
                if(stage==11)scope_sample_phase(scope+23,pair[0],pair[1],shapePhase,shapeStep);
                else scope_sample(scope+2*stage+1,pair[0],pair[1]);
            }
        }
        left[f]=master?clampf(pair[0],-1,1):pair[0];
        right[f]=master?clampf(pair[1],-1,1):pair[1];
        mod_advance(&e->chorus,e->mix.chorus);
        mod_advance(&e->flanger,e->mix.flanger);
        phaser_advance(&e->phaser,e->mix.phaser);
        e->echoPos=(e->echoPos+1)%echoSize;
        if(e->echoValid<echoSize-1)e->echoValid++;
        e->prePos=(e->prePos+1)%PREDELAY;
    }
}
float *cr_pad_buffer(CREngine *e,int n,int ch) { return e->bus[n][ch]; }
bool cr_pad_isolated(const CREngine *e,int pad) { return pad>=0 && pad<64 && e->pads[pad].isolated; }
bool cr_shared_instrument_audible(const CREngine *e) {
    for (int n=0;n<CR_PADS;n++)
        if (e->pads[n].midiNotePlusOne && !e->pads[n].isolated && audible(e,n) && e->pads[n].level>0) return true;
    return false;
}
uint64_t cr_active_buses(const CREngine *e) {
    int n=atomic_load(&e->scope.active);
    return e->active | e->wet | (n>=0 && n<64 ? UINT64_C(1)<<n : 0);
}
void cr_strip_fx(CREngine *e,int n,int frames) {
    ScopeTap *scope=atomic_load(&e->scope.active)==n ? e->scope.taps : NULL;
    if ((e->wet>>n)&1) process_rack(&e->strips[n],e->bpm,(e->playing||e->timelinePlaying)?e->blockStart*e->bpm/(60.*CR_RATE):-1,e->bus[n][0],e->bus[n][1],frames,false,scope);
    else if(scope) scope_dry(scope,e->bus[n][0],e->bus[n][1],frames);
}
void cr_sum_strip(CREngine *e,int n,float *left,float *right,int frames) {
    if (!audible(e,n)) return;
    int slot=e->pads[n].busPlusOne-1;
    if(slot>=0) {
        if(slot>=64 || !e->groups[slot]) return;
        left=e->groups[slot]->channels[0];right=e->groups[slot]->channels[1];
    }
    float gain=e->pads[n].level;
    float l=gain*sqrtf(1-clampf(e->pads[n].pan,0,1)), r=gain*sqrtf(1+clampf(e->pads[n].pan,-1,0));
    collect_peak(e,n,e->bus[n][0],e->bus[n][1],l,r,frames);
    for (int f=0;f<frames;f++) {
        left[f]+=e->bus[n][0][f]*l;
        right[f]+=e->bus[n][1][f]*r;
    }
}
void cr_sum_groups(CREngine *e,float *left,float *right,int frames) {
    for(uint64_t mask=e->activeGroups;mask;mask &= mask-1) {
        Submix *g=e->groups[__builtin_ctzll(mask)];
        float *l=g->channels[0],*r=g->channels[1];
        ScopeTap *scope=atomic_load(&e->scope.active)==65+__builtin_ctzll(mask) ? e->scope.taps : NULL;
        if(g->wet) process_rack(&g->rack,e->bpm,(e->playing||e->timelinePlaying)?e->blockStart*e->bpm/(60.*CR_RATE):-1,l,r,frames,false,scope);
        else if(scope) scope_dry(scope,l,r,frames);
        if(!g->audible) continue;
        collect_peak(e,65+__builtin_ctzll(mask),l,r,g->gain,g->gain,frames);
        for(int i=0;i<frames;i++) {left[i]+=l[i]*g->gain;right[i]+=r[i]*g->gain;}
    }
}
static void render_blocks(CREngine *e,float *left,float *right,int frames,bool master) {
    // Preserve sample offsets in the standalone MIDI-event interface for large requests.
    CRMidiEvent collected[1024];
    int total=0, firstPosition=0;
    for (int offset=0;offset<frames;) {
        int count=frames-offset<CR_BLOCK?frames-offset:CR_BLOCK;
        count=cr_prepare_block(e,count);
        cr_begin_block(e,left+offset,right+offset,count);
        if (offset==0) firstPosition=e->blockStart;
        for (uint64_t mask=cr_active_buses(e);mask;mask &= mask-1) {
            int pad=__builtin_ctzll(mask);
            cr_strip_fx(e,pad,count);
            cr_sum_strip(e,pad,left+offset,right+offset,count);
        }
        cr_sum_groups(e,left+offset,right+offset,count);
        if(master) {cr_process_master(e,left+offset,right+offset,count);cr_scale_output(e,left+offset,right+offset,count);}
        for (int i=0;i<e->eventCount && total<1024;i++) {
                collected[total]=e->events[i]; collected[total++].offset+=offset;
            }
        offset+=count;
    }
    { e->blockStart=firstPosition; memcpy(e->events,collected,total*sizeof(*collected)); e->eventCount=total; }
}
void cr_render_sources(CREngine *e,float *left,float *right,int frames) { render_blocks(e,left,right,frames,false); }
void cr_process_master(CREngine *e,float *left,float *right,int frames) {
    process_rack(&e->master,e->bpm,(e->playing||e->timelinePlaying)?e->blockStart*e->bpm/(60.*CR_RATE):-1,left,right,frames,!e->limiter.enabled && !e->limiter.factor,atomic_load(&e->scope.active)==64 ? e->scope.taps : NULL);
}
void cr_render(CREngine *e,float *left,float *right,int frames) {
    render_blocks(e,left,right,frames,true);
}
