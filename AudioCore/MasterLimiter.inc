// Stereo-linked limiter and output metering at 44.1 kHz.
// Raised-cosine overlapping partitions form a unity partition of the signal.
// Each partition receives a gain bounded by the sum of absolute reconstructed
// contributions of every overlapping partition. Thus the selected finite
// reconstruction grid is bounded by the reserved ceiling, even across gain changes.
enum { GUARD_R=32, GUARD_HOP_MAX=256, GUARD_FACTOR_MAX=16, GUARD_SLOTS=8,
       GUARD_RING=4096, GUARD_PART_MAX=(2*GUARD_HOP_MAX+2*GUARD_R+1)*GUARD_FACTOR_MAX,
       GR_HISTORY=240 };
typedef struct {
    int64_t id;
    float absValue[2][GUARD_PART_MAX],gain;
} GuardPart;
enum { TP_TAPS=32, LOUDNESS_BINS=1001, METER_HOP=CR_RATE/10 };
typedef struct {
    bool enabled;
    float drive, ceiling, release, gain,gainR,link;
    int style,holdSamples,holdLeft[2],monitorMode;
    bool dc;
    float dcPrev[2],dcState[2];
    int factor,guardHop;
    int64_t guardFrame;
    float guardFIR[16][2*GUARD_R],guardWindow[2*GUARD_HOP_MAX+1];
    float guardInput[2][GUARD_RING],guardDry[2][GUARD_RING];
    GuardPart part[GUARD_SLOTS];
    atomic_int grHistory[GR_HISTORY];
    atomic_uint grCount;
    unsigned grFrames;
    float grMin;
    float fir[3][TP_TAPS], history[2][TP_TAPS*2];
    int cursor, frames, hop, hops;
    double k[2][5], state[2][2][2];
    double energy, window[30], sums[LOUDNESS_BINS], total;
    uint64_t counts[LOUDNESS_BINS], blocks;
    float truePeak, minGain;
    atomic_int published[5];
} MasterLimiter;

static void meter_reset(MasterLimiter *m) {
    m->cursor=m->frames=m->hop=m->hops=0;
    m->energy=m->total=0;m->blocks=0;m->truePeak=0;m->minGain=1;
    memset(m->history,0,sizeof(m->history));memset(m->state,0,sizeof(m->state));
    memset(m->window,0,sizeof(m->window));memset(m->sums,0,sizeof(m->sums));memset(m->counts,0,sizeof(m->counts));
    for(int i=0;i<5;i++) atomic_store(&m->published[i],i==3?0:-20000);
    atomic_store(&m->grCount,0);m->grFrames=0;m->grMin=1;
    for(int i=0;i<GR_HISTORY;i++)atomic_store(&m->grHistory[i],0);
}
static void guard_reset(MasterLimiter *m,int factor,int hop) {
    m->factor=factor;m->guardHop=hop;m->guardFrame=0;
    for(int i=0;i<GUARD_SLOTS;i++)m->part[i].id=-1;
    if(factor)for(int i=0;i<=2*hop;i++)m->guardWindow[i]=.5f-.5f*cosf((float)(3.141592653589793*i/hop));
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
    for(int p=1;p<16;p++){
        double sum=0;
        for(int k=0;k<2*GUARD_R;k++){
            double x=k-GUARD_R+1-p/16.,w=.42+.5*cos(pi*x/GUARD_R)+.08*cos(2*pi*x/GUARD_R);
            double v=fabs(x)>=GUARD_R?0:w*sin(pi*x)/(pi*x);
            m->guardFIR[p][k]=(float)v;sum+=v;
        }
        for(int k=0;k<2*GUARD_R;k++)m->guardFIR[p][k]/=(float)sum;
    }
    m->gain=m->gainR=m->link=1;
    for(int i=0;i<5;i++) atomic_init(&m->published[i],0);
    atomic_init(&m->grCount,0);
    for(int i=0;i<GR_HISTORY;i++)atomic_init(&m->grHistory[i],0);
    guard_reset(m,0,128);
    meter_reset(m);
}
static int loudness_readout(double energy) {
    return energy>1e-18 ? (int)lrint(100*(-.691+10*log10(energy))) : -20000;
}
static void meter_publish(MasterLimiter *m) {
    m->window[m->hop]=m->energy/METER_HOP;m->hop=(m->hop+1)%30;
    if(m->hops<30)m->hops++;
    m->energy=0;m->frames=0;
    if(m->hops==30){
        double sum=0;for(int i=0;i<30;i++)sum+=m->window[i];
        atomic_store(&m->published[4],loudness_readout(sum/30));
    }
    if(m->hops>=4) {
        double mean=0;
        for(int i=1;i<=4;i++)mean+=m->window[(m->hop+30-i)%30]*.25;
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
static void gain_history(MasterLimiter *m,float gain) {
    m->grMin=fminf(m->grMin,gain);
    if(++m->grFrames>=CR_RATE/40) {
        unsigned n=atomic_load_explicit(&m->grCount,memory_order_relaxed);
        int v=(int)lrintf(-2000*log10f(fmaxf(m->grMin,1e-10f)));
        atomic_store(&m->grHistory[n%GR_HISTORY],v);
        atomic_store_explicit(&m->grCount,n+1,memory_order_release);
        m->grFrames=0;m->grMin=1;
    }
}
static void guard_part(MasterLimiter *m,int64_t id) {
    int b=m->guardHop,f=m->factor,len=(2*b+2*GUARD_R+1)*f;
    GuardPart *p=&m->part[id%GUARD_SLOTS];p->id=id;p->gain=1;
    int64_t start=id*b-b;
    float x[2][2*GUARD_HOP_MAX+1],peak=0;
    for(int i=0;i<=2*b;i++){
        int64_t n=start+i;
        for(int ch=0;ch<2;ch++){
            float y=n<0?0:m->guardInput[ch][n%GUARD_RING]*m->guardWindow[i];
            x[ch][i]=y;peak=fmaxf(peak,fabsf(y));
        }
    }
    if(peak==0){for(int ch=0;ch<2;ch++)memset(p->absValue[ch],0,(size_t)len*sizeof(float));return;}
    for(int i=0;i<2*b+2*GUARD_R+1;i++){
        int base=i-GUARD_R;
        for(int ch=0;ch<2;ch++){
            p->absValue[ch][i*f]=base>=0 && base<=2*b?fabsf(x[ch][base]):0;
            int first=base-GUARD_R+1;
            int lo=first<0?-first:0,hi=2*b-first+1;
            if(hi>2*GUARD_R)hi=2*GUARD_R;
            for(int phase=1;phase<f;phase++){
                const float *h=m->guardFIR[phase*16/f];
                float y=0;for(int k=lo;k<hi;k++)y+=h[k]*x[ch][first+k];
                p->absValue[ch][i*f+phase]=fabsf(y);
            }
        }
    }
}
// All styles change recovery only. A required ceiling attenuation is never relaxed.
static float limiter_gain(MasterLimiter *m,float required,float previous,int frames,int ch) {
    if(required<previous) m->holdLeft[ch]=m->holdSamples;
    if(m->holdLeft[ch]>0) {
        m->holdLeft[ch]-=frames;
        return fminf(required,previous);
    }
    float exponent=(float)frames;
    switch(m->style){
        case 1:exponent*=.75f+.25f*previous;break; // transparent, slightly slower under heavy GR
        case 2:exponent*=1.8f;break; // punch
        case 3:exponent*=1.2f+.8f*previous;break; // dense
        case 4:exponent*=.45f;break; // cautious
        default:break;
    }
    float recovery=frames==1 && m->style==0?m->release:powf(m->release,exponent);
    return fminf(required,1-(1-previous)*recovery);
}
static void guard_cap(MasterLimiter *m,int64_t id) {
    if(id<0)return;
    int b=m->guardHop,f=m->factor,len=(2*b+2*GUARD_R+1)*f;
    GuardPart *p=&m->part[id%GUARD_SLOTS];float peak=0;
    for(int q=0;q<len;q++){
        float l=0,r=0;
        for(int shift=-2;shift<=2;shift++){
            int64_t n=id+shift;int k=q-shift*b*f;
            if(n<0||k<0||k>=len)continue;
            GuardPart *a=&m->part[n%GUARD_SLOTS];
            if(a->id!=n)continue;
            l+=a->absValue[0][k];r+=a->absValue[1][k];
        }
        peak=fmaxf(peak,fmaxf(l,r));
    }
    // Reserve 0.4 dB against between-grid and finite-kernel reconstruction error.
    float required=fminf(1,m->ceiling*.9549926f/fmaxf(peak,1e-20f));
    float previous=id>0?m->part[(id-1)%GUARD_SLOTS].gain:1;
    p->gain=limiter_gain(m,required,previous,b,0);
}
static void guard_tick(MasterLimiter *m,float l,float r,float outGain,float *outL,float *outR,ScopeTap *scope,float dry[2]) {
    int b=m->guardHop;int64_t n=m->guardFrame++;
    int pos=(int)(n%GUARD_RING);
    float dryL=l*outGain,dryR=r*outGain;
    m->guardDry[0][pos]=dryL;m->guardDry[1][pos]=dryR;
    m->guardInput[0][pos]=dryL*m->drive;m->guardInput[1][pos]=dryR*m->drive;
    if((n+1)%b==0){
        int64_t id=(n+1)/b-1;
        guard_part(m,id);guard_cap(m,id-2);
    }
    int64_t t=n-4*b;
    float gain=1,beforeL=0,beforeR=0;dry[0]=dry[1]=0;
    *outL=*outR=0;
    if(t>=0){
        int64_t id=t/b;int i=(int)(t%b),p=(int)(t%GUARD_RING);
        float w=m->guardWindow[i];
        // w rises from zero to one over the first half of a partition.
        gain=(1-w)*m->part[id%GUARD_SLOTS].gain+w*m->part[(id+1)%GUARD_SLOTS].gain;
        beforeL=m->guardDry[0][p];beforeR=m->guardDry[1][p];
        dry[0]=m->guardInput[0][p];dry[1]=m->guardInput[1][p];
        if(m->enabled){*outL=m->guardInput[0][p]*gain;*outR=m->guardInput[1][p]*gain;}
        else {*outL=beforeL;*outR=beforeR;gain=1;}
    }
    if(scope){scope_sample(scope,beforeL,beforeR);scope_sample(scope+1,*outL,*outR);}
    m->minGain=fminf(m->minGain,gain);gain_history(m,gain);
}
static void limiter_render(MasterLimiter *m,float outGain,float *left,float *right,int frames,ScopeTap *scope) {
    for(int i=0;i<frames;i++) {
        float input[2]={left[i],right[i]},dry[2]={0,0};
        if(m->dc && m->enabled)for(int ch=0;ch<2;ch++){
            float x=input[ch],y=x-m->dcPrev[ch]+.9993f*m->dcState[ch];
            m->dcPrev[ch]=x;m->dcState[ch]=y;input[ch]=y;
        }
        if(m->factor)guard_tick(m,input[0],input[1],outGain,&left[i],&right[i],scope,dry);
        else {
            if(scope)scope_sample(scope,input[0],input[1]);
            dry[0]=input[0]*m->drive*outGain;dry[1]=input[1]*m->drive*outGain;
            float a=fminf(1,m->ceiling/fmaxf(fabsf(dry[0]),1e-20f));
            float b=fminf(1,m->ceiling/fmaxf(fabsf(dry[1]),1e-20f));
            float shared=fminf(a,b);
            a+=m->link*(shared-a);b+=m->link*(shared-b);
            m->gain=limiter_gain(m,a,m->gain,1,0);m->gainR=limiter_gain(m,b,m->gainR,1,1);
            float gain=fminf(m->gain,m->gainR);
            m->minGain=fminf(m->minGain,gain);gain_history(m,gain);
            left[i]=dry[0]*m->gain;right[i]=dry[1]*m->gainR;
            if(scope)scope_sample(scope+1,left[i],right[i]);
        }
        meter_channel(m,0,left[i]);meter_channel(m,1,right[i]);
        // Monitoring is not persisted or applied to the offline export.
        if(m->enabled && m->monitorMode==1) {
            float compensate=1/fmaxf(1,m->drive);left[i]*=compensate;right[i]*=compensate;
        } else if(m->enabled && m->monitorMode==2) {
            left[i]=clampf((dry[0]-left[i])/fmaxf(1,m->drive),-1,1);
            right[i]=clampf((dry[1]-right[i])/fmaxf(1,m->drive),-1,1);
        }
        m->cursor=(m->cursor+TP_TAPS-1)%TP_TAPS;
        if(++m->frames==METER_HOP) meter_publish(m);
    }
}
