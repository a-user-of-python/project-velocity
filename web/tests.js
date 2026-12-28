// minimal THREE math stub
class V3{constructor(x=0,y=0,z=0){this.x=x;this.y=y;this.z=z}
 set(x,y,z){this.x=x;this.y=y;this.z=z;return this} clone(){return new V3(this.x,this.y,this.z)}
 copy(v){this.x=v.x;this.y=v.y;this.z=v.z;return this}
 add(v){this.x+=v.x;this.y+=v.y;this.z+=v.z;return this}
 addScaledVector(v,s){this.x+=v.x*s;this.y+=v.y*s;this.z+=v.z*s;return this}
 multiplyScalar(s){this.x*=s;this.y*=s;this.z*=s;return this}
 length(){return Math.hypot(this.x,this.y,this.z)}
 setLength(l){const c=this.length()||1;return this.multiplyScalar(l/c)}
 lerp(v,t){this.x+=(v.x-this.x)*t;this.y+=(v.y-this.y)*t;this.z+=(v.z-this.z)*t;return this}
 applyQuaternion(q){ // rotate via quaternion
  const{x,y,z}=this,{x:qx,y:qy,z:qz,w:qw}=q;
  const ix=qw*x+qy*z-qz*y,iy=qw*y+qz*x-qx*z,iz=qw*z+qx*y-qy*x,iw=-qx*x-qy*y-qz*z;
  this.x=ix*qw+iw*-qx+iy*-qz-iz*-qy;this.y=iy*qw+iw*-qy+iz*-qx-ix*-qz;
  this.z=iz*qw+iw*-qz+ix*-qy-iy*-qx;return this}}
class Q{constructor(){this.x=0;this.y=0;this.z=0;this.w=1}
 identity(){this.x=this.y=this.z=0;this.w=1;return this}
 setFromAxisAngle(a,ang){const s=Math.sin(ang/2);this.x=a.x*s;this.y=a.y*s;this.z=a.z*s;this.w=Math.cos(ang/2);return this}
 premultiply(q){const a=this,b=q;
  const x=a.w*b.x+a.x*b.w+a.y*b.z-a.z*b.y,y=a.w*b.y-a.x*b.z+a.y*b.w+a.z*b.x,
        z=a.w*b.z+a.x*b.y-a.y*b.x+a.z*b.w,w=a.w*b.w-a.x*b.x-a.y*b.y-a.z*b.z;
  this.x=x;this.y=y;this.z=z;this.w=w;return this}
 normalize(){const l=Math.hypot(this.x,this.y,this.z,this.w);this.x/=l;this.y/=l;this.z/=l;this.w/=l;return this}}
global.THREE={Vector3:V3,Quaternion:Q};
global.localStorage={_:{},getItem(k){return this._[k]||null},setItem(k,v){this._[k]=v}};
const fs=require('fs'),dir=__dirname+'/';
for(const m of['util','terrain','flying','damage','scoring'])
 eval(fs.readFileSync(dir+m+'.js','utf8').replace(/^const (\w+)=/gm,'global.$1='));
let fails=0;const ok=(c,m)=>{if(!c){console.log('FAIL',m);fails++}};
// corridor fairness sweep: floor navigable along centerline, several seeds
for(const seed of[1,42,20261228,777,99999]){World.reset(seed,0);
 for(let d=0;d<90000;d+=2500){const z=-d,x=World.centerX(z);
  const h=World.height(x,z,d);
  ok(h<World.floorY(z)+60,'floor blocked seed'+seed+' d'+d+' h'+h);
  ok(World.halfWidth(d)>=330,'corridor too narrow');}}
// flight: straight 10s gains distance, stays sane
World.reset(20261228,0);Flight.reset(World.centerX(0),400,0);Damage.reset();
for(let i=0;i<600;i++)Flight.step(1/60,{pitch:0,roll:0,yaw:0,throttleDelta:0,assist:true},1,Damage.modifiers());
ok(Flight.pos.z<-800,'flight distance '+Flight.pos.z);
ok(Flight.speed>90&&Flight.speed<260,'speed '+Flight.speed);
// tier raises permitted speed
Flight.reset(0,400,0);Flight.throttle=1;
for(let i=0;i<900;i++)Flight.step(1/60,{pitch:0,roll:0,yaw:0,throttleDelta:0,assist:true},2,Damage.modifiers());
ok(Flight.speed>330,'tier2 speed '+Flight.speed);
// damage modifiers direction
Damage.reset();Damage.hit('wingL',0.8);
ok(Damage.modifiers().rollBias>0.5,'roll bias');
ok(Damage.modifiers().lift<0.8,'lift loss');
// scoring tiers + placement
Scoring.reset();let up=false;
for(let i=0;i<60*50;i++)up=Scoring.update(1/60,180,200)||up;
ok(Scoring.tier>=1&&up,'tier unlock');
Scoring.save={};for(let r=0;r<3;r++){Scoring.reset();Scoring.score=13000;Scoring.time=180;
 const res=Scoring.finishRound(false);if(r<2)ok(res.placement===r+1,'placement');}
ok(Scoring.save.rating>600,'rating '+Scoring.save.rating);
console.log(fails?fails+' FAILURES':'ALL LOGIC TESTS PASS');
