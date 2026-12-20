#include "../AudioCore/ChopAudio.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { N = 88200 };
static float src[N*2], left[N], right[N];
static double energy(const float *data, int from, int to) {
    double sum=0; for (int i=from;i<to;i++) { assert(isfinite(data[i])); sum+=data[i]*data[i]; } return sum;
}
static void effect_signal(CRMix mix,const float *signal,int frames,float *l,float *r) {
    CREngine *e=cr_create();assert(e);assert(cr_mix(e,mix));
    for(int at=0;at<frames;at+=CR_BLOCK) {
        int n=frames-at<CR_BLOCK?frames-at:CR_BLOCK;
        cr_begin_block(e,l+at,r+at,n);
        for(int j=0;j<n;j++) {l[at+j]=signal[at+j];r[at+j]=signal[at+j]*.5f;}
        cr_process_master(e,l+at,r+at,n);
    }
    cr_destroy(e);
}
static void rack_preview_output_test(void) {
    CREngine *e=cr_create();assert(e);
    static float wave[8192],l[1024],r[1024];
    for(int i=0;i<8192;i++)wave[i]=.4f;
    assert(cr_load(e,0,wave,4096));
    CRMix clean={.cutoff=18000};
    assert(cr_group(e,0,true,true,.5f,clean,true));
    assert(cr_pad(e,16,(CRPad){.clip=0,.end=4096,.level=.5f,.busPlusOne=1}));
    assert(cr_pad(e,31,(CRPad){.clip=0,.end=4096,.level=.75f,.busPlusOne=1}));
    CRTrackEvent hit={.strip=16,.clip=0,.start=0,.end=4096,.note=0,.token=-2,.velocity=.8f,.durationRatio=1};
    assert(cr_track_hit(e,hit));cr_render(e,l,r,1024);
    assert(fabsf(l[64]-.08f)<.0001f && fabsf(r[64]-.08f)<.0001f);
    for(int i=0;i<5;i++)cr_render(e,l,r,1024);
    hit.strip=31;hit.note=15;hit.token=-3;
    assert(cr_track_hit(e,hit));cr_render(e,l,r,1024);
    assert(fabsf(l[64]-.12f)<.0001f);
    for(int i=0;i<5;i++)cr_render(e,l,r,1024);
    hit.frame=0;hit.token=1;hit.chancePlusOne=101;
    CRTrackEvent release=hit;release.frame=4096;release.release=true;release.clip=-1;
    CRTrackEvent events[]={hit,release};
    assert(cr_timeline_set(e,events,2,8192,true));
    assert(cr_timeline_play(e));cr_render(e,l,r,1024);
    assert(fabsf(l[64]-.12f)<.0001f);
    assert(cr_group(e,0,true,false,.5f,clean,false));cr_render(e,l,r,1024);
    assert(energy(l,0,1024)==0);
    cr_destroy(e);
}
static void effect_order_tests(void) {
    static float signal[N],a[N],b[N],c[N],d[N];
    CRMix mix={.cutoff=18000,.compression=1,.drive=.8f,
        .compressor={.enabled=true,.threshold=-24,.ratio=8,.attackMS=1,.releaseMS=40}};
    for(int i=0;i<8192;i++)signal[i]=.45f*sinf(2*3.14159265f*440*i/CR_RATE);
    effect_signal(mix,signal,8192,a,b);
    const int legacy[11]={0,1,2,3,4,5,6,8,9,10,11};
    for(int i=0;i<11;i++)mix.effectOrder|=(uint64_t)(legacy[i]+1)<<(4*i);
    effect_signal(mix,signal,8192,c,d);
    for(int i=0;i<8192;i++)assert(a[i]==c[i] && b[i]==d[i]);
    // Duplicate stage ID: defensively fall back to legacy processing.
    mix.effectOrder=(mix.effectOrder&~UINT64_C(15))|2;
    effect_signal(mix,signal,8192,c,d);
    for(int i=0;i<8192;i++)assert(a[i]==c[i] && b[i]==d[i]);
    // Saturation first, compressor second. The compressor must now receive the
    // saturation output; the result must differ from the original order.
    mix.effectOrder=(mix.effectOrder&~UINT64_C(255))|UINT64_C(0x12);
    effect_signal(mix,signal,8192,c,d);
    double difference=0;
    for(int i=0;i<8192;i++)difference+=fabsf(a[i]-c[i]);
    assert(difference>1);
    // Bypass remains independent of position. Live taps identify the processor,
    // and the compressor input equals saturation output in the new order.
    CREngine *engine=cr_create();assert(engine);
    assert(cr_mix(engine,mix));cr_scope_select(engine,64);
    for(int at=0;at<8192;at+=CR_BLOCK) {
        cr_begin_block(engine,c+at,d+at,CR_BLOCK);
        for(int i=0;i<CR_BLOCK;i++){c[at+i]=signal[at+i];d[at+i]=signal[at+i]*.5f;}
        cr_process_master(engine,c+at,d+at,CR_BLOCK);
    }
    CRWaveBin comp[64],sat[64];
    int n=cr_scope_read(engine,64,0,comp,64);assert(n>0);
    assert(cr_scope_read(engine,64,1,sat,64)==n);
    for(int i=0;i<n;i++)assert(comp[i].inLow==sat[i].outLow && comp[i].inHigh==sat[i].outHigh);
    cr_destroy(engine);
    // Independent track and bus racks must use the same new order.
    static float stereo[8192*2];
    for(int i=0;i<8192;i++){stereo[2*i]=signal[i];stereo[2*i+1]=signal[i]*.5f;}
    for(int bus=0;bus<2;bus++) {
        for(int custom=0;custom<2;custom++) {
            CRMix fx=mix;if(!custom)fx.effectOrder=0;
            CREngine *q=cr_create();assert(q);
            assert(cr_load(q,0,stereo,8192));
            assert(cr_pad(q,0,(CRPad){.clip=0,.end=8192,.level=1,.busPlusOne=bus}));
            if(bus)assert(cr_group(q,0,true,true,1,fx,true));
            else assert(cr_pad_fx(q,0,fx));
            assert(cr_hit(q,0,1));
            cr_render(q,custom?c:a,custom?d:b,8192);
            cr_destroy(q);
        }
        difference=0;
        for(int i=0;i<8192;i++)difference+=fabsf(a[i]-c[i]);
        assert(difference>1);
    }
    mix.bypassMask=CR_BYPASS_COMP|CR_BYPASS_SAT;
    effect_signal(mix,signal,8192,c,d);
    for(int i=0;i<8192;i++)assert(c[i]==signal[i]);
}
static void advanced_effect_tests(void) {
    static float signal[N],a[N],b[N],c[N],d[N];
    CRMix mix={.cutoff=18000,.compression=1,
        .compressor={.enabled=true,.threshold=-18,.ratio=4,.attackMS=10,.releaseMS=120,.kneeDB=6}};
    for(int i=0;i<N;i++) signal[i]=i<CR_RATE ? .5f : .01f;
    effect_signal(mix,signal,N,a,b);
    assert(fabsf(a[CR_RATE-1]-cr_transfer(mix,0,.5f))<.0001f);
    assert(fabsf(b[CR_RATE-1]*2-a[CR_RATE-1])<.0001f); // Stereo detector linking.
    mix.compressor.attackMS=100;effect_signal(mix,signal,N,c,d);
    assert(c[441]>a[441]*1.5f);
    mix.compressor.attackMS=10;mix.compressor.releaseMS=20;effect_signal(mix,signal,N,c,d);
    assert(c[CR_RATE+2205]>a[CR_RATE+2205]*1.2f);
    mix.compressor.makeupDB=6;effect_signal(mix,signal,N,c,d);
    assert(fabsf(c[CR_RATE-1]/a[CR_RATE-1]-powf(10,.3f))<.001f);
    float knee=powf(10,-18.f/20);
    assert(cr_transfer(mix,0,knee)<knee*powf(10,.3f));
    mix.compression=0;effect_signal(mix,signal,N,c,d);
    for(int i=0;i<N;i++) assert(c[i]==signal[i]);

    mix=(CRMix){.cutoff=18000,.crush=1,
        .crusher={.enabled=true,.bits=4,.rate=44100,.driveDB=0,.cutoff=20000}};
    for(int i=0;i<N;i++) signal[i]=.31f;
    effect_signal(mix,signal,4096,a,b);
    assert(fabsf(a[4000]-.25f)<1e-5f);
    mix.crusher.bits=12;effect_signal(mix,signal,4096,c,d);
    assert(fabsf(c[4000]-.31f)<.001f && fabsf(c[4000]-a[4000])>.05f);
    mix.crusher.driveDB=6;effect_signal(mix,signal,4096,c,d);
    assert(c[4000]>.60f);
    for(int i=0;i<N;i++) signal[i]=.4f*sinf(2*3.14159265f*997*i/CR_RATE);
    mix.crusher.driveDB=0;mix.crusher.rate=713;effect_signal(mix,signal,N,a,b);
    assert(energy(a,CR_RATE,N)>1); // A fractional hold clock must never freeze.
    mix.crusher.rate=44100;effect_signal(mix,signal,N,c,d);
    double difference=0;for(int i=100;i<N;i++) difference+=(a[i]-c[i])*(a[i]-c[i]);
    assert(difference>100);
    mix.crusher.cutoff=200;effect_signal(mix,signal,N,a,b);
    assert(energy(a,CR_RATE,N)<energy(c,CR_RATE,N)*.1);
    mix.crush=0;effect_signal(mix,signal,N,a,b);
    for(int i=0;i<N;i++) assert(a[i]==signal[i]);

    memset(signal,0,sizeof(signal));signal[0]=.5f;
    mix=(CRMix){.cutoff=18000,.reverb=1,
        .room={.enabled=true,.decay=.4f,.preDelayMS=0,.size=1,.damping=18000,.lowCut=20,.width=1}};
    effect_signal(mix,signal,N,a,b);
    assert(energy(a,0,1116)==0 && energy(a,1116,6000)>0);
    mix.room.preDelayMS=100;effect_signal(mix,signal,N,c,d);
    assert(energy(c,0,5526)==0);
    for(int i=0;i<N-4410;i++) assert(fabsf(a[i]-c[i+4410])<1e-6f);
    mix.room.preDelayMS=0;mix.room.decay=4;effect_signal(mix,signal,N,c,d);
    assert(energy(c,22050,44100)>energy(a,22050,44100)*10);
    mix.room.width=0;effect_signal(mix,signal,N,c,d);
    for(int i=0;i<N;i++) assert(c[i]==d[i] && isfinite(c[i]) && fabsf(c[i])<1);
    mix.room.size=.5f;effect_signal(mix,signal,N,c,d);
    assert(energy(c,0,558)==0 && energy(c,558,1116)>0);
    mix.room.damping=500;mix.room.lowCut=1000;effect_signal(mix,signal,N,a,b);
    assert(energy(a,0,N)<energy(c,0,N));
    mix.reverb=0;effect_signal(mix,signal,N,a,b);
    for(int i=0;i<N;i++) assert(a[i]==signal[i]);
    puts("Advanced FX passed: compression timing/knee/makeup/linking, crusher rate/depth/filter, reverb delay/decay/size/width/damping, dry bypass.");
}

static void resonant_filter_tests(void) {
    CREngine *e=cr_create(); assert(e);
    const double pi=3.141592653589793;
    const int slopes[]={6,12,18,24,30,36,48,72,96};
    for(int hp=0;hp<=1;hp++) for(size_t i=0;i<sizeof(slopes)/sizeof(slopes[0]);i++) {
        CRMix m={.cutoff=1000,.filterHighPass=hp,.filterSlope=slopes[i]};
        double hz=hp ? 500 : 2000;
        double ratio=tan(pi*hz/CR_RATE)/tan(pi*m.cutoff/CR_RATE);
        if(hp) ratio=1/ratio;
        double expected=-10*log10(1+pow(ratio,slopes[i]/3.));
        assert(fabs(cr_response(m,false,hz)-expected)<.01);
        assert(fabs(cr_response(m,false,hp ? 5000 : 200))<.2);
        assert(fabs(cr_response(m,true,hz))<1e-9); // Independent of the parametric EQ.
        double atCutoff=cr_response(m,false,m.cutoff);
        m.resonance=.45f;
        assert(cr_response(m,false,m.cutoff)-atCutoff>(slopes[i]==6 ? -1e-9 : 10));
        // Measure stereo tones at cutoff and in the stop band against the plotted response.
        for(int tone=0;tone<2;tone++) {
            double frequency=tone==0 ? hz : m.cutoff;
            assert(cr_mix(e,m));
            for(int block=0;block<12;block++) {
                cr_begin_block(e,left,right,882);
                for(int j=0;j<882;j++) {
                    left[j]=.05f*(float)sin(2*pi*frequency*(882*block+j)/CR_RATE);
                    right[j]=-left[j]/2;
                }
                cr_process_master(e,left,right,882);
            }
            double measured=10*log10(energy(left,0,882)/(.05*.05*441));
            assert(fabs(measured-cr_response(m,false,frequency))<.01);
            assert(fabs(energy(right,0,882)/energy(left,0,882)-.25)<.0001);
        }
    }
    CRMix legacy={.cutoff=830,.resonance=.23f};
    double r=tan(pi*1500/CR_RATE)/tan(pi*legacy.cutoff/CR_RATE);
    assert(fabs(cr_response(legacy,false,1500)+20*log10(hypot(1-r*r,r/(.707+4*legacy.resonance))))<.00001);
    legacy.cutoff=18000; legacy.resonance=0;
    assert(cr_response(legacy,false,200)==0);
    legacy.filterHighPass=true;
    assert(cr_response(legacy,false,200)<-70);
    cr_destroy(e);
    puts("Resonant filter passed: high-pass and low-pass audio, nine slopes, stereo, resonance and legacy response.");
}

static void mastering_eq_tests(void) {
    CREngine *e=cr_create(); assert(e);
    cr_scope_select(e,64);
    int slopes[]={6,12,18,24,30,36,48,72,96};
    const double pi=3.141592653589793;
    for(int cut=0;cut<2;cut++) for(int i=0;i<9;i++) {
        CRMix m={.cutoff=18000};
        if(cut) {m.lowPass=1000;m.equalizer.lowPassSlope=slopes[i];}
        else {m.highPass=1000;m.equalizer.highPassSlope=slopes[i];}
        assert(fabs(cr_response(m,true,1000)+3.0103)<.001);
        // Compare the measured audio against the Butterworth target independently of the graph.
        double hz=cut ? 2000 : 500, ratio=tan(pi*hz/CR_RATE)/tan(pi*1000/CR_RATE);
        if(!cut) ratio=1/ratio;
        double expected=-10*log10(1+pow(ratio,slopes[i]/3.0));
        assert(fabs(cr_response(m,true,hz)-expected)<.01);
        cr_mix(e,m);
        double dry=0,wet=0;
        for(int block=0;block<10;block++) {
            cr_begin_block(e,left,right,1024);
            for(int j=0;j<1024;j++) {
                float x=.25f*(float)sin(2*pi*hz*(block*1024+j)/CR_RATE);
                left[j]=x;right[j]=-x;
                if(block>=4) dry+=x*x;
            }
            cr_process_master(e,left,right,1024);
            if(block>=4) wet+=energy(left,0,1024);
        }
        assert(fabs(10*log10(wet/dry)-expected)<.05);
    }
    for(int shape=0;shape<4;shape++) {
        CRMix m={.cutoff=18000,.eq={6}};
        m.equalizer.bands[0]=(CREQBand){.hz=2500,.q=1.4f,.shape=shape};
        double gain=cr_response(m,true,2500);
        if(shape==0) assert(fabs(gain-6)<.001);
        if(shape==1 || shape==2) {
            assert(fabs(gain-3)<.001);
            assert(fabs(cr_response(m,true,shape==1 ? 20 : 20000)-6)<.02);
        }
        if(shape==3) {m.eq[0]=0;assert(cr_response(m,true,2500)<-160);}
        cr_mix(e,m);
        double dry=0,wet=0;
        for(int block=0;block<12;block++) {
            cr_begin_block(e,left,right,1024);
            for(int j=0;j<1024;j++) {
                float x=.1f*(float)sin(2*pi*1800*(block*1024+j)/CR_RATE);
                left[j]=x;right[j]=0;
                if(block>=4) dry+=x*x;
            }
            cr_process_master(e,left,right,1024);
            if(block>=4) wet+=energy(left,0,1024);
        }
        assert(fabs(10*log10(wet/dry)-cr_response(m,true,1800))<.02);
        m.equalizer.bands[0].bypass=true; m.equalizer.trimDB=-2;
        assert(fabs(cr_response(m,true,2500)+2)<.001);
        m.equalizer.bypass=true;assert(cr_response(m,true,2500)==0);
    }

    enum {COLUMNS=240};
    CRSpectrumBin bins[COLUMNS];
    // Bin-centred, opposite-polarity stereo signal must survive stereo analysis.
    double hz=96.*CR_RATE/4096;
    CRMix m={.cutoff=18000,.lowPass=500};
    m.equalizer.lowPassSlope=24;
    cr_mix(e,m);
    for(int block=0;block<16;block++) {
        cr_begin_block(e,left,right,1024);
        for(int j=0;j<1024;j++) {
            float x=.5f*(float)sin(2*pi*hz*(block*1024+j)/CR_RATE);
            left[j]=x;right[j]=-x;
        }
        cr_process_master(e,left,right,1024);
    }
    assert(cr_spectrum_read(e,64,4,bins,COLUMNS));
    int peak=0;
    for(int k=1;k<COLUMNS;k++) if(bins[k].before>bins[peak].before) peak=k;
    assert(fabs(20*pow(1000.,(double)peak/(COLUMNS-1))/hz-1)<.025);
    assert(fabs(bins[peak].before+6.0206)<.02);
    assert(fabs(bins[peak].after-bins[peak].before-cr_response(m,true,hz))<.02);
    assert(cr_spectrum_read(e,64,3,bins,COLUMNS));
    assert(fabs(bins[peak].after-bins[peak].before)<.001);
    assert(!cr_spectrum_read(e,63,4,bins,COLUMNS));
    // Actual shape spectra: constant half-gain must reduce the measured
    // opposite-polarity stereo input by 6 dB; serials must not repeat.
    m=(CRMix){.cutoff=18000,.shape={.mix=1,.beats=1}};
    for(int i=0;i<16;i++)m.shape.curve[i]=.5f;
    cr_mix(e,m);
    for(int block=0;block<16;block++) {
        cr_begin_block(e,left,right,1024);
        for(int j=0;j<1024;j++) {
            float x=.5f*(float)sin(2*pi*hz*(block*1024+j)/CR_RATE);
            left[j]=x;right[j]=-x;
        }
        cr_process_master(e,left,right,1024);
    }
    CRSpectrumBin shapeBins[64*40];float phases[64];uint64_t serial=0;
    int columns=cr_shape_spectrum_read(e,64,CR_RATE*.5,&serial,shapeBins,phases,40,64);
    assert(columns>0 && serial!=0);
    for(int c=0;c<columns;c++) {
        assert(phases[c]>=0 && phases[c]<1);
        int best=0;for(int j=1;j<40;j++)if(shapeBins[c*40+j].before>shapeBins[c*40+best].before)best=j;
        CRSpectrumBin bin=shapeBins[c*40+best];
        assert(bin.before>-20 && fabs(bin.after-bin.before+6.0206)<.05);
    }
    assert(cr_shape_spectrum_read(e,64,CR_RATE*.5,&serial,shapeBins,phases,40,64)==0);
    assert(cr_shape_spectrum_read(e,63,CR_RATE*.5,&serial,shapeBins,phases,40,64)==0);
    cr_scope_select(e,3);cr_render(e,left,right,1024);
    assert(!cr_spectrum_read(e,3,4,bins,COLUMNS));
    assert(!cr_spectrum_read(e,64,4,bins,COLUMNS));
    cr_render(e,left,right,4096);
    assert(cr_spectrum_read(e,3,4,bins,COLUMNS));
    for(int k=0;k<COLUMNS;k++) assert(bins[k].before<=-119.9f && bins[k].after<=-119.9f);
    cr_destroy(e);
    puts("Mastering EQ passed: all cut slopes, shelves, notch, trim, bypass and measured stereo pre/post spectra.");
}

static void chop_loop_tests(void) {
    CREngine *e=cr_create(); assert(e);
    float ramp[1024*2];
    for(int i=0;i<1024;i++) ramp[2*i]=ramp[2*i+1]=(float)i/4096;
    assert(cr_load(e,0,ramp,1024));
    CRPad p={.clip=0,.start=128,.end=384,.level=1,.loop=true,.gate=true};
    for(int reverse=0;reverse<=1;reverse++) {
        p.reverse=reverse;
        assert(cr_audition(e,p)); cr_render_sources(e,left,right,1024);
        assert(cr_audition_frame(e)==(reverse ? 128 : 383));
        for(int i=32;i<220;i++) {
            int frame=reverse ? 383-i : 128+i;
            assert(fabsf(left[512+i]-ramp[frame*2])<1e-6f);
        }
        assert(cr_stop_audition(e)); cr_render_sources(e,left,right,512);
        assert(cr_audition_frame(e)==-1 && energy(left,400,512)==0);
    }
    assert(cr_pad(e,0,p)); assert(cr_hit(e,0,1));
    assert(cr_audition(e,p)); cr_render_sources(e,left,right,512);
    assert(cr_stop_audition(e)); cr_render_sources(e,left,right,1024);
    assert(energy(left,512,1024)>0);
    assert(cr_release(e,0)); cr_render_sources(e,left,right,1024);
    assert(energy(left,512,1024)==0);
    cr_destroy(e);
    puts("Chop playback passed: forward/reverse wraps, release, playhead and independent preview stop.");
}

static void modulation_and_saturation_tests(void) {
    static float signal[8192],a[8192],b[8192],c[8192],d[8192];
    signal[0]=.25f;
    CRMix m={.cutoff=18000};
    effect_signal(m,signal,8192,a,b);
    assert(a[0]==.25f && energy(a,1,8192)==0);
    m.chorus=(CRModulation){.mix=.5f,.rate=.4f,.depth=3,.delayMS=15,.width=1};
    effect_signal(m,signal,8192,a,b);
    assert(energy(a,1,8192)>0 && energy(b,1,8192)>0);
    m.chorus.mix=0;m.flanger=(CRModulation){.mix=.5f,.rate=.2f,.depth=2,.delayMS=3,.feedback=.75f,.width=1};
    effect_signal(m,signal,8192,c,d);
    assert(energy(c,1,8192)>0 && energy(d,1,8192)>0);
    assert(memcmp(a,c,sizeof(a))!=0);
    m.flanger.mix=0;effect_signal(m,signal,8192,c,d);
    assert(c[0]==.25f && energy(c,1,8192)==0);
    for(int i=0;i<8192;i++)signal[i]=.1f*sinf(6.28318530718f*440*i/CR_RATE);
    m.drive=1;m.saturation=(CRSaturation){.enabled=true,.driveDB=18};
    for(int model=0;model<8;model++) {
        m.saturation.model=model;effect_signal(m,signal,8192,a,b);
        assert(energy(a,1000,8192)>0 && energy(b,1000,8192)>0);
        assert(isfinite(cr_transfer(m,1,.5f)));
    }
    m.saturation.model=2;m.drive=0;effect_signal(m,signal,8192,a,b);
    for(int i=0;i<8192;i++)assert(a[i]==signal[i]);
    puts("Separate chorus/flanger, eight saturation characters and dry bypass passed.");
}
static void bypass_tests(void) {
    static float signal[8192],a[8192],b[8192];
    for(int i=0;i<8192;i++)signal[i]=.2f*sinf(6.28318530718f*440*i/CR_RATE);
    CRMix m={.cutoff=2000,.resonance=.2f,.filterSlope=24,.drive=.8f,.compression=.7f,.crush=.3f,.delay=.4f,.reverb=.5f,.eq={4}};
    m.chorus=(CRModulation){.mix=.5f,.rate=.3f,.depth=2,.delayMS=12};
    m.flanger=(CRModulation){.mix=.5f,.rate=.2f,.depth=2,.delayMS=3,.feedback=.4f};
    m.bypassMask=CR_BYPASS_COMP|CR_BYPASS_SAT|CR_BYPASS_CRUSH|CR_BYPASS_FILTER|CR_BYPASS_EQ|CR_BYPASS_DELAY|CR_BYPASS_ROOM|CR_BYPASS_CHORUS|CR_BYPASS_FLANGER;
    effect_signal(m,signal,8192,a,b);
    for(int i=0;i<8192;i++){assert(a[i]==signal[i]);assert(b[i]==signal[i]*.5f);}
    assert(cr_response(m,true,400)==0 && cr_response(m,false,400)==0);
    m.bypassMask&=~CR_BYPASS_SAT;effect_signal(m,signal,8192,a,b);
    assert(memcmp(a,signal,sizeof(a))!=0);
    // The mask must win over a held performance control.
    CREngine *e=cr_create();assert(e);
    m.bypassMask|=CR_BYPASS_SAT;
    assert(cr_mix(e,m));assert(cr_perform(e,64,5,.95f));
    cr_begin_block(e,a,b,512);
    for(int i=0;i<512;i++)a[i]=b[i]=signal[i];
    cr_process_master(e,a,b,512);
    for(int i=0;i<512;i++)assert(a[i]==signal[i]);
    cr_destroy(e);
    puts("Bypass preserves dry audio and wins over modulation/automation.");
}
static void arrangement_tests(void) {
    CREngine *e=cr_create();assert(e);
    float sound[512];for(int i=0;i<512;i++)sound[i]=.4f;
    assert(cr_load(e,0,sound,256));
    assert(cr_pad(e,0,(CRPad){.clip=0,.end=256,.level=1}));
    assert(cr_pattern_beats(e,0,1));assert(cr_pattern_beats(e,1,1));
    assert(cr_row(e,0,0,1));assert(cr_row(e,1,0,1));
    float values[128];for(int i=0;i<128;i++)values[i]=NAN;
    values[0]=.25f;assert(cr_scene_automation(e,1,0,0,values));
    int32_t chain[]={0,1};
    assert(cr_arrange(e,chain,2));assert(cr_clock(e,120,0,0));assert(cr_transport(e,true));
    cr_render(e,left,right,22050);
    assert(cr_song_position(e)==0);assert(left[40]>.35f);
    cr_render(e,left,right,22050);
    assert(cr_song_position(e)==1);assert(fabsf(left[40]-.1f)<.001f);
    cr_render(e,left,right,512);assert(cr_song_position(e)==-1);assert(cr_step(e)==-1);
    cr_destroy(e);
    puts("Song scene transitions and scene-specific automation passed.");
}
static void creative_effect_tests(void) {
    static float signal[8192],a[8192],b[8192],c[8192],d[8192];
    CRMix m={.cutoff=18000};
    m.dual=(CRDualFilter){.enabled=true,.highOn=true,.lowOn=true,.highSlope=24,.lowSlope=24,.highHz=400,.lowHz=3000};
    assert(cr_response(m,false,100)<-30);assert(cr_response(m,false,1000)>-2);assert(cr_response(m,false,12000)<-40);
    for(int model=0;model<6;model++) {
        m.dual.model=model; m.dual.highRes=.8f;m.dual.lowRes=.8f;
        for(int i=0;i<8192;i++)signal[i]=.15f*sinf(6.2831853f*1000*i/CR_RATE);
        effect_signal(m,signal,8192,a,b);assert(energy(a,2000,8192)>0);
    }
    m.dual.highOn=m.dual.lowOn=false;
    m.phaser=(CRPhaser){.mix=.6f,.rate=.35f,.depth=.7f,.centre=900,.feedback=.6f,.width=1};
    effect_signal(m,signal,8192,a,b);
    assert(energy(a,2000,8192)>0 && memcmp(signal,a,sizeof(a))!=0);
    m.bypassMask=CR_BYPASS_PHASER;effect_signal(m,signal,8192,c,d);
    assert(memcmp(signal,c,sizeof(c))==0);
    m.phaser.mix=0;m.bypassMask=0;m.shape=(CRShape){.mix=1,.beats=1};
    effect_signal(m,signal,8192,a,b);assert(energy(a,2000,8192)<1e-6);
    for(int i=0;i<16;i++)m.shape.curve[i]=1;
    effect_signal(m,signal,8192,a,b);assert(memcmp(a,signal,sizeof(a))==0);
    puts("Dual-filter response and six model stability, phaser and drawable volume curve passed.");
}
static void render_production_synth(CRSynth synth,const int *notes,int count,float *out) {
    CREngine *q=cr_create();assert(q);
    CRPad p={.clip=-1,.level=.20f,.gate=true,.synth=synth};
    assert(cr_pad(q,0,p));
    for(int i=0;i<count;i++){
        CRTrackEvent event={.strip=0,.clip=-1,.token=i+1,.note=notes[i],.velocity=.8f,.durationRatio=1};
        assert(cr_track_hit(q,event));
    }
    cr_render(q,out,right,8192);
    for(int i=0;i<count;i++)assert(cr_track_release(q,0,i+1,notes[i]));
    cr_render(q,left,right,16384);
    assert(energy(left,15000,16384)<1e-4);
    cr_destroy(q);
}
static void classic_drum_tests(void) {
    // All 64 hits render deterministically and terminate cleanly. Compare
    // sound, not just peak level: the four kick tails and pitches must differ.
    const int kits[] = {808,909,707,12};
    const int hz[] = {50,51,68,58};
    static float hit[CR_RATE], again[CR_RATE];
    assert(!cr_classic_drum(808,0,NULL,CR_RATE));
    assert(!cr_classic_drum(808,16,hit,CR_RATE));
    assert(!cr_classic_drum(707,-1,hit,CR_RATE));
    assert(!cr_classic_drum(909,1,hit,0));
    assert(!cr_classic_drum(999,0,hit,CR_RATE));
    double tail[4];
    for(int k=0;k<4;k++) {
        double closed=0;
        for(int v=0;v<16;v++) {
            assert(cr_classic_drum(kits[k],v,hit,CR_RATE));
            assert(cr_classic_drum(kits[k],v,again,CR_RATE));
            assert(!memcmp(hit,again,sizeof(hit)));
            assert(hit[0]==0 && hit[CR_RATE-1]==0);
            assert(energy(hit,0,CR_RATE)>0.5);
            float peak=0;
            for(int i=0;i<CR_RATE;i++) peak=fmaxf(peak,fabsf(hit[i]));
            assert(peak>0.45f && peak<0.92f);
            if(v==0) {
                int crossings=0, first=0, last=0;
                bool armed=false; // ignore converter ringing near zero
                for(int i=CR_RATE/10;i<CR_RATE*3/10;i++) {
                    if(hit[i]<-0.001f) armed=true;
                    if(armed && hit[i]>0) {
                        armed=false;
                        if(!crossings) first=i;
                        crossings++; last=i;
                    }
                }
                assert(crossings>8);
                double f=(double)CR_RATE*(crossings-1)/(last-first);
                assert(fabs(f-hz[k])<2);
                tail[k]=energy(hit,CR_RATE/3,CR_RATE/2);
            }
            if(v==4) closed=energy(hit,CR_RATE/8,CR_RATE/4);
            if(v==5) assert(energy(hit,CR_RATE/8,CR_RATE/4)>20*closed);
        }
    }
    assert(tail[0]>5*tail[1] && tail[1]>tail[3] && tail[3]>tail[2]);
}

static int positive_crossings(const float *samples,int start,int end);
static void synth_motion_tests(void) {
    static float dry[8192], shaped[8192];
    CRSynth s={.enabled=true,.waveA=1,.attack=1,.decay=100,.sustain=1,.release=30,
               .cutoff=16000,.filterAttack=70};
    int a=69;
    render_production_synth(s,&a,1,dry);
    int base=positive_crossings(dry,3600,8000);
    assert(base>=43 && base<=45);
    s.pitchRise=12;
    render_production_synth(s,&a,1,shaped);
    assert(abs(positive_crossings(shaped,3600,8000)-2*base)<=2);
    s.pitchRise=-12;
    render_production_synth(s,&a,1,shaped);
    assert(abs(2*positive_crossings(shaped,3600,8000)-base)<=2);
    s.pitchRise=0;s.hammer=.95f;
    render_production_synth(s,&a,1,shaped);
    double diff=0;
    for(int i=0;i<8192;i++)diff+=fabsf(dry[i]-shaped[i]);
    assert(diff>4 && isfinite(diff));
    s.hammer=0;s.mode=2;s.ratio=3;s.index=3;
    render_production_synth(s,&a,1,dry);
    s.fmDecay=22;
    render_production_synth(s,&a,1,shaped);
    assert(positive_crossings(dry,3600,8000)>base*2);
    assert(abs(positive_crossings(shaped,3600,8000)-base)<=2);
    assert(energy(shaped,3500,8192)>1);
    puts("Pitch sweep intervals, strike layer, FM modulation decay and voice release passed.");
}

static void production_synth_tests(void) {
    static float reference[8192],other[8192],chord[8192],sum[8192];
    CRSynth s={.enabled=true,.mode=0,.waveA=1,.waveB=3,.pulseWidth=.5f,
        .attack=1,.decay=80,.sustain=.8f,.release=50,.cutoff=10000,.resonance=.1f,.voiceLimit=8};
    int note=48;
    render_production_synth(s,&note,1,reference);
    assert(energy(reference,1000,8192)>.1);
    for(int wave=2;wave<=5;wave++){
        s.waveA=wave;
        if(wave==5)s.pulseWidth=.27f;
        render_production_synth(s,&note,1,other);
        assert(energy(other,1000,8192)>.1);
        double difference=0;for(int i=1000;i<8192;i++)difference+=fabsf(other[i]-reference[i]);
        assert(difference>2);
    }
    s.waveA=3;s.waveB=4;s.oscMix=.35f;s.detuneCents=12;s.subLevel=.25f;s.noiseLevel=.1f;
    s.cutoff=1100;s.resonance=.6f;s.characterDrive=.3f;
    s.character=0;render_production_synth(s,&note,1,reference);
    for(int model=1;model<=3;model++){
        s.character=model;render_production_synth(s,&note,1,other);
        assert(energy(other,1000,8192)>.01);
        double difference=0;for(int i=1000;i<8192;i++)difference+=fabsf(other[i]-reference[i]);
        assert(difference>.5);
    }
    s.character=1;s.cutoff=400;s.envAmount=0;
    render_production_synth(s,&note,1,reference);
    s.envAmount=3;s.filterAttack=5;s.filterDecay=200;s.filterSustain=.2f;s.filterRelease=100;
    render_production_synth(s,&note,1,other);
    assert(energy(other,500,2500)>energy(reference,500,2500)*1.1);
    s=(CRSynth){.enabled=true,.mode=0,.waveA=1,.attack=1,.decay=80,.sustain=.8f,.release=50,
        .cutoff=12000,.resonance=.1f,.voiceLimit=4};
    int notes[]={48,52,55,60};
    memset(sum,0,sizeof(sum));
    for(int i=0;i<4;i++){
        render_production_synth(s,notes+i,1,other);
        for(int j=0;j<8192;j++)sum[j]+=other[j];
    }
    render_production_synth(s,notes,4,chord);
    for(int j=0;j<8192;j++)assert(fabsf(chord[j]-sum[j])<.0001f);
    s.voiceLimit=1;
    render_production_synth(s,notes,4,chord);
    render_production_synth(s,notes+3,1,reference);
    for(int j=0;j<8192;j++)assert(fabsf(chord[j]-reference[j])<.0001f);
    s.voiceLimit=8;s.waveA=5;s.pulseWidth=.05f;s.oscMix=.5f;s.waveB=3;
    s.resonance=1;s.characterDrive=1;s.envAmount=4;s.filterAttack=.5f;s.filterDecay=5;
    for(int model=0;model<=3;model++){
        s.character=model;
        render_production_synth(s,notes,4,chord);
        assert(energy(chord,0,8192)>0);
    }
    puts("Light Synth waveforms, characters, filter envelope and voice limits passed.");
}
static void synth_tests(void) {
    CREngine *e=cr_create();assert(e);
    CRPad p={.clip=-1,.level=.4f,.gate=true,.synth={.enabled=true,.note=48,.mode=1,.attack=1,.decay=50,.sustain=.7f,.release=30,.cutoff=6000,.harmonics={1,.3f,.1f}}};
    for(int mode=0;mode<4;mode++){
        p.synth.mode=mode;p.synth.ratio=2;p.synth.index=1.8f;p.synth.morph=.4f;
        assert(cr_pad(e,0,p));assert(cr_hit(e,0,1));cr_render(e,left,right,4096);
        assert(energy(left,500,4096)>1);
        assert(cr_release(e,0));cr_render(e,left,right,8192);
        assert(energy(left,7000,8192)<1e-5);
    }
    p.synth.mode=1;assert(cr_pad(e,0,p));
    assert(cr_keyboard(e,0,0,60,100));assert(cr_keyboard(e,0,0,64,100));cr_render(e,left,right,4096);
    assert(energy(left,1000,4096)>1);
    assert(cr_keyboard(e,0,0,60,0));assert(cr_keyboard(e,0,0,64,0));cr_render(e,left,right,8192);
    assert(energy(left,7000,8192)<1e-5);
    cr_destroy(e);puts("Native analogue, additive, FM and wavetable morph voices, polyphonic MIDI and release passed.");
}
static void true_peak_guard_tests(void) {
    enum {L=4096,DELAY=512};
    static float source[L],a[L+DELAY],b[L+DELAY],ref[L+DELAY];
    const double pi=3.141592653589793;
    for(int i=0;i<L;i++)source[i]=(float)(.98*sin(pi*.5*i+pi*.25));
    for(int mode=0;mode<3;mode++){
        CREngine *e=cr_create();assert(e);
        assert(cr_limiter_tp(e,true,0,-1,80,4<<mode,128));
        for(int at=0;at<L+DELAY;){
            int n=L+DELAY-at<239?L+DELAY-at:239;
            cr_begin_block(e,a+at,b+at,n);
            for(int j=0;j<n;j++)a[at+j]=b[at+j]=at+j<L?source[at+j]:0;
            cr_scale_output(e,a+at,b+at,n);at+=n;
        }
        assert(energy(a,0,DELAY)==0 && energy(a,DELAY,L+DELAY)>1);
        for(int i=DELAY;i<L+DELAY;i++)assert(a[i]==b[i]);
        // Independent 128-tap Blackman-sinc estimate at 16x, including end context.
        double peak=0;
        for(int i=0;i<L;i++)for(int p=0;p<16;p++){
            double sum=0,norm=0;
            if(!p){peak=fmax(peak,fabs(a[DELAY+i]));continue;}
            for(int k=-63;k<=64;k++){
                double x=k-p/16.,w=.42+.5*cos(pi*x/64)+.08*cos(2*pi*x/64);
                double h=w*sin(pi*x)/(pi*x);norm+=h;
                int n=i+k;if(n>=0 && n<L)sum+=a[DELAY+n]*h;
            }
            peak=fmax(peak,fabs(sum/norm));
        }
        assert(20*log10(peak)<=-1.0);
        if(mode==0)memcpy(ref,a,sizeof(a));
        cr_destroy(e);
    }
    CREngine *e=cr_create();assert(e);assert(cr_limiter_tp(e,true,0,-1,80,4,128));
    for(int at=0;at<L+DELAY;){
        int n=L+DELAY-at<CR_BLOCK?L+DELAY-at:CR_BLOCK;
        cr_begin_block(e,a+at,b+at,n);
        for(int j=0;j<n;j++)a[at+j]=b[at+j]=at+j<L?source[at+j]:0;
        cr_scale_output(e,a+at,b+at,n);at+=n;
    }
    assert(memcmp(ref,a,sizeof(a))==0);
    cr_destroy(e);
    puts("4x/8x/16x reconstruction guard, independent 16x peak estimate, latency and block invariance passed.");
}
static void multiband_tests(void) {
    enum {L=8192};static float x[L],a[L],b[L],c[L],d[L];
    const double pi=3.141592653589793;
    CRMix m={.cutoff=18000,.drive=1,.saturation={.enabled=true,.multiband=true,.lowCrossover=180,.highCrossover=4000}};
    for(int i=0;i<L;i++)x[i]=(float)(.15*sin(2*pi*1000*i/CR_RATE));
    effect_signal(m,x,L,a,b);
    // With band wet mixes at zero, the phase-aligned split must sum flat in magnitude.
    double ratio=energy(a,4096,L)/energy(x,4096,L);assert(ratio>.97 && ratio<1.03);
    m.saturation.bands[1]=(CRSatBand){.model=4,.driveDB=24,.mix=1};
    effect_signal(m,x,L,c,d);
    assert(energy(c,4096,L)>energy(a,4096,L)*2);
    m.bypassMask=CR_BYPASS_SAT;effect_signal(m,x,L,c,d);
    assert(memcmp(x,c,sizeof(x))==0);
    puts("Three-band LR4 crossover reconstruction, independent band drive and bypass passed.");
}
static void independent_timeline_tests(void) {
    CREngine *e=cr_create();assert(e);
    float sample[1024];for(int i=0;i<1024;i++)sample[i]=.4f;
    assert(cr_load(e,0,sample,512));
    for(int i=0;i<7;i++)assert(cr_pad(e,i,(CRPad){.clip=0,.end=512,.level=.2f}));
    CRTrackEvent events[8]={0};
    for(int i=0;i<7;i++)events[i]=(CRTrackEvent){.frame=i*1000,.strip=i,.token=i+1,.clip=0,.start=64,.end=320,.velocity=1,.durationRatio=1};
    events[7]=(CRTrackEvent){.frame=7800,.strip=6,.token=7,.clip=-1,.release=true};
    assert(cr_timeline_set(e,events,8,9000,false));assert(cr_timeline_play(e));
    cr_render(e,left,right,9000);
    for(int i=0;i<7;i++){assert(energy(left,i*1000+40,i*1000+200)>.5);assert(energy(left,i*1000+600,i*1000+900)<1e-7);}
    cr_render(e,left,right,64);assert(cr_timeline_frame(e)==-1);
    assert(cr_timeline_set(e,events,8,9000,true));assert(cr_timeline_play(e));
    cr_render(e,left,right,18000);
    assert(energy(left,9040,9200)>.5);
    cr_transport(e,false);cr_render(e,left,right,64);assert(cr_timeline_frame(e)==-1);
    cr_destroy(e);puts("Independent timeline: seven strips, absolute frame events, loop and stop passed.");
}
static void timeline_event_controls_tests(void) {
    CREngine *e=cr_create();assert(e);
    static float sound[4096];
    for(int i=0;i<4096;i++)sound[i]=.4f;
    assert(cr_load(e,0,sound,2048));
    assert(cr_pad(e,0,(CRPad){.clip=0,.end=2048,.level=.5f}));
    CRTrackEvent events[]={
        {.frame=0,.strip=0,.token=1,.clip=0,.start=0,.end=2048,.velocity=1,.durationRatio=1,.chancePlusOne=1},
        {.frame=512,.strip=0,.token=1,.clip=-1,.release=true},
        {.frame=2048,.strip=0,.token=2,.clip=0,.start=0,.end=2048,.velocity=.25f,.durationRatio=1,.chancePlusOne=101},
        {.frame=2304,.strip=0,.token=2,.clip=-1,.release=true},
        {.frame=4096,.strip=0,.token=3,.clip=0,.start=0,.end=2048,.velocity=1,.durationRatio=1,.chancePlusOne=101},
        {.frame=4352,.strip=0,.token=3,.clip=-1,.release=true}
    };
    assert(cr_timeline_set(e,events,6,8192,false));
    assert(cr_timeline_play_seeded(e,12345));
    cr_render(e,left,right,8192);
    assert(energy(left,0,2048)==0); // 0% never plays.
    assert(fabs(left[2100]-.05f)<1e-6 && fabs(left[4148]-.2f)<1e-6);
    assert(energy(left,3000,3900)<1e-8 && energy(left,5100,6000)<1e-8); // gate ends the sample.
    cr_render(e,left,right,64);
    CRTrackEvent loop[]={
        {.frame=0,.strip=0,.token=1,.clip=0,.start=0,.end=256,.velocity=1,.durationRatio=1,.chancePlusOne=51},
        {.frame=512,.strip=0,.token=1,.clip=-1,.release=true}
    };
    assert(cr_timeline_set(e,loop,2,1024,true));assert(cr_timeline_play_seeded(e,12345));
    cr_render(e,left,right,64*1024);
    int admitted=0;bool heard[64];
    for(int i=0;i<64;i++){heard[i]=energy(left,i*1024+40,i*1024+200)>1;admitted+=heard[i];}
    assert(admitted>12 && admitted<52); // intermediate probability rerolls on each pass.
    cr_transport(e,false);cr_render(e,left,right,1024);
    assert(cr_timeline_set(e,loop,2,1024,true));assert(cr_timeline_play_seeded(e,12345));
    for(int i=0;i<64;i++){cr_render(e,left,right,1024);assert((energy(left,40,200)>1)==heard[i]);}
    cr_transport(e,false);cr_render(e,left,right,1024);
    // A skipped AUv3 note's off event must not cancel an earlier sounding note of the same pitch.
    CRPad midi={.clip=-1,.midiNotePlusOne=61,.isolated=true,.level=1};
    assert(cr_pad(e,1,midi));
    CRTrackEvent overlap[]={
        {.frame=0,.strip=1,.token=11,.note=60,.clip=-1,.velocity=.5f,.chancePlusOne=101},
        {.frame=128,.strip=1,.token=12,.note=60,.clip=-1,.velocity=1,.chancePlusOne=1},
        {.frame=256,.strip=1,.token=12,.note=60,.clip=-1,.release=true},
        {.frame=512,.strip=1,.token=11,.note=60,.clip=-1,.release=true}
    };
    assert(cr_timeline_set(e,overlap,4,1024,false));assert(cr_timeline_play_seeded(e,1));
    cr_render(e,left,right,1024);
    const CRMidiEvent *midiEvents=cr_midi_events(e);
    int ons=0,offs=0;
    for(int i=0;i<cr_midi_count(e);i++){
        if(midiEvents[i].pad!=1)continue;
        if((midiEvents[i].status&0xf0)==0x90){ons++;assert(midiEvents[i].offset==0 && midiEvents[i].velocity==64);}
        if((midiEvents[i].status&0xf0)==0x80){offs++;assert(midiEvents[i].offset==512);}
    }
    assert(ons==1 && offs==1);
    cr_destroy(e);puts("Per-event gate, velocity, 0/50/100% chance, repeatable seed and safe skipped MIDI release passed.");
}
static void live_jam_switch_tests(void) {
    CREngine *e=cr_create();assert(e);
    float wave[1024];for(int i=0;i<1024;i++)wave[i]=.4f;
    assert(cr_load(e,0,wave,512));
    assert(cr_pad(e,0,(CRPad){.clip=0,.end=512,.level=.5f}));
    assert(cr_pad(e,1,(CRPad){.clip=0,.end=512,.level=.25f}));
    assert(cr_clock(e,120,0,0));
    CRTrackEvent first={.frame=0,.strip=0,.token=1,.clip=0,.start=0,.end=512,.velocity=1,.durationRatio=1,.chancePlusOne=101};
    CRTrackEvent next=first;next.strip=1;
    int64_t bar=CR_RATE*2;
    assert(cr_timeline_set(e,&first,1,2*bar,true));
    assert(cr_timeline_play(e));cr_render(e,left,right,1024);
    assert(fabsf(left[64]-.2f)<.0001f);
    assert(cr_timeline_queue(e,&first,1,bar));
    assert(cr_timeline_queue(e,&next,1,bar)); // most recent request wins
    assert(cr_timeline_pending(e));
    cr_render(e,left,right,(int)bar-1024);
    assert(cr_timeline_pending(e));
    cr_render(e,left,right,512);
    assert(!cr_timeline_pending(e));assert(fabsf(left[64]-.1f)<.0001f);
    assert(cr_timeline_frame(e)==512);
    assert(cr_timeline_queue(e,&first,1,bar));
    // Stop must not depend on spare space in the ordinary control queue.
    int queued=0;while(cr_output_level(e,1))queued++;
    assert(queued>100);
    cr_timeline_stop(e);cr_render(e,left,right,256);
    assert(!cr_timeline_pending(e));assert(cr_timeline_frame(e)==-1);
    cr_destroy(e);
    puts("Jam live bar switch, latest selection and priority stop passed.");
}
static void live_schedule_tests(void) {
    CREngine *e=cr_create();assert(e);
    float wave[4096];for(int i=0;i<2048;i++)wave[2*i]=wave[2*i+1]=i<256?.2f:.6f;
    assert(cr_load(e,0,wave,2048));
    assert(cr_pad(e,0,(CRPad){.clip=0,.end=2048,.level=.5f}));
    assert(cr_pad(e,1,(CRPad){.clip=-1,.midiNotePlusOne=61,.isolated=true,.level=1}));
    CRTrackEvent first[]={
        {.frame=0,.strip=0,.token=84,.clip=0,.end=2048,.velocity=1,.durationRatio=1},
        {.frame=0,.strip=1,.token=301,.note=60,.clip=-1,.velocity=1},
        {.frame=0,.strip=1,.token=777,.note=61,.clip=-1,.velocity=1},
        {.frame=1536,.strip=0,.token=84,.clip=-1,.release=true},
        {.frame=1536,.strip=1,.token=301,.note=60,.clip=-1,.release=true},
        {.frame=1536,.strip=1,.token=777,.note=61,.clip=-1,.release=true}};
    CRTrackEvent edit[]={
        first[0],first[1],
        {.frame=128,.strip=1,.token=520,.note=65,.clip=-1,.velocity=1},
        {.frame=320,.strip=1,.token=520,.note=65,.clip=-1,.release=true},
        {.frame=384,.strip=1,.token=6,.note=62,.clip=-1,.velocity=1},
        {.frame=448,.strip=1,.token=6,.note=62,.clip=-1,.release=true},
        {.frame=512,.strip=1,.token=301,.note=60,.clip=-1,.release=true},
        first[3]};
    for(int loop=0;loop<2;loop++) {
        assert(cr_clock(e,120,0,0));
        assert(cr_timeline_set(e,first,6,4096,loop!=0));assert(cr_timeline_play(e));
        cr_render(e,left,right,256);assert(cr_timeline_frame(e)==256);
        assert(!cr_queue_live_edit(e,cr_prepare_timeline(e,edit,8,4096,loop==0)));
        assert(!cr_queue_live_edit(e,cr_prepare_timeline(e,edit,7,4096,loop!=0)));
        assert(cr_queue_live_edit(e,cr_prepare_timeline(e,edit,8,4096,loop!=0)));
        cr_render(e,left,right,384);assert(cr_timeline_frame(e)==640);
        assert(fabsf(left[64]-.3f)<.0001f); // sample carried forward, no retrigger
        const CRMidiEvent *events=cr_midi_events(e);
        assert(cr_midi_count(e)==4); // no replay of the past note on key 65
        assert(events[0].note==61 && events[0].status==0x80 && events[0].offset==0);
        assert(events[1].note==62 && events[1].status==0x90 && events[1].offset==128);
        assert(events[2].note==62 && events[2].status==0x80 && events[2].offset==192);
        assert(events[3].note==60 && events[3].status==0x80 && events[3].offset==256);
        assert(cr_queue_tempo_edit(e,cr_prepare_timeline(e,NULL,0,8192,loop!=0),60));
        cr_render(e,left,right,512);assert(cr_timeline_frame(e)==1280+512);
        assert(energy(left,380,510)<1e-6); // deleted sample released
        if(loop) {
            assert(cr_queue_live_edit(e,cr_prepare_timeline(e,NULL,0,1024,true)));
            cr_render(e,left,right,64);assert(cr_timeline_frame(e)==1792%1024+64);
        }
        cr_timeline_stop(e);cr_render(e,left,right,64);assert(cr_timeline_frame(e)==-1);
    }
    cr_destroy(e);puts("Live schedule swaps preserve held notes, clock, edited gates and tempo.");
}
static void live_sound_edit_tests(void) {
    CREngine *e=cr_create();assert(e);
    float wave[1024];for(int i=0;i<512;i++){wave[i*2]=wave[i*2+1]=i<256?.2f:.6f;}
    assert(cr_load(e,0,wave,512));
    assert(cr_pad(e,0,(CRPad){.clip=0,.end=512,.level=.5f}));
    CRTrackEvent events[2]={
        {.frame=0,.strip=0,.token=1,.clip=0,.start=0,.end=512,.velocity=1,.durationRatio=1},
        {.frame=1024,.strip=0,.token=2,.clip=0,.start=0,.end=512,.velocity=1,.durationRatio=1}};
    for(int loop=0;loop<2;loop++) {
        assert(cr_timeline_set(e,events,2,2048,loop!=0));assert(cr_timeline_play(e));
        cr_render(e,left,right,256);
        assert(cr_timeline_frame(e)==256);
        assert(fabsf(left[64]-.1f)<.0001f);
        CRTrackEvent edited[2]={events[0],events[1]};edited[0].reverse=edited[1].reverse=true;
        CRPreparedTimeline *plan=cr_prepare_timeline(e,edited,2,2048,loop!=0);
        assert(plan && cr_queue_sound_edit(e,plan));assert(cr_sound_edit_pending(e));
        cr_render(e,left,right,1024);
        assert(cr_timeline_frame(e)==1280 && !cr_sound_edit_pending(e));
        // The already sounding hit retains its forward tail. Only the next
        // event plays the newly reversed sample, without a transport restart.
        assert(fabsf(left[64]-.3f)<.0001f);
        assert(fabsf(left[832]-.3f)<.0001f);
        cr_timeline_stop(e);cr_render(e,left,right,1024);
    }
    cr_destroy(e);puts("Live One Shot sound swaps preserve Song/Jam phase and affect subsequent triggers.");
}
static void long_echo_timing_tests(void) {
    // Verify the delay itself, not just the UI: impulses at the exact beat
    // offset on master, channel and bus, with tempo and free-time changes.
    for(int route=0;route<4;route++) {
        CREngine *e=cr_create();assert(e);
        int bpm=route==0?120:route==1?60:route==2?40:124;
        double beats=route==0?5:route==1?3:8;
        CRMix fx={.cutoff=18000,.delay=1,.echo={.enabled=true,.sync=route!=3,.beats=(float)beats,
            .timeMS=2500,.feedback=0,.lowCut=20,.highCut=18000}};
        assert(cr_clock(e,bpm,0,0));
        float sample[1024]={0};
        for(int i=0;i<128;i++){sample[2*i]=.5f;sample[2*i+1]=.5f;}
        assert(cr_load(e,0,sample,512));
        assert(cr_pad(e,0,(CRPad){.clip=0,.end=512,.level=1,.busPlusOne=route==2?1:0}));
        if(route==0 || route==3)assert(cr_mix(e,fx));
        else if(route==1)assert(cr_pad_fx(e,0,fx));
        else assert(cr_group(e,0,true,true,1,fx,true));
        assert(cr_hit(e,0,1));
        int expected=(int)llround(route==3?CR_RATE*2.5:CR_RATE*60.*beats/bpm);
        double before=0,at=0;
        for(int base=0;base<expected+512;base+=256){
            cr_render(e,left,right,256);
            for(int i=0;i<256;i++){
                double energy=(double)left[i]*left[i]+(double)right[i]*right[i];
                int f=base+i;
                if(f<expected)before+=energy;
                else if(f<expected+128)at+=energy;
            }
        }
        printf("Long delay route %d at %d BPM: expected %d frames, pre %.8f, echo %.8f\n",route,bpm,expected,before,at);
        assert(before<1e-6 && at>.001);
        cr_destroy(e);
    }
}
static void extended_delay_tests(void) {
    static float signal[N],a[N],b[N],c[N],d[N];
    memset(signal,0,sizeof(signal));signal[0]=.5f;
    CRMix m={.cutoff=18000,.delay=1,.echo={.enabled=true,.timeMS=50,.feedback=.6f,.lowCut=20,.highCut=18000}};
    effect_signal(m,signal,12000,a,b);
    assert(energy(a,0,2205)==0);
    assert(energy(a,2205,2400)>.01 && energy(a,4410,4600)>.001);
    m.echo.pingPong=true;
    effect_signal(m,signal,12000,c,d);
    assert(energy(c,2205,2300)>.001);
    assert(energy(d,2205,2300)==0);
    assert(energy(d,4410,4600)>.001);
    m.echo.sync=true;m.echo.beats=.25f;
    effect_signal(m,signal,12000,c,d); // 100 BPM default
    assert(energy(c,0,6615)==0 && energy(c,6615,6800)>.001);
    m.bypassMask=CR_BYPASS_DELAY;
    effect_signal(m,signal,12000,c,d);
    for(int i=0;i<12000;i++)assert(c[i]==signal[i]);
    puts("Advanced delay time, sync, feedback, ping pong and bypass passed.");
}
static void extended_limiter_tests(void) {
    CREngine *e=cr_create();assert(e);
    const float ceiling=powf(10,-6.f/20);
    assert(cr_limiter_advanced(e,true,0,-6,100,0,128,0,0,0,false));
    cr_begin_block(e,left,right,128);
    for(int i=0;i<128;i++){left[i]=.8f;right[i]=.2f;}
    cr_scale_output(e,left,right,128);
    assert(fabsf(left[100]-ceiling)<.0001f && fabsf(right[100]-.2f)<.0001f);
    assert(cr_limiter_advanced(e,true,0,-6,100,0,128,2,0,1,false));
    cr_begin_block(e,left,right,128);
    for(int i=0;i<128;i++){left[i]=.8f;right[i]=.2f;}
    cr_scale_output(e,left,right,128);
    assert(fabsf(right[100]-.2f*ceiling/.8f)<.0001f);
    assert(cr_limiter_monitor(e,2));cr_begin_block(e,left,right,128);
    for(int i=0;i<128;i++){left[i]=.8f;right[i]=.2f;}
    cr_scale_output(e,left,right,128);
    assert(fabsf(left[100]-(.8f-ceiling))<.0001f);
    assert(cr_limiter_monitor(e,0));
    cr_destroy(e);
    // Every recovery style must preserve the reconstruction-aware peak cap.
    for(int style=0;style<=4;style++){
        e=cr_create();assert(e);
        assert(cr_limiter_advanced(e,true,6,-1,100,4,128,style,20,1,false));
        for(int at=0;at<8192;at+=512){
            cr_begin_block(e,left,right,512);
            for(int i=0;i<512;i++){left[i]=.9f*sinf((float)(at+i)*.31f);right[i]=.65f*cosf((float)(at+i)*.23f);}
            cr_scale_output(e,left,right,512);
            for(int i=0;i<512;i++){
                assert(isfinite(left[i])&&isfinite(right[i]));
                assert(fabsf(left[i])<=.892f&&fabsf(right[i])<=.892f);
            }
        }
        cr_destroy(e);
    }
    puts("Advanced limiter linking, delta monitoring and guarded recovery styles passed.");
}
static int positive_crossings(const float *samples,int start,int end){
    int n=0;for(int i=start+1;i<end;i++)if(samples[i-1]<=0 && samples[i]>0)n++;
    return n;
}
static void synth_performance_tests(void) {
    CREngine *e=cr_create();assert(e);
    CRPad p={.clip=-1,.level=.3f,.gate=true,.synth={.enabled=true,.mode=0,.waveA=1,.waveB=3,.waveC=4,
        .pulseWidth=.5f,.attack=1,.decay=10,.sustain=1,.release=50,.cutoff=15000,.voiceLimit=8,.lfoRate=5,.wheelTarget=3,.wheelAmount=1}};
    assert(cr_pad(e,0,p));assert(cr_keyboard(e,0,0,69,127));
    cr_render(e,left,right,8192);
    int straight=positive_crossings(left,1000,8192);assert(straight>60&&straight<80);
    cr_synth_perform(e,0,12,0);cr_render(e,left,right,8192);
    int bent=positive_crossings(left,1000,8192);assert(abs(bent-2*straight)<4);
    cr_synth_perform(e,0,0,0);cr_render(e,left,right,8192);
    int centered=positive_crossings(left,1000,8192);assert(abs(centered-straight)<3);
    double baseEnergy=energy(left,1000,8192);
    cr_synth_perform(e,0,0,1);cr_render(e,left,right,8192);
    assert(fabs(energy(left,1000,8192)-baseEnergy)>0.1);
    cr_synth_perform(e,0,0,0);
    assert(cr_keyboard(e,0,0,69,0));cr_render(e,left,right,8192);
    assert(energy(left,7000,8192)<1e-5);
    p.synth.oscMixC=.5f;p.synth.oscTuneC=-12;
    assert(cr_pad(e,0,p));assert(cr_keyboard(e,0,0,69,127));cr_render(e,left,right,8192);
    assert(energy(left,1000,8192)>1);
    cr_destroy(e);puts("Native synth live pitch bend, assignable rocker and third oscillator passed.");
}
static void selected_chop_fit_tests(void) {
    CREngine *e=cr_create();assert(e);
    enum {SOURCE=16000,BEGIN=800,END=11825,FIT=44100};
    static float wave[SOURCE*2];
    for(int i=0;i<SOURCE;i++){
        float x=i>=BEGIN && i<END?.35f*sinf((i-BEGIN)*2*3.141592653589793*440/CR_RATE):.9f;
        wave[2*i]=wave[2*i+1]=x;
    }
    assert(cr_load(e,0,wave,SOURCE));
    // Preview never reads the unrelated audio before or after the selection.
    CRPad p={.clip=0,.start=BEGIN,.end=END,.level=.6f};
    assert(cr_audition(e,p));cr_render(e,left,right,1024);
    int pos=cr_audition_frame(e);assert(pos>=BEGIN&&pos<END);
    for(int i=64;i<1024;i++)assert(fabsf(left[i])<.211f);
    assert(cr_stop_audition(e));cr_render(e,left,right,512);
    assert(cr_audition_frame(e)<0);
    assert(cr_pad(e,0,(CRPad){.clip=0,.start=0,.end=SOURCE,.level=.6f}));
    CRTrackEvent event={.strip=0,.token=1,.clip=0,.start=BEGIN,.end=END,.velocity=1,.stretch=true,.fitFrames=FIT};
    assert(cr_timeline_set(e,&event,1,FIT+512,false));assert(cr_timeline_play(e));
    cr_render(e,left,right,FIT+256);
    // Spectral overlap can alter individual peaks and the endpoint taper.
    // Check actual useful signal, pitch, and the exact scheduled duration.
    assert(energy(left,FIT-4096,FIT-512)>.1);
    assert(energy(left,FIT,FIT+256)==0);
    int crossings=0;
    for(int i=4000;i<FIT-4000;i++){
        assert(isfinite(left[i]) && fabsf(left[i])<.5f);
        if(left[i-1]<=0&&left[i]>0)crossings++;
    }
    assert(fabs((double)crossings*CR_RATE/(FIT-8000)-440)<22);
    cr_destroy(e);puts("Chop preview region, exact musical fit and pitch preservation passed.");
}
// A deterministic polyphonic fixture: unlike the old single-sine test, this
// measures modulation sidebands and phase beating on a sustained chord.
static double chord_fraction(const float *data,int start,int count,const double *freqs,int num) {
    double total=energy(data,start,start+count),tonal=0;
    if(total<=0)return 0;
    for(int k=0;k<num;k++){
        double real=0,imag=0;
        double omega=2*3.141592653589793*freqs[k]/CR_RATE;
        for(int i=0;i<count;i++){
            real+=data[start+i]*cos(omega*i);
            imag+=data[start+i]*sin(omega*i);
        }
        tonal+=2*(real*real+imag*imag)/count;
    }
    return tonal/total;
}
static void hq_polyphonic_stretch_tests(void) {
    enum{S=44100,OFFSET=256};
    static float input[(S+2*OFFSET)*2],hq[N],legacy[N],hqR[N],legacyR[N];
    const double frequencies[]={220,275,330,440,550,660,880};
    const double rightFreq[]={220,330,440,660,880};
    for(int i=0;i<S+2*OFFSET;i++){
        double l=0,r=0;
        if(i>=OFFSET&&i<S+OFFSET) {
            for(int k=0;k<7;k++)l+=.065*sin(2*3.141592653589793*frequencies[k]*(i-OFFSET)/CR_RATE+k*.51);
            for(int k=0;k<5;k++)r+=.07*sin(2*3.141592653589793*rightFreq[k]*(i-OFFSET)/CR_RATE+k*.23);
        } else {l=.85;r=-.85;} // outside the chop, never supplied to the stretcher
        input[2*i]=(float)l;input[2*i+1]=(float)r;
    }
    double ratios[]={.95,1.025,1.05,1.10};
    for(int i=0;i<4;i++){
        CREngine *e=cr_create();assert(e);
        int frames=(int)lround(S*ratios[i]);
        assert(cr_load(e,0,input,S+2*OFFSET));
        CRPad pad={.clip=0,.start=OFFSET,.end=S+OFFSET,.level=1,.stretch=true,.durationRatio=(float)ratios[i]};
        assert(cr_pad(e,0,pad));assert(cr_hit(e,0,1));
        cr_render(e,legacy,legacyR,frames+128);
        CRTrackEvent event={.strip=0,.token=1,.clip=0,.start=OFFSET,.end=S+OFFSET,.velocity=1,.stretch=true,.fitFrames=frames};
        CRPreparedAudio *first=cr_prepare_audio(e,0,OFFSET,S+OFFSET,0,false,frames);
        CRPreparedAudio *second=cr_prepare_audio(e,0,OFFSET,S+OFFSET,0,false,frames);
        assert(first && second==first);cr_discard_audio(first);cr_discard_audio(second);
        CRPreparedTimeline *plan=cr_prepare_timeline(e,&event,1,frames+512,false);
        assert(plan && cr_install_timeline(e,plan));assert(cr_timeline_play(e));
        cr_render(e,hq,hqR,frames+128);
        int start=8820,count=26460; // exact cycles for all seven frequencies
        double old=chord_fraction(legacy,start,count,frequencies,7);
        double clean=chord_fraction(hq,start,count,frequencies,7);
        double stereo=chord_fraction(hqR,start,count,rightFreq,5);
        printf("HQ chord %+.1f%%: legacy tonal energy %.3f, HQ %.3f, right %.3f\n",100*(ratios[i]-1),old,clean,stereo);
        assert(clean>.65 && stereo>.65);
        assert(energy(hq,frames,frames+128)==0);
        assert(energy(hq,5000,frames-5000)>.1);
        cr_destroy(e);
    }
    puts("HQ spectral stretching, modest polyphonic stretch quality, stereo and cache reuse passed.");
}
static void chop_assist_tests(void) {
    CREngine *e=cr_create();assert(e);
    enum { F=1024 };
    float pcm[F*2];
    for(int i=0;i<F;i++){
        float x=.7f*sinf((float)(2*3.141592653589793*i/100.));
        pcm[2*i]=x;pcm[2*i+1]=-x;
    }
    assert(cr_load(e,0,pcm,F));
    int z=cr_zero_crossing(e,0,127,1,F-1,40);
    assert(z!=127 && z>=87 && z<=167);
    assert(fabsf(pcm[2*z])<.05f && fabsf(pcm[2*(z-1)])<.05f);
    // Antiphase cancellation is not a zero crossing on the actual channels.
    assert(cr_zero_crossing(e,0,127,117,140,40)==127);
    assert(cr_zero_crossing(e,0,0,0,F,220)==0);
    assert(cr_zero_crossing(e,0,F,0,F,220)==F);
    assert(cr_zero_crossing(e,0,127,1,F-1,0)==127);
    for(int i=0;i<F;i++){pcm[2*i]=.3f;pcm[2*i+1]=-.2f;}
    assert(cr_load(e,1,pcm,F));
    assert(cr_zero_crossing(e,1,127,1,F-1,220)==127);
    memset(pcm,0,sizeof(pcm));assert(cr_load(e,2,pcm,F));
    assert(cr_zero_crossing(e,2,127,1,F-1,220)==127);
    cr_destroy(e);

    enum { T=33000, WEAK=8800, STRONG=22000 };
    static float data[T*2];
    // Equal background, differently sized attacks. Both are more energetic
    // than the preceding steady tone, but only one exceeds a high threshold.
    for(int i=0;i<T;i++){
        float amplitude=i>=STRONG && i<STRONG+660?.8f:i>=WEAK && i<WEAK+660?.1f:.015f;
        float x=amplitude*sinf((float)(i*2*3.141592653589793*440/CR_RATE));
        data[2*i]=x;data[2*i+1]=-x;
    }
    CRTransient markers[64];
    int count=cr_detect_transients(data,T,markers,64);
    float weak=0,strong=0;
    for(int i=0;i<count;i++){
        assert(markers[i].frame>0&&markers[i].frame<T);
        assert(markers[i].strengthDB>=3&&markers[i].strengthDB<=36);
        if(i)assert(markers[i].frame-markers[i-1].frame>=1323);
        if(abs(markers[i].frame-WEAK)<220)weak=markers[i].strengthDB;
        if(abs(markers[i].frame-STRONG)<220)strong=markers[i].strengthDB;
    }
    printf("Transient strengths: weak %.1f dB, strong %.1f dB\n",weak,strong);
    assert(weak>=8&&weak<24&&strong>=24);
    assert(cr_detect_transients(data,T,markers,1)==1);
    memset(data,0,sizeof(data));assert(cr_detect_transients(data,T,markers,64)==0);
    puts("Stereo zero crossings, cut bounds, silent/DC behavior and thresholded transient detection passed.");
}
static void imported_wavetable_tests(void) {
    CREngine *e=cr_create();assert(e);
    float samples[2048];
    for(int i=0;i<1024;i++){
        samples[i]=sinf(6.28318530718f*i/1024);
        samples[1024+i]=sinf(6.28318530718f*3*i/1024);
    }
    assert(cr_load_wavetable(e,123,samples,2));
    assert(cr_has_wavetable(e,123) && !cr_has_wavetable(e,124));
    assert(cr_load_wavetable(e,123,samples,2));
    assert(!cr_load_wavetable(e,0,samples,2));
    CRPad p={.clip=-1,.level=.6f,.gate=true};
    p.synth=(CRSynth){.enabled=true,.mode=3,.note=69,.wavetableKey=123,.attack=1,.decay=100,.sustain=1,.release=50,.cutoff=16000,.morph=0};
    assert(cr_pad(e,0,p));assert(cr_hit(e,0,1));cr_render(e,left,right,1024);
    double a=0,b=0;
    for(int i=128;i<1024;i++){a+=left[i]*sin(6.28318530718*440*i/CR_RATE);b+=left[i]*sin(6.28318530718*1320*i/CR_RATE);}
    assert(fabs(a)>fabs(b)*2 && fabs(a)>1);
    p.synth.morph=1;assert(cr_pad(e,0,p));cr_render(e,left,right,1024);
    a=0;b=0;
    for(int i=128;i<1024;i++){a+=left[i]*sin(6.28318530718*440*(1024+i)/CR_RATE);b+=left[i]*sin(6.28318530718*1320*(1024+i)/CR_RATE);}
    assert(fabs(b)>fabs(a)*2 && fabs(b)>1);
    cr_destroy(e);puts("Imported wavetable frames, live position and band-limited playback passed.");
}
static float monitor_peak(const float *a,int n){
    float p=0;for(int i=0;i<n;i++)p=fmaxf(p,fabsf(a[i]));return p;
}
static void click_test(int bpm,int tp){
    CREngine *e=cr_create();assert(e); 
    const double beat=CR_RATE*60./bpm;
    int length=llround(beat*6),num=length+5000;
    float *l=calloc(num,sizeof(float)),*r=calloc(num,sizeof(float));
    assert(cr_timeline_set(e,NULL,0,length,true));
    assert(cr_clock(e,bpm,0,0));
    if(tp)assert(cr_limiter_tp(e,true,0,-1,100,4,128));
    cr_metronome(e,true,.5f);
    cr_monitor_peaks(e,true);
    assert(cr_timeline_play(e));
    for(int i=0;i<num;){int n=(i*9+397)%700+1;if(n>num-i)n=num-i;cr_render(e,l+i,r+i,n);i+=n;}
    int delay=tp?512:0;
    assert(monitor_peak(l,delay+1)==0);
    for(int j=0;j<=6;j++){
        int position=(int)llround(j*beat)+delay;
        float level=monitor_peak(l+position,882);
        if(j==0 || j==4 || j==6)assert(level>.13f && level<.141f);
        else assert(level>.07f && level<.09f);
        assert(l[position+1]>0);
        if(j<6)assert(!monitor_peak(l+position+882,(int)floor(beat)-882));
    }
    for(int i=0;i<num;i++)assert(l[i]==r[i]);
    CRPeak monitor=cr_channel_peak(e,64);
    assert(monitor.left==0 && monitor.right==0);
    CREngine *offline=cr_create();assert(offline);
    cr_share_clips(offline,e);
    assert(cr_timeline_set(offline,NULL,0,length,true));
    assert(cr_clock(offline,bpm,0,0));
    assert(cr_timeline_play(offline));
    cr_render(offline,l,r,num);assert(!monitor_peak(l,num) && !monitor_peak(r,num));
    cr_destroy(offline);
    cr_metronome(e,false,1);
    cr_render(e,l,r,num);assert(!monitor_peak(l,num) && !monitor_peak(r,num));
    cr_metronome(e,true,1);
    cr_timeline_stop(e);
    cr_render(e,l,r,num);assert(!monitor_peak(l,num) && !monitor_peak(r,num));
    cr_destroy(e);free(l);free(r);
    printf("Passed %d BPM, TP %d (gain/accent, sample offsets, loop, stereo, dry meters, offline exclusion, mute and stop)\n",bpm,tp);
}
static void count_test(int bpm,bool tp,bool loop,bool metro){
    CREngine *e=cr_create();assert(e);
    const double beat=CR_RATE*60./bpm;
    const int count=llround(beat*4);
    int length=8192,num=count+length;
    float *l=calloc(num,sizeof(float)),*r=calloc(num,sizeof(float));
    CRTrackEvent notes[2]={{.frame=0,.token=1,.strip=0,.note=60,.clip=-1,.velocity=1},{.frame=4096,.token=1,.strip=0,.note=60,.clip=-1,.release=true}};
    assert(cr_pad(e,0,(CRPad){.clip=-1,.midiNotePlusOne=61,.level=1}));
    assert(cr_timeline_set(e,notes,2,length,loop));
    assert(cr_clock(e,bpm,0,0));
    if(tp)assert(cr_limiter_tp(e,true,0,-1,100,4,128));
    cr_metronome(e,metro,1);
    assert(!cr_timeline_play_counted(e,1,3,0.5f));
    assert(!cr_timeline_play_counted(e,1,4,NAN));
    assert(cr_timeline_play_counted(e,1,4,0.5f));
    for(int i=0;i<count-1;){
        int n=(i*9+397)%700+1;if(n>count-i-1)n=count-i-1;
        cr_render(e,l+i,r+i,n);i+=n;
        assert(cr_timeline_frame(e)==(int64_t)i-count-1);
        assert(!cr_midi_count(e));
    }
    assert(cr_timeline_frame(e)==-2);
    cr_render(e,l+count-1,r+count-1,1);assert(cr_timeline_frame(e)==0 && !cr_midi_count(e));
    for(int j=0;j<4;j++){
        int start=count-llround((4-j)*beat)+(tp?512:0);
        assert(l[start]==0 && l[start+1]>0);
        float level=monitor_peak(l+start,882);
        if(j==0)assert(level>.13f && level<.141f); else assert(level>.07f && level<.09f);
    }
    cr_render(e,l+count,r+count,length);
    assert(cr_midi_count(e)==2 && cr_midi_events(e)[0].offset==0 && cr_midi_events(e)[1].offset==4096);
    if(metro)assert(monitor_peak(l+count,length)>.26f);else assert(!monitor_peak(l+count,length));
    cr_render(e,l,r,1024);
    if(loop)assert(cr_timeline_frame(e)==1024 && cr_midi_count(e)==1);else assert(cr_timeline_frame(e)==-1);
    cr_timeline_stop(e);cr_render(e,l,r,1024);
    assert(cr_timeline_play_counted(e,1,4,1));
    cr_render(e,l,r,1024);assert(cr_timeline_frame(e)<-1);
    cr_timeline_stop(e);cr_render(e,l,r,num);
    assert(cr_timeline_frame(e)==-1 && !monitor_peak(l,num) && !cr_midi_count(e));
    assert(cr_timeline_play_counted(e,1,0,0));
    cr_render(e,l,r,128);assert(cr_timeline_frame(e)==128 && cr_midi_count(e)==1);
    cr_destroy(e);free(l);free(r);
    printf("Count-in passed %d BPM, TP %d, loop %d, click %d\n",bpm,tp,loop,metro);
}
int main(void) {
    click_test(123,0);click_test(137,1);
    count_test(120,false,false,false);count_test(137,true,true,true);
    imported_wavetable_tests();
    chop_assist_tests();
    hq_polyphonic_stretch_tests();
    selected_chop_fit_tests();
    live_jam_switch_tests();
    live_sound_edit_tests();
    live_schedule_tests();
    extended_delay_tests();
    long_echo_timing_tests();
    extended_limiter_tests();
    synth_performance_tests();
    timeline_event_controls_tests();
    independent_timeline_tests();
    multiband_tests();
    true_peak_guard_tests();
    synth_tests();
    production_synth_tests();
    synth_motion_tests();
    classic_drum_tests();
    creative_effect_tests();
    arrangement_tests();
    bypass_tests();
    modulation_and_saturation_tests();
    chop_loop_tests();
    mastering_eq_tests();
    resonant_filter_tests();
    advanced_effect_tests();
    effect_order_tests();
    rack_preview_output_test();
    CREngine *e=cr_create(); assert(e);
    for(int i=0;i<N;i++) { src[i*2]=.52f; src[i*2+1]=.24f; }
    assert(cr_load(e,0,src,N)); assert(!cr_load(e,0,src,N));
    CRPad p={.clip=0,.end=4000,.level=1};
    assert(cr_pad(e,0,p)); cr_hit(e,0,1); cr_render(e,left,right,5000);
    assert(fabsf(left[64]-.52f)<.0001f && fabsf(right[64]-.24f)<.0001f);
    assert(energy(left,4000,5000)==0);
    p.pan=1; p.gate=true; cr_pad(e,0,p); cr_hit(e,0,1); cr_render(e,left,right,64);
    assert(energy(left,0,64)==0 && energy(right,0,64)>0);
    cr_release(e,0); cr_render(e,left,right,1000); assert(energy(right,900,1000)==0);
    // Distinct end values expose reversed playback and transposition.
    for(int i=0;i<4000;i++) src[i*2]=src[i*2+1]=(float)i/4000;
    assert(cr_load(e,1,src,4000)); p=(CRPad){.clip=1,.start=100,.end=3000,.reverse=true,.level=1,.semitones=12};
    cr_pad(e,3,p); cr_hit(e,3,1); cr_render(e,left,right,2000);
    assert(fabsf(left[128]-(2999-256)/4000.f)<.0001f); assert(energy(left,1450,2000)==0);
    // At 120 BPM a straight sixteenth is 5512.5 frames. Swing 0.4 moves the offbeat to frame 7718.
    p=(CRPad){.clip=0,.end=500,.level=1}; cr_pad(e,0,p); cr_row(e,0,0,0x0002);
    cr_clock(e,120,.4,0); cr_transport(e,true); cr_render(e,left,right,10000);
    assert(energy(left,0,7717)==0 && energy(left,7720,8130)>30);
    assert(cr_step(e)==1); cr_transport(e,false); cr_render(e,left,right,128); assert(cr_step(e)==-1);
    // Visible samples, EQ response and step automation must agree with the render path.
    {
        float lo[2],hi[2];
        assert(cr_waveform(e,1,101,103,2,lo,hi));
        assert(lo[0]==101/4000.f && hi[1]==102/4000.f);
        CRMix eq={.cutoff=18000,.eq={0,6,0,0}};
        assert(fabs(cr_response(eq,true,400)-6)<.001);
        CREngine *q=cr_create();assert(q);cr_share_clips(q,e);
        float tone[8192];
        for(int i=0;i<4096;i++) tone[i*2]=tone[i*2+1]=.12f*sinf(i*2*3.14159265f*400/CR_RATE);
        assert(cr_load(q,2,tone,4096));
        cr_pad(q,0,(CRPad){.clip=2,.end=4096,.level=1});cr_pad_fx(q,0,eq);cr_hit(q,0,1);
        cr_render(q,left,right,4096);
        double dry=0;for(int i=2048;i<4000;i++) dry+=tone[2*i]*tone[2*i];
        assert(fabs(10*log10(energy(left,2048,4000)/dry)-cr_response(eq,true,400))<.03);
        cr_pad_fx(q,0,(CRMix){.cutoff=18000});
        cr_group(q,0,true,true,.5f,(CRMix){.cutoff=18000},true);
        cr_pad(q,0,(CRPad){.clip=0,.end=N,.level=1,.busPlusOne=1});
        float points[128];for(int i=0;i<128;i++) points[i]=NAN;
        points[0]=1;points[1]=0;
        assert(cr_automation(q,0,0,points));cr_clock(q,120,0,0);cr_transport(q,true);cr_hit(q,0,1);
        cr_render(q,left,right,9000);
        assert(fabsf(left[5512]-.26f)<.0001f && left[5513]==0 && left[8999]==0);
        cr_perform(q,0,0,0.8f);cr_render(q,left,right,256);
        assert(fabsf(left[50]-.208f)<.0001f);
        cr_perform(q,0,0,NAN);cr_render(q,left,right,64);assert(left[50]==0);
        cr_destroy(q);
    }
    // Post-fader stereo peaks follow routing, pan and mute, including a silent window.
    {
        CREngine *q=cr_create(); assert(q); cr_share_clips(q,e);
        cr_monitor_peaks(q,true);
        CRPad pad={.clip=0,.end=N,.pan=1,.level=.5f,.busPlusOne=1};
        cr_group(q,0,true,true,.5f,(CRMix){.cutoff=18000},true);
        cr_pad(q,2,pad); cr_output_level(q,.5f); cr_hit(q,2,1);
        cr_render(q,left,right,4096);
        CRPeak strip=cr_channel_peak(q,2), group=cr_channel_peak(q,65), out=cr_channel_peak(q,64);
        assert(strip.left==0 && fabsf(strip.right-.12f)<.0001f);
        assert(group.left==0 && fabsf(group.right-.06f)<.0001f);
        assert(out.left==0 && fabsf(out.right-.03f)<.0001f);
        pad.muted=true; cr_pad(q,2,pad); cr_render(q,left,right,8192);
        assert(cr_channel_peak(q,2).right==0 && cr_channel_peak(q,65).right==0 && cr_channel_peak(q,64).right==0);
        cr_destroy(q);
    }
    // Two assigned strips feed one nonlinear processor. The ungrouped strip bypasses it.
    {
        CREngine *q=cr_create();assert(q);cr_share_clips(q,e);
        CRMix overdrive={.cutoff=18000,.drive=0.6f};
        assert(cr_group(q,0,true,true,.5f,overdrive,true));
        for(int n=0;n<3;n++) {
            cr_pad(q,n,(CRPad){.clip=0,.end=N,.level=.2f,.busPlusOne=n==2?0:1});
            cr_hit(q,n,1);
        }
        cr_render(q,left,right,256);
        float dry=.52f*.2f;
        assert(fabsf(left[200]-(dry+.5f*cr_transfer(overdrive,1,2*dry)))<.0001f);
        cr_group(q,0,true,false,.5f,overdrive,false);cr_render(q,left,right,64);
        assert(fabsf(left[32]-dry)<.0001f);
        cr_group(q,0,true,true,0,overdrive,false);cr_render(q,left,right,64);
        assert(fabsf(left[32]-dry)<.0001f);
        cr_pad(q,1,(CRPad){.clip=0,.end=N,.level=.2f});cr_render(q,left,right,64);
        assert(fabsf(left[32]-2*dry)<.0001f);
        cr_output_level(q,0.25f);cr_render(q,left,right,64);
        assert(fabsf(left[32]-.5f*dry)<.0001f);
        cr_output_level(q,0);cr_render(q,left,right,64);
        assert(energy(left,0,64)==0 && energy(right,0,64)==0);
        cr_destroy(q);
    }
    // Measure both EQ cut filters at the knee and on either side, including cascaded operation.
    for(int mode=1;mode<=3;mode++) {
        CREngine *q=cr_create(); assert(q);
        CRMix eq={.cutoff=18000,.highPass=mode&1 ? 1000:0,.lowPass=mode&2 ? 1000:0};
        for(int tone=0;tone<3;tone++) {
            double hz=(double[]){250,1000,4000}[tone]; float stereo[8192]; double dry=0;
            for(int j=0;j<4096;j++) {
                float x=.2f*sinf(2*3.14159265*hz*j/CR_RATE);
                stereo[2*j]=stereo[2*j+1]=x;if(j>=2048 && j<4000) dry+=x*x;
            }
            cr_load(q,tone,stereo,4096);cr_pad(q,0,(CRPad){.clip=tone,.end=4096,.level=1});
            cr_pad_fx(q,0,eq);cr_hit(q,0,1);cr_render(q,left,right,4096);
            double db=cr_response(eq,true,hz);
            assert(fabs(10*log10(energy(left,2048,4000)/dry)-db)<.08);
            if(tone==1) assert(fabs(db+(mode==3?6.02:3.01))<.01);
            if((tone==0 && mode&1) || (tone==2 && mode&2)) assert(db < -23);
        }
        cr_destroy(q);
    }
    // Delivery meter reference: two equal channels, 1 kHz sine, peak amplitude 0.2.
    {
        CREngine *q=cr_create();assert(q);
        cr_limiter(q,true,0,0,100);
        for(int n=0;n<200;n++) {
            cr_prepare_block(q,441);cr_begin_block(q,left,right,441);
            for(int j=0;j<441;j++) left[j]=right[j]=.2f*sinf(2*3.14159265f*1000*(n*441+j)/CR_RATE);
            cr_scale_output(q,left,right,441);
        }
        CRLevels levels=cr_levels(q);
        assert(fabs(levels.truePeak+13.98)<.08 && fabs(levels.integrated+14)<.2);
        cr_reset_meter(q);cr_limiter(q,true,6,-2,100);
        for(int n=0;n<100;n++) {
            cr_prepare_block(q,441);cr_begin_block(q,left,right,441);
            for(int j=0;j<441;j++) left[j]=right[j]=((n*441+j)%4<2)?1:-1;
            cr_scale_output(q,left,right,441);
            for(int j=0;j<441;j++) assert(fabsf(left[j])<=.79434f && left[j]==right[j]);
        }
        levels=cr_levels(q);
        assert(fabs(levels.reduction-8)<.05 && levels.truePeak>0.8f);
        cr_destroy(q);
    }
    // XOX eighth-note intervals place the second hit on tick two; its gate lasts two ticks.
    {
        CREngine *q=cr_create();assert(q);cr_share_clips(q,e);
        uint16_t steps[8]={2};
        cr_clock(q,120,0,0);
        cr_pad(q,0,(CRPad){.clip=0,.end=N,.level=1});
        cr_pad(q,1,(CRPad){.clip=-1,.midiNotePlusOne=61,.level=1});
        for(int pad=0;pad<2;pad++) assert(cr_timed_lane(q,0,pad,4,2,2,steps));
        cr_transport(q,true);cr_render(q,left,right,28000);
        assert(energy(left,0,11025)==0 && energy(left,11100,22050)>0);
        assert(energy(left,22600,27999)==0);
        assert(cr_midi_count(q)==2 && cr_midi_events(q)[0].offset==11025 && cr_midi_events(q)[1].offset==22050);
        cr_destroy(q);
    }
    // A triplet roll has exact MIDI offsets, 64 velocity, and a zero-chance next step stays silent.
    {
        CREngine *q=cr_create();assert(q);
        uint16_t hits[8]={3};CRStepDetail details[128]={0};
        details[0]=(CRStepDetail){64,101,3};details[1]=(CRStepDetail){127,1,4};
        cr_clock(q,120,0,0);cr_timed_lane(q,0,0,4,2,0,hits);cr_step_details(q,0,0,details);
        cr_pad(q,0,(CRPad){.clip=-1,.midiNotePlusOne=61,.level=1});cr_transport(q,true);
        cr_render(q,left,right,22050);
        int offsets[3]={0,3675,7350},count=0;
        for(int j=0;j<cr_midi_count(q);j++) {
            CRMidiEvent ev=cr_midi_events(q)[j];if(ev.status!=0x90) continue;
            assert(count<3 && ev.offset==offsets[count] && ev.velocity==64);count++;
        }
        assert(count==3);cr_destroy(q);
    }
    // Scope data comes from the chosen stage and channel, and observation never changes the samples.
    {
        CREngine *q=cr_create(),*ref=cr_create();assert(q && ref);
        cr_scope_select(q,0);
        for(int i=0;i<2;i++) {
            CREngine *t=i?ref:q;cr_share_clips(t,e);cr_pad(t,0,(CRPad){.clip=0,.end=N,.level=1});
            cr_pad_fx(t,0,(CRMix){.cutoff=18000,.drive=.9f});cr_hit(t,0,1);
        }
        cr_render(q,left,right,480);float l[480],r[480];cr_render(ref,l,r,480);
        assert(!memcmp(l,left,sizeof(l)) && !memcmp(r,right,sizeof(r)));
        CRWaveBin bins[192];assert(cr_scope_read(q,0,1,bins,192)==10);
        assert(fabsf(bins[9].inHigh-.52f)<.001f && bins[9].outHigh>.9f);
        assert(cr_scope_read(q,0,0,bins,192)==10 && bins[9].inHigh==bins[9].outHigh);
        assert(cr_scope_read(q,64,1,bins,192)==0);
        cr_scope_select(q,64);cr_limiter(q,true,0,-12,100);cr_render(q,left,right,480);
        assert(cr_scope_read(q,64,7,bins,192)==10 && bins[9].outHigh<=.252f && bins[9].inHigh>.9f);
        cr_destroy(ref);cr_destroy(q);
    }
    CREngine *fx=cr_create(); assert(fx); cr_share_clips(fx,e);
    cr_pad(fx,0,p); cr_mix(fx,(CRMix){.cutoff=2000,.resonance=.3,.drive=.7,.crush=.5,.compression=.8,.delay=.6,.reverb=.5});
    cr_hit(fx,0,1); cr_render(fx,left,right,N);
    assert(energy(left,0,500)>0 && energy(left,1200,3000)>0 && energy(left,13230,13630)>0);
    for(int i=0;i<N;i++) assert(isfinite(right[i]) && fabsf(right[i])<=1);
    // Identical borrowed sources, pattern and FX must give block-size independent output.
    CREngine *a=cr_create(),*b=cr_create(); assert(a && b);
    cr_share_clips(a,e); cr_share_clips(b,e);
    for(int i=0;i<2;i++) {
        CREngine *s=i?b:a; cr_pad(s,0,p); cr_row(s,1,0,0x8a51);
        cr_clock(s,127,.13,1); cr_mix(s,(CRMix){.cutoff=9000,.delay=.2}); cr_transport(s,true);
    }
    cr_render(a,left,right,N);
    float l[239],r[239];
    for(int offset=0;offset<N;offset+=239) {
        int n=N-offset<239?N-offset:239; cr_render(b,l,r,n);
        assert(!memcmp(l,left+offset,n*sizeof(float)) && !memcmp(r,right+offset,n*sizeof(float)));
    }
    CREngine *m=cr_create(); assert(m);
    p=(CRPad){.clip=-1,.midiNotePlusOne=61,.level=1,.semitones=2};
    cr_pad(m,48,p); cr_hit(m,48,.5f); cr_render(m,left,right,256);
    assert(cr_midi_count(m)==1);
    const CRMidiEvent *events=cr_midi_events(m);
    assert(events[0].status==0x90 && events[0].note==62 && events[0].velocity==64);
    cr_release(m,48); cr_render(m,left,right,128);
    assert(cr_midi_count(m)==1 && events[0].status==0x80);
    assert(cr_keyboard(m,48,3,57,70) && cr_keyboard(m,48,3,64,110));
    cr_render(m,left,right,128);
    assert(cr_midi_count(m)==2 && events[0].status==0x93 && events[0].note==57 && events[0].velocity==70 && events[1].note==64);
    assert(cr_keyboard(m,48,3,57,0) && cr_keyboard(m,48,3,64,0));
    cr_render(m,left,right,128);
    assert(cr_midi_count(m)==2 && events[0].status==0x83 && events[1].status==0x83);
    cr_row(m,0,48,2); cr_clock(m,120,.4,0); cr_transport(m,true);
    cr_render(m,left,right,12000);
    assert(cr_midi_count(m)==2 && events[0].offset==7718 && events[1].offset==11025);
    assert(events[0].status==0x90 && events[1].status==0x80);
    CRHostClock *clock=cr_host_clock_create(); assert(clock);
    cr_host_publish(clock,m); CRTime clockTime=cr_host_time(clock);
    assert(clockTime.playing && clockTime.bpm==120 && clockTime.samplePosition==0);
    cr_render(m,left,right,100); cr_host_publish(clock,m); clockTime=cr_host_time(clock);
    assert(clockTime.samplePosition==12000 && fabs(clockTime.beat-12000./22050)<1e-9);
    cr_host_clock_destroy(clock);
    // Live fader, multiple solos across banks and mute priority on sustained voices.
    CREngine *mix=cr_create(); assert(mix); cr_share_clips(mix,e);
    CRPad kick={.clip=0,.end=2000,.level=.5f}, duplicate=kick;
    cr_pad(mix,0,kick); cr_pad(mix,63,duplicate);
    cr_hit(mix,0,1); cr_hit(mix,63,1); cr_render(mix,left,right,128);
    assert(fabsf(left[100]-.52f)<.0001f);
    kick.solo=true; kick.level=.25f; cr_pad(mix,0,kick); cr_render(mix,left,right,128);
    assert(fabsf(left[100]-.13f)<.0001f);
    duplicate.solo=true; cr_pad(mix,63,duplicate); cr_render(mix,left,right,128);
    assert(fabsf(left[100]-.39f)<.0001f);
    kick.muted=true; cr_pad(mix,0,kick); cr_render(mix,left,right,128);
    assert(fabsf(left[100]-.26f)<.0001f);
    cr_destroy(mix);
    // An isolated delay return must follow its own fader/mute rather than another pad.
    for (int muted=0;muted<2;muted++) {
        mix=cr_create(); assert(mix); cr_share_clips(mix,e);
        kick=(CRPad){.clip=0,.end=100,.level=1}; cr_pad(mix,0,kick);
        cr_pad_fx(mix,0,(CRMix){.cutoff=18000,.delay=.5f});
        cr_hit(mix,0,1); cr_render(mix,left,right,128);
        kick.muted=muted!=0; kick.level=.5f; cr_pad(mix,0,kick);
        cr_render(mix,left,right,14000);
        assert(fabsf(left[13230-128+40]-(muted?0:.13f))<.0001f);
        cr_destroy(mix);
    }
    // Exercise the last sixteenth and wrap for every whole-beat length, not just complete bars.
    CREngine *seq=cr_create(); assert(seq);
    CRPad note={.clip=-1,.midiNotePlusOne=61,.level=1};
    cr_pad(seq,0,note); cr_clock(seq,240,0,0);
    for (int beats=1;beats<=32;beats++) {
        uint16_t pages[8]={0}; int last=beats*4-1;
        pages[last/16]=(uint16_t)(1u<<(last%16));
        assert(cr_pattern_beats(seq,0,beats) && cr_lane(seq,0,0,0,pages));
        cr_transport(seq,true);
        int duration=(int)ceil((double)CR_RATE*60/240*beats), starts=0;
        for (int frame=0;frame<duration+32;) {
            int chunk=duration+32-frame; if (chunk>239) chunk=239;
            cr_render(seq,l,r,chunk);
            for (int i=0;i<cr_midi_count(seq);i++) {
                const CRMidiEvent event=cr_midi_events(seq)[i];
                if (event.status==0x90) {
                    assert(frame+event.offset==(int)ceil((double)last*CR_RATE*15/240));
                    starts++;
                }
            }
            frame+=chunk;
        }
        assert(starts==1 && cr_step(seq)==0);
    }
    uint16_t shortLane[8]={1};
    cr_pattern_beats(seq,0,5); cr_lane(seq,0,0,3,shortLane); cr_transport(seq,true);
    cr_render(seq,left,right,55126);
    int onsets=0; for(int i=0;i<cr_midi_count(seq);i++) if(cr_midi_events(seq)[i].status==0x90) onsets++;
    assert(onsets==3); // beats 1, 4, and the start of the following five-beat cycle
    cr_destroy(seq);
    // Frequency and duration are independent in Stretch, including a beat-synced reverse slice.
    CREngine *stretch=cr_create(); assert(stretch);
    int frames=22050;
    for (int i=0;i<frames+80;i++) {
        float x=(i>=40 && i<frames+40)? .4f*sinf(2*3.14159265f*440*(i-40)/CR_RATE) : .99f;
        src[2*i]=x; src[2*i+1]=-x;
    }
    assert(cr_load(stretch,0,src,frames+80));
    for (int test=0;test<4;test++) {
        CRPad sample={.clip=0,.start=40,.end=frames+40,.level=1,.stretch=test!=3,
                      .durationRatio=2,.semitones=test==1 || test==3 ? 12 : 0,
                      .fitBeats=test==2 ? 3 : 0,.reverse=test==2};
        int duration=test==3 ? frames/2 : test==2 ? 33075 : frames*2;
        int hz=sample.semitones==12 ? 880 : 440;
        cr_clock(stretch,240,0,0); cr_pad(stretch,0,sample); cr_hit(stretch,0,1);
        cr_render(stretch,left,right,duration+128);
        int crossings=0, first=duration/8,last=duration*7/8;
        for (int i=first+1;i<last;i++) {
            if (left[i-1]<=0 && left[i]>0) crossings++;
            assert(fabsf(left[i]+right[i])<1e-5f && fabsf(left[i])<.41f);
        }
        assert(fabs((double)crossings*CR_RATE/(last-first)-hz)<hz*.025);
        assert(energy(left,duration-128,duration)>0.1 && energy(left,duration,duration+128)==0);
    }
    cr_destroy(stretch);
    cr_destroy(m);
    cr_destroy(a); cr_destroy(b); cr_destroy(fx); cr_destroy(e);
    puts("Audio tests passed: stereo, slice limits, gate, reverse, tuning, swing, FX, render parity.");
    return 0;
}
