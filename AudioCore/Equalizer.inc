// Direct-form II transposed sections. The display uses the same coefficients as audio.
enum { EQ_BANDS = 6, EQ_MAX_SECTIONS = 8 };
typedef struct { double b0,b1,b2,a1,a2; } EQSection;
typedef struct { EQSection sections[EQ_MAX_SECTIONS]; int count; } EQFilter;
typedef struct {
    EQFilter filters[EQ_BANDS];
    double z[EQ_BANDS][EQ_MAX_SECTIONS][2][2], gain;
    int active[EQ_BANDS], count;
} EQState;

static int cut_order(int slope) {
    switch(slope) {
        case 6: case 12: case 18: case 24: case 30: case 36: case 48: case 72: case 96: return slope/6;
        default: return 2;
    }
}
static int eq_shape(const CRMix *m,int band) {
    return band<4 ? m->equalizer.bands[band].shape : band;
}
static bool band_active(const CRMix *m,int band) {
    if(m->equalizer.bypass) return false;
    if(band>=4) return (band==4 ? m->highPass : m->lowPass)>0;
    return !m->equalizer.bands[band].bypass && (m->eq[band]!=0 || eq_shape(m,band)==3);
}
static bool eq_active(const CRMix *m) {
    if(m->equalizer.bypass) return false;
    for(int i=0;i<EQ_BANDS;i++) if(band_active(m,i)) return true;
    return m->equalizer.trimDB!=0;
}
static EQSection normalized(double b0,double b1,double b2,double a0,double a1,double a2) {
    return (EQSection){b0/a0,b1/a0,b2/a0,a1/a0,a2/a0};
}
// A cut may start with a real pole and then uses Butterworth pole pairs.
static EQFilter cut_design(double hz,bool highPass,int slope,double resonance) {
    EQFilter f={0};
    const double pi=3.141592653589793;
    double w=2*pi*hz/CR_RATE, c=cos(w), s=sin(w);
    int order=cut_order(slope);
    if(order%2) {
        double k=tan(w/2), b=highPass ? 1 : k;
        f.sections[f.count++]=normalized(b,highPass ? -b : b,0,1+k,k-1,0);
    }
    // Apply resonance once, to the highest-Q pair. The other pairs set the roll-off.
    for(int k=order/2-1;k>=0;k--) {
        double alpha=s*sin(pi*(2*k+1)/(2*order));
        if(k==0) alpha/=resonance;
        double b=(1+(highPass ? c : -c))/2;
        f.sections[f.count++]=normalized(b,highPass ? -2*b : 2*b,b,1+alpha,-2*c,1-alpha);
    }
    return f;
}
static bool filter_active(const CRMix *m) {
    if(m->dual.enabled)return m->dual.highOn || m->dual.lowOn;
    return m->filterHighPass || m->filterSlope!=0 || m->cutoff<17999 || m->resonance>0;
}
// Linearized characteristics of original analogue-inspired models. The nonlinear
// drive in the render path is intentionally not represented by a fixed response.
static EQFilter dual_design(CRDualFilter d,bool high) {
    if(!(high?d.highOn:d.lowOn))return (EQFilter){0};
    int slope=high?d.highSlope:d.lowSlope;
    double resonance=fmin(1,fmax(0,high?d.highRes:d.lowRes));
    double q=1+5*resonance;
    switch(d.model) {
        case 1:slope=12;q=1+7*resonance;break;
        case 2:slope=12;q=1+4*resonance;break;
        case 3:slope=high?12:24;q=1+3*resonance;break;
        case 4:slope=12;q=1+2.5*resonance;break;
        case 5:slope=high?12:18;q=1+5*resonance;break;
        default:break;
    }
    return cut_design(fmin(20000,fmax(20,high?d.highHz:d.lowHz)),high,slope,q);
}
static EQFilter rack_filter_design(const CRMix *m) {
    if(m->dual.enabled)return dual_design(m->dual,true);
    if(!filter_active(m)) return (EQFilter){0};
    // Match the original two-pole filter's Q range, including existing automation.
    double q=.707+4*fmin(1,fmax(0,m->resonance));
    return cut_design(fmin(18000,fmax(40,m->cutoff)),m->filterHighPass,m->filterSlope,q*sqrt(2.));
}
static EQFilter eq_design(const CRMix *m,int band) {
    EQFilter f={0};
    if(!band_active(m,band)) return f;
    bool cut=band>=4, highPass=band==4;
    CREQBand spec=cut ? (CREQBand){0} : m->equalizer.bands[band];
    double hz=cut ? (highPass ? m->highPass : m->lowPass) : (spec.hz>0 ? spec.hz : 100*(1<<(2*band)));
    const double pi=3.141592653589793;
    double w=2*pi*fmin(20000,fmax(20,hz))/CR_RATE, c=cos(w), s=sin(w);
    if(cut) return cut_design(fmin(20000,fmax(20,hz)),highPass,
                              highPass ? m->equalizer.highPassSlope : m->equalizer.lowPassSlope,1);
    double q=spec.q>0 ? fmax(.1,fmin(18,spec.q)) : .8;
    double a=pow(10,fmin(24,fmax(-24,m->eq[band]))/40), alpha=s/(2*q);
    EQSection section;
    switch(spec.shape) {
        case 1: case 2: {
            // RBJ shelves with Q controlling the transition/resonance.
            double sign=spec.shape==2 ? 1 : -1, t=2*sqrt(a)*alpha;
            double u=a+1+sign*(a-1)*c, v=a+1-sign*(a-1)*c;
            section=normalized(a*(u+t),-2*sign*a*((a-1)+sign*(a+1)*c),a*(u-t),
                               v+t,2*sign*((a-1)-sign*(a+1)*c),v-t);
            break;
        }
        case 3: section=normalized(1,-2*c,1,1+alpha,-2*c,1-alpha); break;
        default: section=normalized(1+alpha*a,-2*c,1-alpha*a,1+alpha/a,-2*c,1-alpha/a);
    }
    f.sections[0]=section; f.count=1;
    return f;
}
static void eq_update(EQState *state,const CRMix *old,const CRMix *m) {
    if(state->gain!=0 && !memcmp(old->eq,m->eq,sizeof(m->eq)) &&
       old->highPass==m->highPass && old->lowPass==m->lowPass &&
       !memcmp(&old->equalizer,&m->equalizer,sizeof(m->equalizer))) return;
    state->count=0;
    state->gain=m->equalizer.bypass ? 1 : pow(10,fmin(12,fmax(-12,m->equalizer.trimDB))/20);
    for(int i=0;i<EQ_BANDS;i++) {
        EQFilter next=eq_design(m,i);
        if(next.count!=state->filters[i].count || eq_shape(m,i)!=eq_shape(old,i) ||
           (i==4 && old->equalizer.highPassSlope!=m->equalizer.highPassSlope) ||
           (i==5 && old->equalizer.lowPassSlope!=m->equalizer.lowPassSlope))
            memset(state->z[i],0,sizeof(state->z[i]));
        state->filters[i]=next;
        if(next.count) state->active[state->count++]=i;
    }
}
static inline double filter_process(const EQFilter *filter,double z[][2][2],int ch,double x) {
    for(int k=0;k<filter->count;k++) {
        const EQSection *b=&filter->sections[k];
        double *state=z[k][ch], y=b->b0*x+state[0];
        state[0]=b->b1*x-b->a1*y+state[1];
        state[1]=b->b2*x-b->a2*y;
        x=y;
    }
    return x;
}
static inline float eq_process(EQState *state,int ch,float input) {
    double x=input;
    for(int n=0;n<state->count;n++) {
        int i=state->active[n];
        x=filter_process(&state->filters[i],state->z[i],ch,x);
    }
    return (float)(x*state->gain);
}
static double response_at(const EQFilter *filters,int count,double db,double hz) {
    double w=2*3.141592653589793*hz/CR_RATE;
    double c=cos(w),s=sin(w),c2=cos(2*w),s2=sin(2*w);
    for(int i=0;i<count;i++) for(int k=0;k<filters[i].count;k++) {
        EQSection b=filters[i].sections[k];
        double num=hypot(b.b0+b.b1*c+b.b2*c2,b.b1*s+b.b2*s2);
        double den=hypot(1+b.a1*c+b.a2*c2,b.a1*s+b.a2*s2);
        db+=20*log10(fmax(1e-15,num/den));
    }
    return db;
}
static double response_filters(const CRMix *m,bool graphic,EQFilter filters[EQ_BANDS]) {
    if(m->bypassMask&(graphic?CR_BYPASS_EQ:CR_BYPASS_FILTER)) {
        memset(filters,0,EQ_BANDS*sizeof(*filters));return 0;
    }
    if(!graphic) {
        filters[0]=rack_filter_design(m);
        filters[1]=m->dual.enabled?dual_design(m->dual,false):(EQFilter){0};
        return 0;
    }
    for(int i=0;i<EQ_BANDS;i++) filters[i]=eq_design(m,i);
    return m->equalizer.bypass ? 0 : fmin(12,fmax(-12,m->equalizer.trimDB));
}
double cr_response(CRMix m,bool graphic,double hz) {
    EQFilter filters[EQ_BANDS];
    double trim=response_filters(&m,graphic,filters);
    return response_at(filters,graphic ? EQ_BANDS : 2,trim,hz);
}
void cr_response_curve(CRMix m,bool graphic,float *db,int count) {
    if(!db || count<2) return;
    EQFilter filters[EQ_BANDS];
    double trim=response_filters(&m,graphic,filters);
    for(int i=0;i<count;i++)
        db[i]=(float)response_at(filters,graphic ? EQ_BANDS : 2,trim,20*pow(1000.,(double)i/(count-1)));
}
