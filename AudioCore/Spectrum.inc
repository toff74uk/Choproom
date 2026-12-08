// Three immutable stereo windows per tap. A slow reader can cost a display frame,
// but the render thread never waits, allocates, or performs a transform.
enum { FFT_SIZE=4096, FFT_SLOTS=3, FFT_FREE=0, FFT_WRITING=1, FFT_READING=2 };
typedef struct {
    atomic_int state;
    uint64_t serial;
    float samples[FFT_SIZE][2];
} SpectrumWindow;
typedef struct {
    SpectrumWindow slots[FFT_SLOTS];
    SpectrumWindow *writing;
    atomic_uint_fast64_t published;
    uint64_t serial;
    unsigned offset;
} SpectrumTap;
static void spectrum_init(SpectrumTap *t) {
    atomic_init(&t->published,0);
    for(int i=0;i<FFT_SLOTS;i++) atomic_init(&t->slots[i].state,FFT_FREE);
}
static void spectrum_reset(SpectrumTap *t) {
    if(t->writing) atomic_store(&t->writing->state,FFT_FREE);
    atomic_store(&t->published,0);
    t->offset=0; t->writing=NULL;
}
static inline void spectrum_sample(SpectrumTap *t,float l,float r) {
    if(t->offset==0) {
        SpectrumWindow *slot=&t->slots[++t->serial%FFT_SLOTS];
        int expected=FFT_FREE;
        t->writing=atomic_compare_exchange_strong(&slot->state,&expected,FFT_WRITING) ? slot : NULL;
    }
    if(t->writing) {
        t->writing->samples[t->offset][0]=l;
        t->writing->samples[t->offset][1]=r;
    }
    if(++t->offset==FFT_SIZE) {
        if(t->writing) {
            t->writing->serial=t->serial;
            atomic_store(&t->writing->state,FFT_FREE);
            atomic_store(&t->published,t->serial);
        }
        t->writing=NULL; t->offset=0;
    }
}
static SpectrumWindow *spectrum_acquire(SpectrumTap *t,uint64_t serial) {
    SpectrumWindow *slot=&t->slots[serial%FFT_SLOTS];
    int expected=FFT_FREE;
    if(!serial || !atomic_compare_exchange_strong(&slot->state,&expected,FFT_READING)) return NULL;
    if(slot->serial==serial) return slot;
    atomic_store(&slot->state,FFT_FREE);
    return NULL;
}
static void spectrum_power(const SpectrumWindow *window,float *power) {
    const double twoPi=6.283185307179586;
    double real[FFT_SIZE],imag[FFT_SIZE];
    unsigned reverse=0;
    for(unsigned i=0;i<FFT_SIZE;i++) {
        double hann=.5-.5*cos(twoPi*i/FFT_SIZE);
        real[reverse]=window->samples[i][0]*hann;
        imag[reverse]=window->samples[i][1]*hann;
        unsigned bit=FFT_SIZE/2;
        while(bit && (reverse & bit)) { reverse^=bit; bit>>=1; }
        reverse^=bit;
    }
    for(int length=2;length<=FFT_SIZE;length*=2) {
        int half=length/2;
        double stepR=cos(twoPi/length),stepI=-sin(twoPi/length);
        for(int base=0;base<FFT_SIZE;base+=length) {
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
    const double norm=4.0/(FFT_SIZE*FFT_SIZE);
    for(int i=0;i<=FFT_SIZE/2;i++) {
        int j=(FFT_SIZE-i)%FFT_SIZE;
        power[i]=(float)(norm*(real[i]*real[i]+imag[i]*imag[i]+real[j]*real[j]+imag[j]*imag[j]));
    }
}
static float spectrum_level(const float *power,double centre,double lo,double hi) {
    int k=(int)centre;
    double peak=power[k]+(power[k+1]-power[k])*(centre-k);
    for(int i=(int)ceil(lo);i<=hi;i++) peak=fmax(peak,power[i]);
    return (float)(10*log10(fmax(1e-12,peak)));
}
