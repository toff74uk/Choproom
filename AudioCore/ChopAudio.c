#include "ChopAudio.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

enum { VOICES = 32, QUEUE = 4096, ECHO = 44100, COMB = 2000, DIFF = 600 };
typedef struct { float *data; int frames; bool owned; } Clip;
typedef struct {
    CRPad pad; double cursor, rate; float left, right, envelope;
    int number, age; bool active, releasing;
} Voice;
typedef enum { SET_PAD, ROW, MIX, CLOCK, TRANSPORT, HIT, RELEASE, AUDITION } Kind;
typedef struct {
    Kind kind; int index, bank; double a, b; CRPad pad; CRMix mix;
} Command;
struct CREngine {
    Clip clips[CR_CLIPS];
    CRPad pads[CR_PADS];
    uint16_t rows[CR_PATTERNS][CR_PADS];
    Voice voices[VOICES]; unsigned nextVoice;
    Command queue[QUEUE]; atomic_uint head, tail;
    atomic_int visibleStep, nearest;
    CRMix mix;
    CRMidiEvent events[1024];
    int eventCount, offset, held[CR_PADS];
    bool sequenced[CR_PADS];
    int blockStart; double bpm, swing, position; int pattern, step; bool playing;
    float filterG, filterK, filterA, s1[2], s2[2], detector, driveGain, driveNorm;
    float echo[2][ECHO], comb[2][4][COMB], diffuser[2][2][DIFF];
    int echoPos, combPos[2][4], diffPos[2][2];
};

static float clampf(float x, float lo, float hi) { return fminf(hi, fmaxf(lo, x)); }
static void apply_mix(CREngine *e, CRMix fx) {
    e->mix = fx;
    e->filterG = tanf(3.14159265f * clampf(fx.cutoff, 40, 18000) / CR_RATE);
    e->filterK = 1.f / (.707f + 4.f * clampf(fx.resonance, 0, 1));
    e->filterA = 1.f / (1.f + e->filterG * (e->filterG + e->filterK));
    e->driveGain = 1 + fx.drive * 14;
    e->driveNorm = 1.f / tanhf(e->driveGain);
}
CREngine *cr_create(void) {
    CREngine *e = calloc(1, sizeof(*e));
    if (!e) return NULL;
    atomic_init(&e->head, 0); atomic_init(&e->tail, 0);
    atomic_init(&e->visibleStep, -1); atomic_init(&e->nearest, 0);
    for (int i = 0; i < CR_PADS; i++) e->pads[i].clip = -1;
    e->bpm = 100;
    apply_mix(e, (CRMix){.cutoff = 18000});
    return e;
}
void cr_destroy(CREngine *e) {
    if (!e) return;
    for (int i = 0; i < CR_CLIPS; i++) if (e->clips[i].owned) free(e->clips[i].data);
    free(e);
}
bool cr_load(CREngine *e, int slot, const float *samples, int frames) {
    if (!samples || slot < 0 || slot >= CR_CLIPS || e->clips[slot].data || frames <= 0 || frames > CR_RATE * 120) return false;
    size_t bytes = (size_t)frames * 2 * sizeof(float);
    float *copy = malloc(bytes); if (!copy) return false;
    memcpy(copy, samples, bytes);
    e->clips[slot] = (Clip){copy, frames, true};
    return true;
}
void cr_share_clips(CREngine *borrower, const CREngine *owner) {
    for (int i = 0; i < CR_CLIPS; i++) {
        borrower->clips[i] = owner->clips[i]; borrower->clips[i].owned = false;
    }
}
static bool send(CREngine *e, Command c) {
    unsigned head = atomic_load_explicit(&e->head, memory_order_relaxed);
    unsigned next = (head + 1) % QUEUE;
    if (next == atomic_load_explicit(&e->tail, memory_order_acquire)) return false;
    e->queue[head] = c; atomic_store_explicit(&e->head, next, memory_order_release);
    return true;
}
bool cr_pad(CREngine *e,int n,CRPad p) { return n>=0 && n<CR_PADS && send(e,(Command){.kind=SET_PAD,.index=n,.pad=p}); }
bool cr_row(CREngine *e,int b,int n,uint16_t bits) { return b>=0 && b<CR_PATTERNS && n>=0 && n<CR_PADS && send(e,(Command){.kind=ROW,.index=n,.bank=b,.a=bits}); }
bool cr_mix(CREngine *e,CRMix fx) { return send(e,(Command){.kind=MIX,.mix=fx}); }
bool cr_clock(CREngine *e,double bpm,double swing,int p) {
    return p>=0 && p<CR_PATTERNS && send(e,(Command){.kind=CLOCK,.index=p,.a=bpm,.b=swing});
}
bool cr_transport(CREngine *e,bool on) { return send(e,(Command){.kind=TRANSPORT,.a=on}); }
bool cr_hit(CREngine *e,int n,float v) { return n>=0 && n<CR_PADS && send(e,(Command){.kind=HIT,.index=n,.a=v}); }
bool cr_release(CREngine *e,int n) { return n>=0 && n<CR_PADS && send(e,(Command){.kind=RELEASE,.index=n}); }
bool cr_audition(CREngine *e,CRPad p) { return send(e,(Command){.kind=AUDITION,.pad=p}); }
int cr_step(const CREngine *e) { return atomic_load_explicit(&e->visibleStep,memory_order_relaxed); }
int cr_nearest_step(const CREngine *e) { return atomic_load_explicit(&e->nearest,memory_order_relaxed); }

int cr_midi_count(const CREngine *e) { return e->eventCount; }
const CRMidiEvent *cr_midi_events(const CREngine *e) { return e->events; }
struct CRHostClock { _Atomic(uint64_t) value; };
CRHostClock *cr_host_clock_create(void) {
    CRHostClock *clock=malloc(sizeof(*clock));
    if (clock) atomic_init(&clock->value, (uint64_t)100000 << 32);
    return clock;
}
void cr_host_clock_destroy(CRHostClock *clock) { free(clock); }
void cr_host_publish(CRHostClock *clock,const CREngine *e) {
    uint64_t tempo=(uint64_t)llround(e->bpm*1000);
    uint64_t value=(tempo<<32)|(uint32_t)e->blockStart|((uint64_t)e->playing<<63);
    atomic_store_explicit(&clock->value,value,memory_order_relaxed);
}
CRTime cr_host_time(const CRHostClock *clock) {
    uint64_t value=atomic_load_explicit(&clock->value,memory_order_relaxed);
    double bpm=((value>>32)&0x7fffffff)/1000., frames=(uint32_t)value;
    return (CRTime){bpm, frames*bpm/(60.*CR_RATE), frames, (value>>63)!=0};
}
static void emit(CREngine *e,int status,int note,int velocity) {
    if (e->eventCount < 1023) {
        e->events[e->eventCount++]=(CRMidiEvent){e->offset,(uint8_t)status,(uint8_t)note,(uint8_t)velocity};
    } else if (e->eventCount == 1023) {
        e->events[e->eventCount++]=(CRMidiEvent){e->offset,0xb0,123,0};
        memset(e->held,0,sizeof(e->held));
    }
}
static void note_off(CREngine *e,int pad) {
    int key=e->held[pad]; e->held[pad]=0; e->sequenced[pad]=false;
    if (!key) return;
    for (int i=0;i<CR_PADS;i++) if (e->held[i]==key) return;
    emit(e,0x80,key-1,0);
}
static void trigger(CREngine *e,int number,CRPad p,float velocity) {
    if (p.muted) return;
    if (number>=0 && p.midiNotePlusOne>0 && p.midiNotePlusOne<=128) {
        note_off(e,number);
        int key=(int)clampf(p.midiNotePlusOne+p.semitones,1,128);
        e->held[number]=key;
        emit(e,0x90,key-1,(int)clampf(roundf(velocity*p.level*127),1,127));
        return;
    }
    if (p.clip < 0 || p.clip >= CR_CLIPS) return;
    Clip c = e->clips[p.clip];
    if (!c.data || p.end > c.frames || p.start < 0 || p.end <= p.start) return;
    for (int i=0;i<VOICES;i++) {
        Voice *old=&e->voices[i];
        if (old->active && (old->number==number || (p.choke && old->pad.choke==p.choke))) old->releasing=true;
    }
    unsigned slot=e->nextVoice;
    for (int i=0;i<VOICES;i++) { slot=(e->nextVoice+i)%VOICES; if (!e->voices[slot].active) break; }
    e->nextVoice=(slot+1)%VOICES;
    float gain=clampf(p.level*velocity,0,1.5f);
    e->voices[slot]=(Voice){.pad=p,.number=number,.active=true,.envelope=1,
        .cursor=p.reverse?p.end-1:p.start,.rate=pow(2.,p.semitones/12.)*(p.reverse?-1:1),
        .left=gain*sqrtf(1-clampf(p.pan,0,1)),.right=gain*sqrtf(1+clampf(p.pan,-1,0))};
}
static double step_length(const CREngine *e) {
    return CR_RATE * 15. / e->bpm * (1 + (e->step % 2 ? -1 : 1) * e->swing);
}
static void step_on(CREngine *e) {
    atomic_store_explicit(&e->visibleStep,e->step,memory_order_relaxed);
    for (int i=0;i<CR_PADS;i++) if (e->sequenced[i]) note_off(e,i);
    for (int i=0;i<CR_PADS;i++) if (e->rows[e->pattern][i] & (1u<<e->step)) {
        trigger(e,i,e->pads[i],1);
        e->sequenced[i]=e->held[i]!=0;
    }
}
static void consume(CREngine *e) {
    unsigned tail=atomic_load_explicit(&e->tail,memory_order_relaxed);
    unsigned head=atomic_load_explicit(&e->head,memory_order_acquire);
    while (tail!=head) {
        Command c=e->queue[tail]; tail=(tail+1)%QUEUE;
        switch(c.kind) {
            case SET_PAD:
                if (e->pads[c.index].midiNotePlusOne!=c.pad.midiNotePlusOne || c.pad.muted) note_off(e,c.index);
                e->pads[c.index]=c.pad; break;
            case ROW: e->rows[c.bank][c.index]=(uint16_t)c.a; break;
            case MIX: apply_mix(e,c.mix); break;
            case CLOCK: {
                double phase=e->position/step_length(e);
                e->bpm=clampf(c.a,40,240); e->swing=clampf(c.b,0,.5); e->pattern=c.index;
                e->position=phase*step_length(e); break;
            }
            case TRANSPORT:
                e->playing=c.a!=0; e->step=0; e->position=0;
                if (e->playing) step_on(e);
                else {
                    for (int i=0;i<CR_PADS;i++) note_off(e,i);
                    for (int i=0;i<VOICES;i++) e->voices[i].releasing=true;
                    atomic_store(&e->visibleStep,-1);
                }
                break;
            case HIT: trigger(e,c.index,e->pads[c.index],c.a); break;
            case AUDITION: trigger(e,-1,c.pad,1); break;
            case RELEASE:
                if (!e->sequenced[c.index]) note_off(e,c.index);
                for (int i=0;i<VOICES;i++)
                    if (e->voices[i].number==c.index && e->voices[i].pad.gate) e->voices[i].releasing=true;
                break;
        }
    }
    atomic_store_explicit(&e->tail,tail,memory_order_release);
}
static float room(CREngine *e,int ch,float input) {
    static const int lengths[4]={1116,1188,1277,1356};
    static const int diffLengths[2]={556,441};
    float sum=0;
    for (int j=0;j<4;j++) {
        int *pos=&e->combPos[ch][j]; float *cell=&e->comb[ch][j][*pos];
        float tap=*cell; *cell=input+tap*.76f; sum+=tap*.25f;
        if (++*pos>=lengths[j]+ch*23) *pos=0;
    }
    for (int j=0;j<2;j++) {
        int *pos=&e->diffPos[ch][j]; float *cell=&e->diffuser[ch][j][*pos];
        float tap=*cell; *cell=sum+tap*.5f; sum=tap-sum*.5f;
        if (++*pos>=diffLengths[j]+ch*17) *pos=0;
    }
    return sum;
}
void cr_render_sources(CREngine *e,float *left,float *right,int frames) {
    e->eventCount=0; e->offset=0;
    consume(e);
    double stepFrames=CR_RATE*15./e->bpm;
    double barFrame=(e->step+(e->step%2?e->swing:0))*stepFrames+e->position;
    e->blockStart=e->playing?(int)fmod(barFrame,stepFrames*16.):0;
    for (int f=0;f<frames;f++) {
        e->offset=f;
        if (e->playing && e->position>=step_length(e)) {
            e->position-=step_length(e); e->step=(e->step+1)%16; step_on(e);
        }
        float pair[2]={0,0};
        for (int i=0;i<VOICES;i++) {
            Voice *v=&e->voices[i]; if (!v->active) continue;
            int at=(int)v->cursor, next=at+1<v->pad.end?at+1:at;
            float frac=(float)(v->cursor-at);
            const float *src=e->clips[v->pad.clip].data;
            double remaining=(v->rate>0?v->pad.end-v->cursor:v->cursor-v->pad.start+1)/fabs(v->rate);
            float edge=fminf(1,fminf((v->age+1)/32.f,(float)remaining/32.f));
            for (int ch=0;ch<2;ch++) {
                float sample=src[2*at+ch]+frac*(src[2*next+ch]-src[2*at+ch]);
                pair[ch]+=sample*edge*v->envelope*(ch?v->right:v->left);
            }
            v->cursor+=v->rate; v->age++;
            if (v->releasing) v->envelope*=.96f;
            if (v->cursor<v->pad.start || v->cursor>=v->pad.end || v->envelope<.0001f) v->active=false;
        }
        left[f]=pair[0]; right[f]=pair[1];
        if (e->playing) e->position++;
    }
    if (e->playing) atomic_store_explicit(&e->nearest,(e->step+(e->position>=step_length(e)/2))%16,memory_order_relaxed);
}
void cr_process_master(CREngine *e,float *left,float *right,int frames) {
    int echoFrames=(int)(CR_RATE*30./e->bpm); // Eighth-note echo
    float levels=powf(2,15-11*e->mix.crush);
    float threshold=powf(10,(-6-24*e->mix.compression)/20.f);
    for (int f=0;f<frames;f++) {
        float pair[2]={left[f],right[f]};
        float peak=fmaxf(fabsf(pair[0]),fabsf(pair[1]));
        e->detector+=(peak-e->detector)*(peak>e->detector?.005f:.00035f);
        float gain=1;
        if (e->mix.compression>0 && e->detector>threshold)
            gain=powf(threshold/e->detector,.75f*e->mix.compression);
        int read=(e->echoPos+ECHO-echoFrames)%ECHO;
        for (int ch=0;ch<2;ch++) {
            float x=pair[ch]*gain;
            if (e->mix.drive>0) x+=(tanhf(x*e->driveGain)*e->driveNorm-x)*e->mix.drive;
            if (e->mix.crush>0) x=roundf(x*levels)/levels;
            float hp=(x-(e->filterK+e->filterG)*e->s1[ch]-e->s2[ch])*e->filterA;
            float band=e->filterG*hp+e->s1[ch], low=e->filterG*band+e->s2[ch];
            e->s1[ch]=e->filterG*hp+band; e->s2[ch]=e->filterG*band+low;
            if (e->mix.cutoff<17999 || e->mix.resonance>0) x=low;
            float wet=e->echo[ch][read]; e->echo[ch][e->echoPos]=x*e->mix.delay+wet*.38f;
            x+=wet;
            x+=room(e,ch,x*e->mix.reverb)*.65f;
            (ch?right:left)[f]=clampf(x,-1,1);
        }
        e->echoPos=(e->echoPos+1)%ECHO;
    }
}
void cr_render(CREngine *e,float *left,float *right,int frames) {
    cr_render_sources(e,left,right,frames);
    cr_process_master(e,left,right,frames);
}
