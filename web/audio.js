// audio.js — procedural WebAudio: engine, wind, warnings, flares, impacts.
const AudioSys={
 ctx:null,master:null,engineOsc:null,engineGain:null,windGain:null,muted:false,
 init(){
  if(this.ctx)return;
  try{
   this.ctx=new(window.AudioContext||window.webkitAudioContext)();
   this.master=this.ctx.createGain();this.master.gain.value=0.5;
   this.master.connect(this.ctx.destination);
   const o=this.engineOsc=this.ctx.createOscillator();o.type="sawtooth";o.frequency.value=64;
   const f=this.ctx.createBiquadFilter();f.type="lowpass";f.frequency.value=420;
   this.engineGain=this.ctx.createGain();this.engineGain.gain.value=0;
   o.connect(f).connect(this.engineGain).connect(this.master);o.start();
   const buf=this.ctx.createBuffer(1,this.ctx.sampleRate*2,this.ctx.sampleRate);
   const d=buf.getChannelData(0);for(let i=0;i<d.length;i++)d[i]=Math.random()*2-1;
   const noise=this.ctx.createBufferSource();noise.buffer=buf;noise.loop=true;
   const nf=this.ctx.createBiquadFilter();nf.type="bandpass";nf.frequency.value=900;
   this.windGain=this.ctx.createGain();this.windGain.gain.value=0;
   noise.connect(nf).connect(this.windGain).connect(this.master);noise.start();
  }catch(e){}
 },
 update(throttle,speed,playing){
  if(!this.ctx)return;
  const t=this.ctx.currentTime;
  this.engineOsc.frequency.setTargetAtTime(52+throttle*66+speed*0.05,t,0.1);
  this.engineGain.gain.setTargetAtTime(playing?0.05+throttle*0.075:0,t,0.15);
  this.windGain.gain.setTargetAtTime(playing?clamp(speed/2600,0,0.16):0,t,0.2);
 },
 blip(freq,dur,type,vol){
  if(!this.ctx||this.muted)return;
  const o=this.ctx.createOscillator(),g=this.ctx.createGain();
  o.type=type||"sine";o.frequency.value=freq;
  g.gain.setValueAtTime(vol||0.16,this.ctx.currentTime);
  g.gain.exponentialRampToValueAtTime(0.001,this.ctx.currentTime+dur);
  o.connect(g).connect(this.master);o.start();o.stop(this.ctx.currentTime+dur);
 },
 warn(){this.blip(880,0.14,"square",0.08);setTimeout(()=>this.blip(880,0.14,"square",0.08),180);},
 hit(){this.blip(90,0.35,"sawtooth",0.3);},
 flare(){this.blip(1400,0.25,"sine",0.1);},
 tier(){this.blip(660,0.16,"sine",0.14);setTimeout(()=>this.blip(990,0.22,"sine",0.14),140);},
};
