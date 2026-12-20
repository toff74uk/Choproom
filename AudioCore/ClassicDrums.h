#ifndef LIGHT_STUDIO_CLASSIC_DRUMS_H
#define LIGHT_STUDIO_CLASSIC_DRUMS_H
// Implementation included by ChopAudio.c only. Factory rendering runs on a
// worker, never the audio callback. All excitation, membranes, plates and
// transients are generated here. No recordings or instrument ROMs are used.
#include <stdint.h>
#include <stdbool.h>
#include <math.h>

enum { CD_08 = 808, CD_09 = 909, CD_07 = 707, CD_12 = 12, CD_RATE = 44100 };
static const double cd_tau = 6.28318530717958647693;
static inline double cd_sine(double cycles) { return sin(cd_tau * cycles); }
static inline double cd_env(double t, double time) { return exp(-t / time); }
static inline double cd_noise(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    *state = x;
    return (double)x / 2147483648.0 - 1.0;
}
// Analytic integral of a falling pitch, in cycles.
static inline double cd_fall(double t, double hz, double sweep, double time) {
    return hz * t + sweep * time * (1 - cd_env(t, time));
}

typedef struct { double b0,b1,b2,a1,a2,s1,s2; } CDFilter;
enum { CD_BAND, CD_HIGH, CD_LOW };
static CDFilter cd_filter(int mode, double hz, double q) {
    double w = cd_tau * hz / CD_RATE, c = cos(w), a = sin(w)/(2*q), r = 1/(1+a);
    double b = (mode == CD_BAND ? a : 0.5 * (mode == CD_HIGH ? 1+c : 1-c)) * r;
    double m = mode == CD_BAND ? 0 : (mode == CD_HIGH ? -2 : 2);
    return (CDFilter){ b, m*b, mode == CD_BAND ? -b : b, -2*c*r, (1-a)*r, 0, 0 };
}
static inline double cd_run(CDFilter *f, double x) {
    double y = f->b0*x + f->s1;
    f->s1 = f->b1*x - f->a1*y + f->s2;
    f->s2 = f->b2*x - f->a2*y;
    return y;
}

// The two analogue-inspired kits use different kick circuits. Model the 08
// as a short pitch excursion exciting a long, nearly sinusoidal resonance.
// The 09 has a separate exponentially swept oscillator, beater and noise.
static double cd_bass(int kit, int v, double t, double click, double shell) {
    bool shortHit = v == 1;
    if (kit == CD_08) {
        double hz = v == 14 ? 65.4064 : shortHit ? 55.5 : 49.5;
        double p = cd_fall(t,hz, v == 14 ? 9 : 74,0.0038);
        double body = cd_sine(p) * cd_env(t, v == 14 ? 0.161 : shortHit ? 0.083 : 0.328);
        double pulse = (1.0 - t/0.00052) * cd_env(t,0.00052);
        return tanh(0.95*body + (v == 14 ? 0.014 : 0.20)*pulse);
    }
    if (kit == CD_09) {
        double p = cd_fall(t,shortHit ? 57 : 51,shortHit ? 155 : 123,0.017)
                 + 0.38 * (1 - cd_env(t,0.002));
        double body = cd_sine(p) * cd_env(t,shortHit ? 0.068 : 0.132);
        double attack = (0.62*click + 0.39*cd_sine(cd_fall(t,420,1120,0.0017))) * cd_env(t,0.0048);
        return tanh((shortHit ? 2.4 : 1.64)*body + (shortHit ? 1.5 : 0.84)*attack);
    }
    // Two short sampled-kit characters: a bright, tight beater and a lower,
    // boxier shell. Layer the head's inharmonic modes before the converter.
    bool dmx = kit == CD_12;
    double p = cd_fall(t,(dmx ? 58 : 68)*(shortHit ? 1.13 : 1),dmx ? 92 : 127,dmx ? 0.015 : 0.010);
    double head = cd_sine(p)*cd_env(t,shortHit ? 0.047 : dmx ? 0.086 : 0.065);
    double ring = (0.36*cd_sine(1.58*p) + 0.17*cd_sine(2.17*p)) * cd_env(t,0.026);
    double skin = (dmx ? 0.49 : 0.73)*click*cd_env(t,0.0075)
                + 0.49*shell*cd_env(t,0.018) + 0.17*cd_sine(332*t)*cd_env(t,0.012);
    return tanh((dmx ? 1.78 : 1.27)*(head + ring + skin));
}

static double cd_snare(int kit, int v, double t, double wire, double shell, double stick) {
    if (kit == CD_08) {
        double heads = 0.71*cd_sine(179*t)*cd_env(t,0.051) + 0.49*cd_sine(333*t)*cd_env(t,0.031);
        return tanh(1.06*heads + 1.03*wire*cd_env(t,0.072) + 0.23*stick*cd_env(t,0.007));
    }
    if (kit == CD_09) {
        double p = cd_fall(t,186,75,0.010);
        double body = (0.82*cd_sine(p) + 0.36*cd_sine(1.86*p))*cd_env(t,0.044);
        double rattle = (1.05*wire + 0.50*shell)*cd_env(t,0.114);
        return tanh(1.35*body + rattle + stick*cd_env(t,0.006));
    }
    bool dmx = kit == CD_12, alternate = v == 14;
    double p = cd_fall(t,dmx ? 161 : alternate ? 234 : 198,81,0.008);
    double ring = (cd_sine(p) + 0.49*cd_sine(1.56*p) + 0.26*cd_sine(2.32*p))*cd_env(t,dmx ? 0.064 : 0.048);
    double room = (1 - cd_env(t,0.025))*cd_env(t,0.099) / (1+exp((t-(dmx ? 0.145 : 0.208))/0.013));
    double buzz = (1.28*wire + 0.78*shell)*(cd_env(t,alternate ? 0.048 : 0.079) + 0.63*room);
    double snap = (0.84*stick + 0.35*cd_sine(7.68*p))*cd_env(t,0.008);
    return tanh((dmx ? 1.05 : alternate ? 0.55 : 0.75)*ring + buzz + snap);
}

static double cd_clap(int kit, double t, double mid, double top) {
    // Three short retriggers, a final broad burst, and a softer diffuse tail.
    const double gap = kit == CD_08 ? 0.0114 : kit == CD_09 ? 0.0092 : 0.0079;
    double cluster = 0;
    for (int i=0;i<4;i++) {
        double dt = t - gap*i - ((kit == CD_12 || kit == CD_07) && i == 1 ? 0.002 : 0);
        if (dt >= 0) cluster += cd_env(dt, i == 3 ? 0.019 : 0.0045);
    }
    double wash = (1 - cd_env(t,0.012)) * cd_env(t,kit == CD_09 ? 0.117 : 0.085);
    return tanh((mid*1.75 + top*(kit == CD_08 ? 0.22 : 0.53))*cluster + (1.43*mid + 0.35*top)*wash);
}

static double cd_skin(int kit, int v, double t, double stick, double air) {
    const double pitches[][3] = {{ 86,127,178 },{ 105,147,207 },{ 111,146,196 },{ 91,121.5,162 }};
    const int row = kit == CD_08 ? 0 : kit == CD_09 ? 1 : kit == CD_07 ? 2 : 3;
    bool conga = v >= 14;
    double f = conga ? (v == 14 ? 171 : 267) : pitches[row][v-6];
    double p = cd_fall(t,f, f*(conga ? 0.21 : kit == CD_08 ? 0.09 : kit == CD_09 ? 0.51 : 0.26),conga ? 0.014 : 0.032);
    double decay = conga ? 0.076 : (kit == CD_12 ? 0.098 : 0.121)*pow(0.83,v-6);
    double head = cd_sine(p)*cd_env(t,decay);
    double modes = (0.56*cd_sine(1.59*p) + 0.30*cd_sine(2.14*p) + 0.17*cd_sine(2.83*p))*cd_env(t,decay*0.51);
    double attack = stick*cd_env(t,conga ? 0.008 : 0.012) + 0.57*air*cd_env(t,0.046);
    return tanh(head + (conga ? 0.76 : kit == CD_08 ? 0.10 : 0.49)*modes + (kit == CD_08 ? 0.16 : 0.61)*attack);
}

// Six free-running rectangular sources shared by hats, cymbal and cowbell.
// The nominal cluster and filter centres follow the circuit measurements in
// Werner et al., "The TR-808 Cymbal" (ICMC|SMC 2014). Soften oscillator edges
// with polynomial corrections before filtering to avoid folded harmonics.
static inline double cd_edge(double p, double dt) {
    if (p < dt) { double u = p/dt - 1; return -u*u; }
    if (p > 1-dt) { double u = (p-1)/dt + 1; return u*u; }
    return 0;
}
static double cd_rect(double *phase, double frequency) {
    double p = *phase, dt = frequency / CD_RATE;
    *phase = p + dt;
    if (*phase >= 1) *phase -= 1;
    return (p < 0.5 ? 1 : -1) + cd_edge(p,dt) - cd_edge(p < 0.5 ? p + 0.5 : p - 0.5,dt);
}
static void cd_analogue_metal(int v, float *out, int frames) {
    const double hz[6] = { 800,540,522.7,369.6,304.4,205.3 };
    double phase[6] = { 0.07,0.18,0.37,0.68,0.74,0.98 };
    CDFilter low = cd_filter(CD_BAND,3440,3.4), high = cd_filter(CD_BAND,7100,3.0);
    CDFilter cut = cd_filter(CD_HIGH,v == 12 ? 3280 : 6240,0.84);
    CDFilter bell = cd_filter(CD_BAND,780,1.14);
    for(int i=0;i<frames;i++) {
        double t = (double)i/CD_RATE;
        double x = cd_rect(&phase[0],hz[0]) + cd_rect(&phase[1],hz[1]);
        if (v == 10) {
            out[i] = (float)(cd_run(&bell,x)*(0.5*cd_env(t,0.011) + 0.55*cd_env(t,0.105)));
        } else {
            for(int j=2;j<6;j++) x += cd_rect(&phase[j],hz[j]);
            double body = cd_run(&low,x), top = cd_run(&high,x);
            double bodyTime = v == 12 ? 0.37 : v == 5 ? 0.143 : 0.022;
            double ringTime = v == 12 ? 0.24 : v == 5 ? 0.186 : 0.028;
            double sound = body*cd_env(t,bodyTime)*(v == 12 ? 0.75 : 0.24)
                         + top*(cd_env(t,ringTime) + 0.8*cd_env(t,0.006));
            out[i] = (float)cd_run(&cut,sound);
        }
    }
}

// Inharmonic metal plates excited by a struck transient and filtered noise.
// The closed/open members of each kit share one virtual cymbal pair. Rides
// sustain a pitched bell above the wash, crashes spread after the attack.
static void cd_plates(int kit, int v, uint32_t seed, float *out, int frames) {
    bool hat = v == 4 || v == 5, ride = (v == 10 || v == 11), tamb = v == 13;
    double scale = kit == CD_09 ? 1.0 : kit == CD_12 ? 0.89 : 1.095;
    double decay = v == 4 ? (kit == CD_09 ? 0.030 : 0.023) :
                   v == 5 ? (kit == CD_09 ? 0.176 : 0.123) :
                   ride ? 0.35 : tamb ? 0.056 : 0.40;
    CDFilter ring[24];
    for(int j=0;j<24;j++) {
        double u = (j+0.5+0.34*cd_noise(&seed))/24;
        double f = scale*((hat || tamb ? 3230 : 980) + u*(hat || tamb ? 9650 : 11400));
        ring[j] = cd_filter(CD_BAND,f,(hat ? 36 : tamb ? 65 : 96) + 16*cd_noise(&seed));
    }
    CDFilter bright = cd_filter(CD_HIGH,(hat ? 5780 : tamb ? 4450 : 3180)*scale,0.76);
    CDFilter mid = cd_filter(CD_BAND,scale*(hat ? 7680 : 4590),1.8);
    CDFilter fizzle = cd_filter(CD_HIGH,2080,0.84);
    for(int i=0;i<frames;i++) {
        double t = (double)i/CD_RATE, n = cd_noise(&seed);
        double modes = 0;
        for(int j=0;j<24;j++) modes += cd_run(&ring[j],n);
        double wash = 0.38*cd_run(&bright,n)+0.6*cd_run(&mid,n)+0.69*modes;
        double ping = 0;
        if (ride) {
            double t0=t*scale;
            ping = 0.56*cd_sine(2847*t0) + 0.32*cd_sine(3889*t0)
                 + 0.29*cd_sine(4097*t0) + 0.18*cd_sine(6043*t0);
            ping *= cd_env(t,0.142);
            wash *= 0.56;
        } else if (tamb) {
            double shake = 0.48 + 0.42*cd_sine(49*t) + 0.17*cd_sine(86*t);
            wash *= shake*shake + 0.35;
        } else if (!hat) {
            wash *= 1.04 - 0.86*cd_env(t,0.032);
        }
        double hit = cd_run(&fizzle,n)*(hat ? 0.48 : 0.58)*cd_env(t,hat ? 0.0065 : 0.009);
        out[i] = (float)(hit + ping + wash*cd_env(t,decay));
    }
}

static void cd_percussion(int kit, int v, uint32_t seed, float *out, int frames) {
    CDFilter beater = cd_filter(CD_BAND,kit == CD_12 ? 1850 : 3200,0.79);
    CDFilter body = cd_filter(CD_BAND, v < 2 ? 530 : kit == CD_12 ? 985 : kit == CD_08 ? 1110 : 1320,1.34);
    CDFilter high = cd_filter(CD_HIGH,v == 11 || v == 15 ? 6400 : kit == CD_08 ? 3230 : 2180,0.73);
    CDFilter air = cd_filter(CD_LOW,kit == CD_12 ? 7820 : 11500,0.86);
    for (int i=0;i<frames;i++) {
        double t=(double)i/CD_RATE, n=cd_noise(&seed);
        double stick=cd_run(&beater,n), shell=cd_run(&body,n);
        double top=cd_run(&air,cd_run(&high,n));
        double y;
        if (v < 2 || (v == 14 && kit == CD_08)) {
            y=cd_bass(kit,v,t,stick,shell);
        } else if (v == 2 || (v == 14 && kit == CD_07)) {
            y=cd_snare(kit,v,t,top,shell,stick);
        } else if (v == 3) {
            y=cd_clap(kit,t,shell,top);
        } else if (v == 9) {
            double p=t*(kit == CD_08 ? 464 : kit == CD_09 ? 578 : kit == CD_07 ? 788 : 652);
            y=(cd_sine(p) + 0.67*cd_sine(1.73*p) + 0.48*cd_sine(3.14*p))*cd_env(t,0.017);
            y+= (1.54*stick+0.74*top)*cd_env(t,0.0038);
        } else if (v == 10) {
            double p=t*(kit == CD_12 ? 544 : 614);
            y=(cd_sine(p) + 0.86*cd_sine(1.54*p) + 0.39*cd_sine(3.39*p))*cd_env(t,0.107)
             +(stick + 0.58*cd_sine(p*5.1))*cd_env(t,0.009);
        } else if (v == 11 || (v == 15 && kit == CD_07)) {
            double movement = kit == CD_08 ? 1.0 : 0.74+0.26*cd_sine(41*t);
            y=top*movement*(1-cd_env(t,kit == CD_08 ? 0.001 : 0.009))*cd_env(t,kit == CD_08 ? 0.025 : 0.046);
        } else if (v == 13) {
            y=cd_sine(2470*t)*cd_env(t,0.021) + (0.38*cd_sine(3430*t) + 0.45*stick)*cd_env(t,0.005);
        } else {
            y=cd_skin(kit,v,t,stick,shell);
        }
        out[i]=(float)y;
    }
}

// The 07 uses an 8/6-bit 25 kHz sample clock and restores the falling
// envelope after conversion. The 09 uses the coarse path only for metal.
// For the 12, approximate individually pitched voice cards with a logarithmic
// 8-bit transfer and brief room reflections on the acoustic drum shells.
static void cd_convert(int kit, int v, float *out, int frames) {
    const bool dmx=kit == CD_12;
    bool metal=v == 4 || v == 5 || v == 12 || v == 13 || (v == 11 && kit == CD_07) || (v == 10 && kit == CD_09);
    if (dmx && (v <= 3 || (v >= 6 && v <= 9))) {
        // Reverse traversal keeps the early reflections non-recursive.
        for(int i=frames-1;i>=0;i--) {
            if (i >= 282) out[i] += 0.145f*out[i-282];
            if (i >= 527) out[i] -= 0.116f*out[i-527];
            if (i >= 951) out[i] += 0.080f*out[i-951];
            if (i >= 1143) out[i] += 0.046f*out[i-1143];
        }
    }
    int clock=kit == CD_07 ? 25000 : kit == CD_09 ? 31000 :
              metal || v == 11 ? 32000 : v < 2 ? 18400 : v >= 6 && v <= 8 ? 16900+(v-6)*3600 : 24100;
    CDFilter pre=cd_filter(CD_LOW,clock*0.41,0.73);
    CDFilter post=cd_filter(CD_LOW,clock*0.411,0.76);
    double peak=0;
    for(int i=0;i<frames;i++) {
        out[i]=(float)cd_run(&pre,out[i]);
        peak=fmax(peak,fabs(out[i]));
    }
    double gain=0.92/fmax(0.0001,peak);
    double levels=metal ? 31 : 127;
    // Recover low-level transients before quantisation. Keep the correction
    // bounded on the last, nearly silent portion of unusually long sounds.
    double tail=(v == 4 ? 0.032 : v == 5 ? 0.19 : metal && v != 13 ? 0.42 :
                 v == 9 ? 0.028 : v == 13 ? 0.061 : v == 1 ? 0.06 : 0.127);
    double step=cd_env(1.0/CD_RATE,tail), env=1, held=0;
    int phase=CD_RATE;
    for(int i=0;i<frames;i++) {
        if (phase >= CD_RATE) {
            phase-=CD_RATE;
            double x=out[i]*gain;
            if (dmx) {
                double level=round(127*log1p(255*fabs(x))/log(256.0));
                held=copysign(expm1(level*(log(256.0)/127))/255.0,x);
            } else {
                x=fmax(-1,fmin(1,x/env));
                held=round(x*levels)/levels;
            }
        }
        phase+=clock;
        out[i]=(float)cd_run(&post,held*(dmx ? 1 : env));
        env=fmax(env*step,0.0001);
    }
}

bool cr_classic_drum(int kit, int voice, float *out, int frames) {
    if (!out || frames < 64 || frames > 4*CD_RATE || voice < 0 || voice >= 16) return false;
    if (kit != CD_08 && kit != CD_09 && kit != CD_07 && kit != CD_12) return false;
    int v=voice;
    uint32_t seed=0xD944B52Bu ^ ((uint32_t)kit*7919u + (uint32_t)(v == 5 ? 4 : v)*791u);
    bool plates=v == 4 || v == 5 || v == 12 || (v == 10 && kit == CD_09)
             || (v == 11 && kit == CD_07) || (v == 13 && kit != CD_08);
    if (kit == CD_08 && (plates || v == 10)) cd_analogue_metal(v,out,frames);
    else if (plates) cd_plates(kit,v,seed,out,frames);
    else cd_percussion(kit,v,seed,out,frames);
    if (kit == CD_07 || kit == CD_12 || (kit == CD_09 && plates)) cd_convert(kit,v,out,frames);

    // Leave room for other hits. Taper the actual slice edges to avoid ticks
    // even when auditioning the sounds directly from the sample library.
    double peak=0;
    for(int i=0;i<frames;i++) {
        double edge=fmin(1,i/12.0)*fmin(1,(frames-1-i)/256.0);
        out[i]=(float)(out[i]*edge);
        peak=fmax(peak,fabs(out[i]));
    }
    if (peak < 0.00001) return false;
    double target=(v < 4 || (kit == CD_07 && v == 14)) ? 0.89 : v == 4 ? 0.54 : v == 5 ? 0.57 : 0.65;
    double trim=target/peak;
    for(int i=0;i<frames;i++) out[i]=(float)(out[i]*trim);
    return true;
}
#endif
