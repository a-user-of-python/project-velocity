// flying.js — flight model: momentum velocity, lift/drag, bank-to-turn,
// stall mush, speed-tier throttle cap. Sky Bounty feel, Velocity rules.
const Flight={
 pos:new THREE.Vector3(),vel:new THREE.Vector3(),quat:new THREE.Quaternion(),
 throttle:0.72,speed:0,gLoad:1,stalled:false,
 reset(x,y,z){this.pos.set(x,y,z);this.vel.set(0,0,-120);
  this.quat.identity();this.throttle=0.72;this.speed=120;},
 // input: pitch/roll/yaw -1..1, throttleDelta; dmg: Damage.modifiers()
 step(dt,input,tierMul,dmg){
  const fwd=new THREE.Vector3(0,0,-1).applyQuaternion(this.quat);
  const right=new THREE.Vector3(1,0,0).applyQuaternion(this.quat);
  const up=new THREE.Vector3(0,1,0).applyQuaternion(this.quat);
  this.speed=this.vel.length();
  const auth=clamp(this.speed/150,0.35,1.15); // control authority w/ speed
  const pitchRate=input.pitch*1.15*auth*dmg.pitchAuth;
  const rollRate=input.roll*2.5*auth;
  const yawRate=(input.yaw*0.45-input.roll*0.12)*auth*dmg.yawAuth;
  const dq=new THREE.Quaternion();
  dq.setFromAxisAngle(right,pitchRate*dt);this.quat.premultiply(dq);
  dq.setFromAxisAngle(fwd,-rollRate*dt);this.quat.premultiply(dq);
  dq.setFromAxisAngle(up,yawRate*dt);this.quat.premultiply(dq);
  // auto-level (assisted): gentle roll toward wings-level when no roll input
  if(Math.abs(input.roll)<0.08&&input.assist){
   const bank=Math.asin(clamp(right.y,-1,1));
   dq.setFromAxisAngle(fwd,bank*0.55*dt);this.quat.premultiply(dq);
  }
  // damage roll bias + yaw wander, stronger at speed
  const bias=(dmg.rollBias*clamp(this.speed/220,0.3,1.4))*dt;
  dq.setFromAxisAngle(fwd,bias);this.quat.premultiply(dq);
  dq.setFromAxisAngle(up,dmg.yawWander*Math.sin(performance.now()*0.0013)*dt);
  this.quat.premultiply(dq);
  this.quat.normalize();
  // throttle + thrust, capped by speed tier (actual permitted speed)
  this.throttle=clamp(this.throttle+input.throttleDelta*dt*0.55,0.08,1);
  const maxSpeed=235*tierMul, minSpeed=58;
  const targetSpeed=lerp(minSpeed,maxSpeed,this.throttle)*dmg.thrust;
  const nf=new THREE.Vector3(0,0,-1).applyQuaternion(this.quat);
  const nu=new THREE.Vector3(0,1,0).applyQuaternion(this.quat);
  // velocity aligns toward nose with lag (momentum), lift counters gravity
  const desired=nf.clone().multiplyScalar(Math.max(targetSpeed,this.speed*0.92));
  const align=1-Math.exp(-dt*(1.5+dmg.lift*1.3));
  this.vel.lerp(desired,align*0.55);
  // speed energy: climbing bleeds, diving gains; thrust/drag settle to target
  const climb=nf.y*this.speed;
  let spd=this.vel.length()-climb*dt*0.55;
  spd+=(targetSpeed-spd)*dt*0.5*dmg.thrust;
  spd=clamp(spd,20,520);
  this.vel.setLength(spd);
  // gravity sag at low speed / stall
  const liftFrac=clamp((spd-52)/70,0,1)*dmg.lift;
  this.stalled=spd<68;
  this.vel.y-=9.8*3.2*(1-liftFrac)*dt;
  if(this.stalled)this.vel.y-=26*dt;
  // drag from damage
  this.vel.multiplyScalar(1-dmg.drag*dt*0.05);
  this.pos.addScaledVector(this.vel,dt);
  this.speed=this.vel.length();
  this.gLoad=1+Math.abs(pitchRate)*this.speed/160;
  return {fwd:nf,right:new THREE.Vector3(1,0,0).applyQuaternion(this.quat),up:nu};
 },
};
