# Third-party audio DSP

Signalsmith Stretch 1.3.2, MIT, upstream commit 88061fd4eda56a2353c5d65c74aa3f4ccf76f9da.
Signalsmith Linear 0.6.6, MIT, upstream commit 7bb1c8f36794d6980080ce817c91f8da8fe56a66.

The vendored headers are unmodified. Light Studio uses the portable FFT implementation, compiles the bridge as optimized C++17, and prepares fixed-length stereo regions outside the audio callback. See the accompanying upstream license files.

https://github.com/Signalsmith-Audio/signalsmith-stretch
https://github.com/Signalsmith-Audio/linear
