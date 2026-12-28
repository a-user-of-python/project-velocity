// hostiles.js — imperfect AI pursuers, tracer fire, lock warning, flares.
// Player has no weapons; evade + flares + terrain only.
const Hostiles={
 list:[],tracers:[],flares:6,flareCd:0,lockT:0,warning:0,spawned:false,
 reset(scene){
  for(const h of this.list)scene.remove(h.jet);
  for(const t of this.tracers)scene.remove(t.mesh);
  this.list=[];this.tracers=[];this.flares=6;this.flareCd=0;
  this.lockT=0;this.warning=0;this.spawned=false;
 },
 cap(elapsed){return elapsed<150?1:elapsed<260?2:elapsed<420?3:4;},
 update(dt,elapsed,playerPos,playerVel,scene,onHit){
  this.flareCd=Math.max(0,this.flareCd-dt);
  if(elapsed>90&&this.list.length<this.cap(elapsed)&&Math.random()<dt*0.25){
   const jet=buildJet(0x4a4f58,0xb03030);
   const a=Math.random()*6.28;
   jet.position.copy(playerPos).add(new THREE.Vector3(Math.sin(a)*900,180+Math.random()*160,Math.cos(a)*900-700));
   scene.add(jet);
   this.list.push({jet,vel:new THREE.Vector3(0,0,-150),fireCd:2+Math.random()*2,
    err:new THREE.Vector3(),errT:0,skill:0.45+Math.min(0.4,elapsed/900)});
   if(!this.spawned){this.spawned=true;UI.banner("⚠ HOSTILE AIRCRAFT INBOUND","Evade — flares on LB / F key");}
  }
  this.warning=0;
  for(const h of this.list){
   const toP=playerPos.clone().sub(h.jet.position),dist=toP.length();
   h.errT-=dt;
   if(h.errT<=0){h.errT=0.7+Math.random()*0.8; // perception error, refreshed late
    h.err.set((Math.random()-0.5)*160,(Math.random()-0.5)*90,(Math.random()-0.5)*160);}
   const aim=playerPos.clone().addScaledVector(playerVel,dist/420*h.skill).add(h.err);
   const want=aim.sub(h.jet.position).normalize().multiplyScalar(215);
   // keep standoff: don't ram, break off when too close
   if(dist<190)want.add(toP.clone().normalize().multiplyScalar(-160));
   h.vel.lerp(want,1-Math.exp(-dt*0.85));
   h.jet.position.addScaledVector(h.vel,dt);
   const ground=World.height(h.jet.position.x,h.jet.position.z,0)+60;
   if(h.jet.position.y<ground)h.jet.position.y=ground;
   h.jet.lookAt(h.jet.position.clone().add(h.vel));
   h.jet.rotateY(Math.PI); // jet nose is -Z local; lookAt aims +Z
   // firing: only with rough alignment, bursts, tracers are dodgeable
   h.fireCd-=dt;
   const align=h.vel.clone().normalize().dot(toP.clone().normalize());
   if(dist<950&&dist>170&&align>0.93&&h.fireCd<=0){
    h.fireCd=0.55+Math.random()*0.9;
    this.warning=1;
    for(let i=0;i<4;i++)this.spawnTracer(scene,h,playerPos,playerVel,i*0.07);
   }
   if(dist<1200)this.warning=Math.max(this.warning,0.45);
  }
  // tracers
  for(let i=this.tracers.length-1;i>=0;i--){
   const t=this.tracers[i];t.delay-=dt;
   if(t.delay>0){t.mesh.visible=false;continue;}
   t.mesh.visible=true;t.life-=dt;
   t.mesh.position.addScaledVector(t.vel,dt);
   if(t.mesh.position.distanceTo(playerPos)<13){
    // hit location by relative side/height
    const rel=t.mesh.position.clone().sub(playerPos);
    const part=rel.y>2.5?(Math.random()<0.5?"finL":"finR"):
     Math.abs(rel.x)>3?(rel.x<0?"wingL":"wingR"):
     rel.z>4?(Math.random()<0.5?"stabL":"stabR"):
     Math.random()<0.4?"engine"+(Math.random()<0.5?"L":"R"):"fuselage";
    onHit(part,0.16+Math.random()*0.14);
    scene.remove(t.mesh);this.tracers.splice(i,1);continue;
   }
   if(t.life<=0){scene.remove(t.mesh);this.tracers.splice(i,1);}
  }
  this.lockT=this.warning>0.8?this.lockT+dt:Math.max(0,this.lockT-dt*2);
 },
 spawnTracer(scene,h,playerPos,playerVel,delay){
  const mesh=new THREE.Mesh(new THREE.SphereGeometry(0.55,8,6),
   new THREE.MeshBasicMaterial({color:0xffd27a}));
  mesh.scale.set(1,1,7);mesh.position.copy(h.jet.position);
  const target=playerPos.clone().addScaledVector(playerVel,0.55)
   .add(new THREE.Vector3((Math.random()-0.5)*70,(Math.random()-0.5)*44,(Math.random()-0.5)*70));
  const vel=target.sub(h.jet.position).normalize().multiplyScalar(620);
  mesh.lookAt(mesh.position.clone().add(vel));
  scene.add(mesh);
  this.tracers.push({mesh,vel,life:2.6,delay});
 },
 deployFlare(scene,playerPos){
  if(this.flares<=0||this.flareCd>0)return false;
  this.flares--;this.flareCd=1.1;
  // flares break tracking: big perception error + fire pause
  for(const h of this.list){
   h.err.set((Math.random()-0.5)*700,(Math.random()-0.5)*300,(Math.random()-0.5)*700);
   h.errT=2.6;h.fireCd=Math.max(h.fireCd,2.2);
  }
  this.lockT=0;
  for(let i=0;i<14;i++){
   const m=new THREE.Mesh(new THREE.SphereGeometry(0.5,6,5),
    new THREE.MeshBasicMaterial({color:0xffc060,transparent:true}));
   m.position.copy(playerPos);
   scene.add(m);
   this.tracers.push({mesh:m,vel:new THREE.Vector3((Math.random()-0.5)*60,-30-Math.random()*40,(Math.random()-0.5)*60),
    life:1.6,delay:0,flare:true});
  }
  return true;
 },
};
