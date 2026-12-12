// Three immutable stereo windows per tap. A slow reader can cost a display frame,
// but the render thread never waits, allocates, or performs a transform.
enum { FFT_SIZE=4096, FFT_HOP=1024, FFT_SLOTS=3, FFT_FREE=0, FFT_WRITING=1, FFT_READING=2 };
typedef struct {
    atomic_int state;
    uint64_t serial;
    double phase, phaseStep; // shape curve phase at the final sample, when available
    float samples[FFT_SIZE][2];
} SpectrumWindow;
typedef struct {
    SpectrumWindow slots[FFT_SLOTS];
    float ring[FFT_SIZE][2];
    atomic_uint_fast64_t published;
    uint64_t serial;
    unsigned offset,filled,hop;
} SpectrumTap;
static void spectrum_init(SpectrumTap *t) {
    atomic_init(&t->published,0);
    for(int i=0;i<FFT_SLOTS;i++) atomic_init(&t->slots[i].state,FFT_FREE);
}
static void spectrum_reset(SpectrumTap *t) {
    atomic_store(&t->published,0);
    t->offset=t->filled=t->hop=0;
}
static inline void spectrum_sample_phase(SpectrumTap *t,float l,float r,double phase,double phaseStep) {
    t->ring[t->offset][0]=l;t->ring[t->offset][1]=r;
    t->offset=(t->offset+1)%FFT_SIZE;
    if(t->filled<FFT_SIZE)t->filled++;
    if(++t->hop<FFT_HOP || t->filled<FFT_SIZE)return;
    t->hop=0;
    SpectrumWindow *slot=&t->slots[++t->serial%FFT_SLOTS];
    int expected=FFT_FREE;
    if(!atomic_compare_exchange_strong(&slot->state,&expected,FFT_WRITING))return;
    unsigned tail=FFT_SIZE-t->offset;
    memcpy(slot->samples,t->ring+t->offset,tail*sizeof(t->ring[0]));
    memcpy(slot->samples+tail,t->ring,t->offset*sizeof(t->ring[0]));
    slot->serial=t->serial;
    slot->phase=phase;slot->phaseStep=phaseStep;
    atomic_store(&slot->state,FFT_FREE);
    atomic_store(&t->published,t->serial);
}
static SpectrumWindow *spectrum_acquire(SpectrumTap *t,uint64_t serial) {
    SpectrumWindow *slot=&t->slots[serial%FFT_SLOTS];
    int expected=FFT_FREE;
    if(!serial || !atomic_compare_exchange_strong(&slot->state,&expected,FFT_READING)) return NULL;
    if(slot->serial==serial) return slot;
    atomic_store(&slot->state,FFT_FREE);
    return NULL;
}
static void spectrum_power_range(const SpectrumWindow *window,int offset,int length,float *power) {
    const double twoPi=6.283185307179586;
    double real[FFT_SIZE],imag[FFT_SIZE];
    unsigned reverse=0;
    for(unsigned i=0;i<(unsigned)length;i++) {
        double hann=.5-.5*cos(twoPi*i/length);
        real[reverse]=window->samples[offset+i][0]*hann;
        imag[reverse]=window->samples[offset+i][1]*hann;
        unsigned bit=length/2;
        while(bit && (reverse & bit)) { reverse^=bit; bit>>=1; }
        reverse^=bit;
    }
    for(int span=2;span<=length;span*=2) {
        int half=span/2;
        double stepR=cos(twoPi/span),stepI=-sin(twoPi/span);
        for(int base=0;base<length;base+=span) {
            double wr=1,wi=0;
            for(int i=base;i<base+half;i++) {
                int j=i+half;
                double r=real[j]*wr-imag[j]*wi, v=real[j]*wi+imag[j]*wr;
                real[j]=real[i]-r;imag[j]=imag[i]-v;
                real[i]+=r;imag[i]+=v;
                double next=wr*stepR-wi*stepI;
                wi=wr*stepI+wi*stepR;wr=next;
            }
        }
    }
    // L+iR packs both channels into one transform. Pair complementary bins
    // for mean stereo power without cancelling opposite-polarity channels.
    const double norm=4.0/(length*length);
    for(int i=0;i<=length/2;i++) {
        int j=(length-i)%length;
        power[i]=(float)(norm*(real[i]*real[i]+imag[i]*imag[i]+real[j]*real[j]+imag[j]*imag[j]));
    }
}
static void spectrum_power(const SpectrumWindow *window,float *power) {
    spectrum_power_range(window,0,FFT_SIZE,power);
}
static float spectrum_level(const float *power,double centre,double lo,double hi) {
    int k=(int)centre;
    double peak=power[k]+(power[k+1]-power[k])*(centre-k);
    for(int i=(int)ceil(lo);i<=hi;i++) peak=fmax(peak,power[i]);
    return (float)(10*log10(fmax(1e-12,peak)));
}
