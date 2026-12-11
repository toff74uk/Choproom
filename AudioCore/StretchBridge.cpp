// Offline, bounded-region time/pitch rendering. No calls from the audio callback.
#include <algorithm>
#include <cmath>
#include <cassert>
#include <cstdint>
#include "vendor/signalsmith-stretch.h"

namespace {
struct Input {
    const float *source;
    int frames,offset;
    bool reverse;
    struct Channel {
        const Input *in; int ch;
        float operator[](int i) const {
            int n=i+in->offset;
            if(n<0||n>=in->frames)return 0;
            return in->source[2*(in->reverse?in->frames-1-n:n)+ch];
        }
    };
    Channel operator[](int ch) const {return {this,ch};}
};
struct Output {
    float *dest;int offset;
    struct Channel {
        float *dest;int offset,ch;
        float &operator[](int i) const {return dest[2*(offset+i)+ch];}
    };
    Channel operator[](int ch) const {return {dest,offset,ch};}
};
}
extern "C" bool cr_hq_stretch(const float *source,int inputFrames,float *dest,int outputFrames,
                               int semitones,bool reverse) {
    if(!source||!dest||inputFrames<=0||outputFrames<=0)return false;
    try {
        if(inputFrames==outputFrames && semitones==0) {
            for(int i=0;i<inputFrames;i++)for(int c=0;c<2;c++)
                dest[2*i+c]=source[2*(reverse?inputFrames-1-i:i)+c];
            return true;
        }
        signalsmith::stretch::SignalsmithStretch<float> stretch(0x51f15e5dL);
        // Retain spectral resolution for chords/whole loops; shorter windows
        // for genuinely short chops, where the default 120 ms window is excessive.
        int shortest=std::min(inputFrames,outputFrames);
        if(shortest>=10584)stretch.presetDefault(2,44100.f);
        else {
            int window=std::max(128,std::min(5292,shortest/2));
            stretch.configure(2,window,std::max(32,window/4));
        }
        stretch.setTransposeSemitones(float(semitones));
        const double rate=double(inputFrames)/outputFrames;
        Input in{source,inputFrames,0,reverse};
        Output out{dest,0};
        // Aligned preroll and a flush avoid a leading latency gap or a truncated tail.
        // Input's bounds are the selected region; adjacent material is never read.
        int seek=stretch.outputSeekLength(float(rate));
        stretch.outputSeek(in,seek);
        int body=std::max(0,outputFrames-stretch.intervalSamples());
        int inputEnd=int(std::llround((body+stretch.outputLatency())*rate))+stretch.inputLatency();
        in.offset=seek;
        stretch.process(in,std::max(0,inputEnd-seek),out,body);
        out.offset=body;
        stretch.flush(out,outputFrames-body);
        for(int i=0;i<outputFrames*2;i++)if(!std::isfinite(dest[i]))return false;
        return true;
    } catch(...) {return false;}
}
