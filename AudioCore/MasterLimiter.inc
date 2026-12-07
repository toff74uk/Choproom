// Stereo-linked sample-peak limiter, followed by output metering at the engine's 44.1 kHz rate.
enum { TP_TAPS=32, LOUDNESS_BINS=1001, METER_HOP=CR_RATE/10 };
typedef struct {
    bool enabled;
    float drive, ceiling, release, gain;
    float fir[3][TP_TAPS], history[2][TP_TAPS*2];
    int cursor, frames, hop, hops;
    double k[2][5], state[2][2][2];
    double energy, window[4], sums[LOUDNESS_BINS], total;
    uint64_t counts[LOUDNESS_BINS], blocks;
    float truePeak, minGain;
    atomic_int published[4];
} MasterLimiter;

static void meter_reset(MasterLimiter *m) {
    m->cursor=m->frames=m->hop=m->hops=0;
    m->energy=m->total=0;m->blocks=0;m->truePeak=0;m->minGain=1;
    memset(m->history,0,sizeof(m->history));memset(m->state,0,sizeof(m->state));
    memset(m->window,0,sizeof(m->window));memset(m->sums,0,sizeof(m->sums));memset(m->counts,0,sizeof(m->counts));
    for(int i=0;i<4;i++) atomic_store(&m->published[i],i==3?0:-20000);
}
static void limiter_init(MasterLimiter *m) {
    const double pi=3.141592653589793;
    for(int p=0;p<3;p++) {
        double sum=0;
        for(int k=0;k<TP_TAPS;k++) {
            double x=k-15-(p+1)*.25;
            double window=.42-.5*cos(2*pi*k/31)+.08*cos(4*pi*k/31);
            m->fir[p][k]=(float)(window*sin(pi*x)/(pi*x));sum+=m->fir[p][k];
        }
        for(int k=0;k<TP_TAPS;k++) m->fir[p][k]/=(float)sum;
    }
    // BS.1770 K weighting: high shelf and RLB high pass, transformed for 44100 Hz.
    double k=tan(pi*1681.974450955533/CR_RATE), q=.7071752369554196;
    double vh=pow(10,3.999843853973347/20),vb=pow(vh,.4996667741545416),a=1+k/q+k*k;
    double shelf[]={ (vh+vb*k/q+k*k)/a,2*(k*k-vh)/a,(vh-vb*k/q+k*k)/a,2*(k*k-1)/a,(1-k/q+k*k)/a };
    k=tan(pi*38.13547087602444/CR_RATE);q=.5003270373238773;a=1+k/q+k*k;
    double high[]={1,-2,1,2*(k*k-1)/a,(1-k/q+k*k)/a};
    memcpy(m->k[0],shelf,sizeof(shelf));memcpy(m->k[1],high,sizeof(high));
    m->gain=1;
    for(int i=0;i<4;i++) atomic_init(&m->published[i],0);
    meter_reset(m);
}
static int loudness_readout(double energy) {
    return energy>1e-18 ? (int)lrint(100*(-.691+10*log10(energy))) : -20000;
}
static void meter_publish(MasterLimiter *m) {
    m->window[m->hop]=m->energy/METER_HOP;m->hop=(m->hop+1)%4;
    if(m->hops<4) m->hops++;
    m->energy=0;m->frames=0;
    if(m->hops==4) {
        double mean=(m->window[0]+m->window[1]+m->window[2]+m->window[3])*.25;
        int moment=loudness_readout(mean);
        atomic_store(&m->published[0],moment);
        if(mean>=pow(10,(-70+.691)/10)) {
            int bin=(int)fmin(LOUDNESS_BINS-1,fmax(0,round((-.691+10*log10(mean)+70)*10)));
            m->counts[bin]++;m->sums[bin]+=mean;m->total+=mean;m->blocks++;
            int gate=(int)fmax(0,ceil((-.691+10*log10(m->total/m->blocks)-10+70)*10));
            double sum=0;uint64_t count=0;
            for(int i=gate;i<LOUDNESS_BINS;i++) {sum+=m->sums[i];count+=m->counts[i];}
            if(count) atomic_store(&m->published[1],loudness_readout(sum/count));
        }
    }
    atomic_store(&m->published[2],m->truePeak>1e-10f?(int)lrintf(2000*log10f(m->truePeak)):-20000);
    atomic_store(&m->published[3],(int)lrintf(-2000*log10f(fmaxf(m->minGain,1e-10f))));
    m->minGain=1;
}
static void meter_channel(MasterLimiter *m,int ch,float x) {
    float *history=m->history[ch];int pos=m->cursor;
    history[pos]=history[pos+TP_TAPS]=x;
    m->truePeak=fmaxf(m->truePeak,fabsf(x));
    for(int p=0;p<3;p++) {
        float y=0;for(int k=0;k<TP_TAPS;k++) y+=history[pos+k]*m->fir[p][k];
        m->truePeak=fmaxf(m->truePeak,fabsf(y));
    }
    double y=x;
    for(int i=0;i<2;i++) {
        double *b=m->k[i],*z=m->state[ch][i];
        double out=b[0]*y+z[0];z[0]=b[1]*y-b[3]*out+z[1];z[1]=b[2]*y-b[4]*out;y=out;
    }
    m->energy+=y*y;
}
static void limiter_render(MasterLimiter *m,float outGain,float *left,float *right,int frames,ScopeTap *scope) {
    for(int i=0;i<frames;i++) {
        if(scope) scope_sample(scope,left[i],right[i]);
        float l=left[i]*m->drive,r=right[i]*m->drive;
        float peak=fmaxf(fabsf(l),fabsf(r));
        float required=peak>m->ceiling ? m->ceiling/peak : 1;
        m->gain=fminf(required,1-(1-m->gain)*m->release);
        m->minGain=fminf(m->minGain,m->gain);
        if(scope) scope_sample(scope+1,l*m->gain,r*m->gain);
        left[i]=l*m->gain*outGain;right[i]=r*m->gain*outGain;
        meter_channel(m,0,left[i]);meter_channel(m,1,right[i]);
        m->cursor=(m->cursor+TP_TAPS-1)%TP_TAPS;
        if(++m->frames==METER_HOP) meter_publish(m);
    }
}
