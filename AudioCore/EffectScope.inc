#include "Spectrum.inc"
// One render-thread producer. Readers copy completed stereo extrema without blocking audio.
enum { SCOPE_BINS=384, SCOPE_FRAMES=48, SCOPE_TAPS=24 };
typedef struct {
    SpectrumTap spectrum;
    atomic_uint completed;
    atomic_uint_fast64_t bins[SCOPE_BINS];
    unsigned samples;
    float low,high;
} ScopeTap;
typedef struct {
    atomic_int requested,active;
    atomic_uint epoch;
    ScopeTap taps[SCOPE_TAPS];
} EffectScope;
static void scope_init(EffectScope *s) {
    atomic_init(&s->epoch,0);
    atomic_init(&s->requested,-1);atomic_init(&s->active,-1);
    for(int i=0;i<SCOPE_TAPS;i++) {
        spectrum_init(&s->taps[i].spectrum);
        atomic_init(&s->taps[i].completed,0);
        for(int j=0;j<SCOPE_BINS;j++) atomic_init(&s->taps[i].bins[j],0);
    }
}
static void scope_begin(EffectScope *s) {
    int next=atomic_load(&s->requested);
    if(next==atomic_load(&s->active)) return;
    atomic_store(&s->active,-1);
    atomic_fetch_add(&s->epoch,1);
    for(int i=0;i<SCOPE_TAPS;i++) {
        spectrum_reset(&s->taps[i].spectrum);
        // Start the paired taps on the same serial after switching to a new target.
        s->taps[i].spectrum.serial=((uint64_t)atomic_load(&s->epoch))<<32;
        s->taps[i].samples=0;atomic_store(&s->taps[i].completed,0);
    }
    atomic_store(&s->active,next);
}
static inline void scope_sample_phase(ScopeTap *tap,float l,float r,double phase,double phaseStep) {
    spectrum_sample_phase(&tap->spectrum,l,r,phase,phaseStep);
    float lo=fminf(l,r),hi=fmaxf(l,r);
    tap->low=tap->samples ? fminf(tap->low,lo) : lo;
    tap->high=tap->samples ? fmaxf(tap->high,hi) : hi;
    if(++tap->samples==SCOPE_FRAMES) {
        float pair[2]={tap->low,tap->high};uint64_t packed;
        memcpy(&packed,pair,sizeof(packed));
        unsigned seq=atomic_load_explicit(&tap->completed,memory_order_relaxed);
        atomic_store_explicit(&tap->bins[seq%SCOPE_BINS],packed,memory_order_relaxed);
        atomic_store_explicit(&tap->completed,seq+1,memory_order_release);
        tap->samples=0;
    }
}
static inline void scope_sample(ScopeTap *tap,float l,float r) {
    scope_sample_phase(tap,l,r,NAN,0);
}
static void scope_dry(ScopeTap *t,float *l,float *r,int n) {
    for(int f=0;f<n;f++) {
        for(int i=0;i<SCOPE_TAPS;i++)if(i!=14 && i!=15)scope_sample(t+i,l[f],r[f]);
    }
}
