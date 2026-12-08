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
static EQFilter eq_design(const CRMix *m,int band) {
    EQFilter f={0};
    if(!band_active(m,band)) return f;
    bool cut=band>=4, highPass=band==4;
    CREQBand spec=cut ? (CREQBand){0} : m->equalizer.bands[band];
    double hz=cut ? (highPass ? m->highPass : m->lowPass) : (spec.hz>0 ? spec.hz : 100*(1<<(2*band)));
    const double pi=3.141592653589793;
    double w=2*pi*fmin(20000,fmax(20,hz))/CR_RATE, c=cos(w), s=sin(w);
    if(cut) {
        int order=cut_order(highPass ? m->equalizer.highPassSlope : m->equalizer.lowPassSlope);
        if(order%2) {
            double k=tan(w/2), b=highPass ? 1 : k;
            f.sections[f.count++]=normalized(b,highPass ? -b : b,0,1+k,k-1,0);
        }
        // Butterworth poles, lowest Q first to keep internal levels bounded.
        for(int k=order/2-1;k>=0;k--) {
            double alpha=s*sin(pi*(2*k+1)/(2*order));
            double b=(1+(highPass ? c : -c))/2;
            f.sections[f.count++]=normalized(b,highPass ? -2*b : 2*b,b,1+alpha,-2*c,1-alpha);
        }
        return f;
    }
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
static inline float eq_process(EQState *state,int ch,float input) {
    double x=input;
    for(int n=0;n<state->count;n++) {
        int i=state->active[n];
        for(int k=0;k<state->filters[i].count;k++) {
            const EQSection *b=&state->filters[i].sections[k];
            double *z=state->z[i][k][ch], y=b->b0*x+z[0];
            z[0]=b->b1*x-b->a1*y+z[1]; z[1]=b->b2*x-b->a2*y; x=y;
        }
    }
    return (float)(x*state->gain);
}
static double response_at(const CRMix *m,const EQFilter *filters,double hz) {
    double w=2*3.141592653589793*hz/CR_RATE;
    if(!filters) {
        if(m->cutoff>=17999 && m->resonance==0) return 0;
        double r=tan(w/2)/tan(3.141592653589793*m->cutoff/CR_RATE);
        return -20*log10(hypot(1-r*r,r/(.707+4*m->resonance)));
    }
    double db=m->equalizer.bypass ? 0 : fmin(12,fmax(-12,m->equalizer.trimDB));
    double c=cos(w),s=sin(w),c2=cos(2*w),s2=sin(2*w);
    for(int i=0;i<EQ_BANDS;i++) for(int k=0;k<filters[i].count;k++) {
        EQSection b=filters[i].sections[k];
        double num=hypot(b.b0+b.b1*c+b.b2*c2,b.b1*s+b.b2*s2);
        double den=hypot(1+b.a1*c+b.a2*c2,b.a1*s+b.a2*s2);
        db+=20*log10(fmax(1e-15,num/den));
    }
    return db;
}
double cr_response(CRMix m,bool graphic,double hz) {
    EQFilter filters[EQ_BANDS];
    if(graphic) for(int i=0;i<EQ_BANDS;i++) filters[i]=eq_design(&m,i);
    return response_at(&m,graphic ? filters : NULL,hz);
}
void cr_response_curve(CRMix m,bool graphic,float *db,int count) {
    if(!db || count<2) return;
    EQFilter filters[EQ_BANDS];
    if(graphic) for(int i=0;i<EQ_BANDS;i++) filters[i]=eq_design(&m,i);
    for(int i=0;i<count;i++) db[i]=(float)response_at(&m,graphic ? filters : NULL,20*pow(1000.,(double)i/(count-1)));
}
