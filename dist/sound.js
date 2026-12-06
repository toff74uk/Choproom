// The starter kit is synthesised locally. No sample downloads are required.
export const RATE = 44100;
const tau = Math.PI * 2;
const spb = 60 / 96;
export const names = ['Velvet Kick','Dust Snare','Rim Shot','Low Tom','Closed Hat','Open Hat','Cabasa','Cowbell','Sub Bass','Glass Keys','Chord Stab','Pluck','Dusty Break','Night Drive','Tape Chords','Top Loop'];
const durations = [.58,.36,.19,.48,.16,.6,.32,.4,.95,1.36,.92,.62,spb*4,spb*4,spb*4,spb*4];

function oneShot(id, rand) {
  const out = new Float32Array(Math.round(durations[id]*RATE));
  let last = 0;
  for(let i=0;i<out.length;i++){
    const t=i/RATE, noise=rand()*2-1, bright=noise-last;
    last=noise;
    let x=0, env=1;
    switch(id){
      case 0: x=Math.sin(tau*(47*t+1.8*(1-Math.exp(-t*56))))+.13*noise*Math.exp(-t*125);env=Math.exp(-t*10);break;
      case 1: x=.57*noise+.43*Math.sin(tau*(170*t+.45*(1-Math.exp(-t*54))))*Math.exp(-t*8);env=Math.exp(-t*14);break;
      case 2: x=(Math.sin(tau*420*t)+.62*Math.sin(tau*1520*t))*.62+.22*noise;env=Math.exp(-t*36);break;
      case 3: x=Math.sin(tau*(73*t+1.4*(1-Math.exp(-t*24))));env=Math.exp(-t*9);break;
      case 4: case 5: x=.45*bright+.12*Math.sign(Math.sin(tau*6700*t)*Math.sin(tau*3790*t));env=Math.exp(-t*(id===4?39:9));break;
      case 6: x=bright*.48;env=Math.exp(-t*10)*Math.pow(Math.sin(Math.PI*Math.min(1,t/.08)),2)+.7*Math.exp(-Math.pow((t-.14)/.046,2));break;
      case 7: x=.5*Math.tanh(3*Math.sin(tau*527*t))+.32*Math.tanh(3*Math.sin(tau*796*t));env=Math.exp(-t*15);break;
      case 8: x=.77*Math.sin(tau*55*t)+.2*Math.sin(tau*110*t)+.12*Math.sin(tau*165*t)*Math.exp(-t*9);env=Math.exp(-t*3.4);break;
      case 9: x=.55*Math.sin(tau*330*t+2*Math.exp(-t*5)*Math.sin(tau*660*t))+.23*Math.sin(tau*493.9*t)+.2*Math.sin(tau*392*t);env=Math.exp(-t*3.2);break;
      case 10: x=[220,261.63,329.63,392].reduce((s,f)=>s+Math.sin(tau*f*t)+.25*Math.sin(2*tau*f*t),0)/4;env=Math.exp(-t*5.5);break;
      case 11: x=Math.sin(tau*440*t+.9*Math.exp(-t*4)*Math.sin(tau*884*t));env=Math.exp(-t*10.5);break;
    }
    out[i]=x*env*Math.min(1,t/.0015)*Math.min(1,(out.length-i)/(RATE*.006));
  }
  return out;
}
export function factorySounds(){
  let seed=143;
  const rand=()=>(seed=(Math.imul(seed,1664525)+1013904223)>>>0)/4294967296;
  const samples=[];
  for(let i=0;i<12;i++)samples.push(oneShot(i,rand));
  for(let i=12;i<16;i++){
    const loop=new Float32Array(Math.round(durations[i]*RATE));
    const add=(which,beat,gain=1,pitch=1)=>{
      const start=Math.round(beat*spb*RATE), src=samples[which];
      for(let j=0;j+start<loop.length&&j*pitch<src.length;j++)loop[start+j]+=src[Math.floor(j*pitch)]*gain;
    };
    for(let step=0;step<16;step++){
      const beat=step/4+(step%2?.028:0);
      if(i===12){if([0,6,10].includes(step))add(0,beat,.95);if([4,12,15].includes(step))add(1,beat,step===15?.3:.75);if(step%2===0||step===11)add(4,beat,step%4===0?.38:.23);if(step===14)add(5,beat,.2)}
      if(i===13){if(step%4===0)add(0,beat,.8);if([0,3,7,10,14].includes(step))add(8,beat,.5,[1,1.5,1.2,2][Math.floor(step/4)]);if(step%4===2)add(5,beat,.31)}
      if(i===14&&[0,3,7,10,14].includes(step))add(step===7?9:10,beat,.77,[1,.89,1.12,.89][Math.floor(step/4)]);
      if(i===15){if(step%2===0)add(4,beat,.5);if([1,5,11,15].includes(step))add(6,beat,.5);if(step%4===2)add(7,beat,.22)}
    }
    samples.push(loop);
  }
  return new Map(samples.map((data,i)=>{
    let peak=.001; for(const value of data)peak=Math.max(peak,Math.abs(value));
    for(let j=0;j<data.length;j++)data[j]*=.89/peak;
    return ['f'+i,{name:names[i].toLowerCase().replaceAll(' ','_')+'.wav',data,rate:RATE,duration:data.length/RATE,channels:1}];
  }));
}

export const effects={
  compressor:{name:'Compressor',color:'#b098df',param:'Threshold',min:-54,max:0,step:1,initial:-18,unit:'dB',icon:'compress'},
  filter:{name:'Low-pass filter',color:'#7bcbb5',param:'Cutoff',min:100,max:18000,step:50,initial:8200,unit:'Hz',icon:'filter'},
  reverb:{name:'Reverb',color:'#e6ac76',param:'Mix',min:0,max:80,step:1,initial:16,unit:'%',icon:'reverb'},
  delay:{name:'Tape delay',color:'#e5aa70',param:'Echo mix',min:0,max:80,step:1,initial:25,unit:'%',icon:'delay'},
  drive:{name:'Distortion',color:'#ff78a5',param:'Drive',min:0,max:100,step:1,initial:35,unit:'%',icon:'drive'},
  highpass:{name:'High-pass filter',color:'#75c9b8',param:'Cutoff',min:25,max:6000,step:25,initial:250,unit:'Hz',icon:'filter'},
  crush:{name:'Bitcrusher',color:'#d5b86f',param:'Resolution',min:3,max:12,step:1,initial:7,unit:'bit',icon:'crush'},
  chorus:{name:'Chorus',color:'#a39eea',param:'Depth',min:0,max:100,step:1,initial:40,unit:'%',icon:'wave'}
};
export const makeFx=(type,on=true)=>({type,on,value:effects[type].initial});
export const startRack=()=>[makeFx('compressor'),makeFx('filter'),makeFx('reverb',false)];
export function displayValue(fx){const unit=effects[fx.type].unit;return unit==='Hz'&&fx.value>=1000?(fx.value/1000).toFixed(1)+' kHz':fx.value+(unit==='%'?'%':' '+unit)}

let ac,master,meters,ir;
const chains=new Map(), voices=new Map();
export function context(){
  if(!ac){
    ac=new (window.AudioContext||window.webkitAudioContext)({latencyHint:'interactive'});
    master=ac.createGain(); master.gain.value=.72;
    const limiter=ac.createDynamicsCompressor();limiter.threshold.value=-3;limiter.knee.value=2;limiter.ratio.value=16;
    const split=ac.createChannelSplitter(2);
    meters=[0,1].map(channel=>{const meter=ac.createAnalyser();meter.fftSize=256;split.connect(meter,channel);return meter});
    master.connect(limiter);limiter.connect(ac.destination);limiter.connect(split);
  }
  if(ac.state!=='running')ac.resume().catch(()=>{});
  return ac;
}
function impulse(){
  if(ir)return ir;
  ir=ac.createBuffer(2,Math.floor(ac.sampleRate*1.75),ac.sampleRate);
  for(let c=0;c<2;c++){const a=ir.getChannelData(c);for(let i=0;i<a.length;i++)a[i]=(Math.random()*2-1)*Math.pow(1-i/a.length,2.8)}
  return ir;
}
function buildChain(list){
  const nodes=[],lfos=[],make=(type)=>{const n=ac[type]();nodes.push(n);return n};
  const input=make('createGain');let tail=input;
  for(const fx of list.filter(x=>x.on)){
    const v=fx.value;let n;
    switch(fx.type){
      case 'compressor':n=make('createDynamicsCompressor');n.threshold.value=v;n.ratio.value=4;n.attack.value=.008;n.release.value=.13;break;
      case 'filter':case 'highpass':n=make('createBiquadFilter');n.type=fx.type==='filter'?'lowpass':'highpass';n.frequency.value=Math.min(v,ac.sampleRate*.47);n.Q.value=.72;break;
      case 'crush':case 'drive':{
        n=make('createWaveShaper');const curve=new Float32Array(4097),steps=2**(v-1),drive=1+v*.18;
        for(let i=0;i<curve.length;i++){const x=i/2048-1;curve[i]=fx.type==='drive'?Math.tanh(x*drive)/Math.tanh(drive):Math.round(x*steps)/steps}
        n.curve=curve;break;
      }
      default:{
        const output=make('createGain'),wet=make('createGain'),dry=make('createGain');let processor;
        if(fx.type==='reverb'){processor=make('createConvolver');processor.buffer=impulse()}
        else{
          processor=make('createDelay');processor.delayTime.value=fx.type==='delay'?.234375:.018;
          if(fx.type==='delay'){const fb=make('createGain');fb.gain.value=.38;const tone=make('createBiquadFilter');tone.frequency.value=3400;processor.connect(tone);tone.connect(fb);fb.connect(processor)}
          else{const lfo=make('createOscillator'),depth=make('createGain');depth.gain.value=.006*v/100;lfo.frequency.value=.85;lfo.connect(depth);depth.connect(processor.delayTime);lfo.start();lfos.push(lfo)}
        }
        wet.gain.value=fx.type==='chorus'?.42:v/100;dry.gain.value=1-wet.gain.value*.4;
        tail.connect(dry);dry.connect(output);tail.connect(processor);processor.connect(wet);wet.connect(output);tail=output;continue;
      }
    }
    tail.connect(n);tail=n;
  }
  tail.connect(master);
  return {input,dispose(){lfos.forEach(n=>n.stop());nodes.forEach(n=>n.disconnect())}};
}
export function release(key){
  const voice=voices.get(key);if(!voice)return;
  voice.gain.gain.cancelScheduledValues(ac.currentTime);voice.gain.gain.setTargetAtTime(0,ac.currentTime,.002);
  try{voice.src.stop(ac.currentTime+.015)}catch{}
  voices.delete(key);
}
export function invalidate(key){const c=chains.get(key);if(c){release(key);c.dispose();chains.delete(key)}}
export function silence(){for(const key of voices.keys())release(key);for(const key of chains.keys())invalidate(key)}
export function trigger(key,pad,sound){
  context();release(key);
  if(!sound.buf){sound.buf=ac.createBuffer(1,sound.data.length,sound.rate);sound.buf.copyToChannel(sound.data,0)}
  if(!chains.has(key))chains.set(key,buildChain(pad.fx));
  const src=ac.createBufferSource(),gain=ac.createGain();src.buffer=sound.buf;
  src.connect(gain);gain.connect(chains.get(key).input);
  const length=pad.end-pad.start,t=ac.currentTime,fade=Math.min(.003,length/4);
  gain.gain.setValueAtTime(0,t);gain.gain.linearRampToValueAtTime(1,t+fade);gain.gain.setValueAtTime(1,t+length-fade);gain.gain.linearRampToValueAtTime(0,t+length);
  src.start(t,pad.start,length);voices.set(key,{src,gain});
  src.onended=()=>{src.disconnect();gain.disconnect();if(voices.get(key)?.src===src)voices.delete(key)};
  return {time:t,start:pad.start,end:pad.end,key,src};
}
export function playTime(play){return play&&ac&&voices.get(play.key)?.src===play.src?play.start+ac.currentTime-play.time:null}
const meterData=new Float32Array(256);
export function peak(channel){if(!meters)return 0;meters[channel].getFloatTimeDomainData(meterData);let p=0;for(const x of meterData)p=Math.max(p,Math.abs(x));return p}
export function base64(bytes){let s='';for(let i=0;i<bytes.length;i+=24576)s+=String.fromCharCode(...bytes.subarray(i,i+24576));return btoa(s)}
export async function decode(bytes,name){
  const buf=await context().decodeAudioData(bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.byteLength));
  if(buf.duration<.005)throw new Error('Choose a sample at least 5 ms long.');
  return {buf,data:buf.getChannelData(0),rate:buf.sampleRate,duration:buf.duration,channels:buf.numberOfChannels,name,bytes};
}
