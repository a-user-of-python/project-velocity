// util.js — math, seeded RNG, noise
const clamp=(v,a,b)=>v<a?a:v>b?b:v, lerp=(a,b,t)=>a+(b-a)*t;
const smooth=t=>t*t*(3-2*t), sstep=(a,b,x)=>smooth(clamp((x-a)/(b-a),0,1));
function hash2(x,y,s){let h=Math.sin(x*127.1+y*311.7+s*74.7)*43758.5453;return h-Math.floor(h);}
function vnoise(x,y,s){const xi=Math.floor(x),yi=Math.floor(y),xf=x-xi,yf=y-yi,u=smooth(xf),v=smooth(yf);
 return lerp(lerp(hash2(xi,yi,s),hash2(xi+1,yi,s),u),lerp(hash2(xi,yi+1,s),hash2(xi+1,yi+1,s),u),v);}
function fbm(x,y,s,oct){let a=0.5,f=1,sum=0,n=0;for(let i=0;i<(oct||5);i++){sum+=a*vnoise(x*f,y*f,s+i*17);n+=a;a*=0.5;f*=2.03;}return sum/n;}
function ridged(x,y,s,oct){let a=0.5,f=1,sum=0,n=0;for(let i=0;i<(oct||5);i++){const v=1-Math.abs(2*vnoise(x*f,y*f,s+i*31)-1);sum+=a*v*v;n+=a;a*=0.5;f*=2.1;}return sum/n;}
function mulberry(seed){let a=seed>>>0;return()=>{a|=0;a=a+0x6D2B79F5|0;let t=Math.imul(a^a>>>15,1|a);t=t+Math.imul(t^t>>>7,61|t)^t;return((t^t>>>14)>>>0)/4294967296;};}
const fmtTime=s=>{s=Math.floor(s);return Math.floor(s/60)+":"+String(s%60).padStart(2,"0");};
