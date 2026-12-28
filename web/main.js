// main.js — game orchestration: states, cameras, collisions, round flow.
const Game={
 state:"title",practice:false,cameraMode:"chase",seed:20261228,theme:0,
 jet:null,trailL:null,trailR:null,time:0,shake:0,settings:{assist:true,invertY:false,sensitivity:1,quality:"auto"},
 init(){
  const saved=JSON.parse(localStorage.getItem("velocity-settings")||"null");
  if(saved)this.settings={...this.settings,...saved};
  Damage.simplified=!!this.settings.simplified;
  World.reset(this.seed,this.theme);
  Gfx.init(document.getElementById("game"));
  this.jet=buildJet(0xd8dde2,0x2a6fc4);Gfx.scene.add(this.jet);
  this.trailL=new Trail(Gfx.scene,0xffffff,0.5);
  this.trailR=new Trail(Gfx.scene,0xffffff,0.5);
  Input.init();this.bindUI();this.bindTouch();
  this.placeAtStart();UI.show("title");this.refreshTitle();
  addEventListener("resize",()=>Gfx.resize());
  this.last=performance.now();
  requestAnimationFrame(t=>this.frame(t));
  if(location.search.includes("autostart"))this.startRound(false);
  if(location.search.includes("shot")){this.startRound(false);
   Flight.pos.y+=120;setTimeout(()=>{window.__shotReady=true;},2500);}
 },
 placeAtStart(){
  const z=0,x=World.centerX(z);
  Flight.reset(x,World.floorY(z)+260,z);
  this.jet.position.copy(Flight.pos);this.jet.quaternion.copy(Flight.quat);
  Gfx.update(Flight.pos,0,0);
 },
 refreshTitle(){
  UI.el("title-rating").textContent=Scoring.ratingText()+
   (Scoring.save.best?" · Best "+Scoring.save.best.toLocaleString():"");
  UI.el("btn-theme").textContent="Terrain: "+World.themes[this.theme].name;
  UI.el("seed-input").value=this.seed;
 },
 bindUI(){
  const on=(id,fn)=>UI.el(id).addEventListener("click",()=>{AudioSys.init();fn();});
  on("btn-fly",()=>this.startRound(false));
  on("btn-practice",()=>this.startRound(true));
  on("btn-daily",()=>{this.seed=parseInt(new Date().toISOString().slice(0,10).replaceAll("-",""));
   this.refreshTitle();this.startRound(false);});
  on("btn-theme",()=>{this.theme=(this.theme+1)%4;this.applyTheme();this.refreshTitle();});
  on("btn-help",()=>UI.show("help"));
  on("btn-help-back",()=>UI.show("title"));
  on("btn-settings",()=>{this.refreshSettings();UI.show("settings");});
  on("btn-settings-back",()=>UI.show(this.state==="paused"?"pause":"title"));
  on("btn-resume",()=>this.resume());
  on("btn-restart",()=>this.startRound(this.practice));
  on("btn-quit",()=>this.toTitle());
  on("btn-again",()=>this.startRound(this.practice));
  on("btn-end-menu",()=>this.toTitle());
  on("btn-pause",()=>this.pause());
  on("btn-camera",()=>this.toggleCamera());
  on("btn-flare",()=>this.flare());
  UI.el("seed-input").addEventListener("change",e=>{
   this.seed=parseInt(e.target.value)||this.seed;World.reset(this.seed,this.theme);
   Gfx.chunks.forEach(c=>c.zIndex=null);Gfx.treeZ=null;this.placeAtStart();});
  for(const key of["assist","invertY","simplified"]){
   UI.el("set-"+key).addEventListener("click",()=>{
    this.settings[key]=!this.settings[key];
    Damage.simplified=!!this.settings.simplified;this.saveSettings();this.refreshSettings();});
  }
 },
 refreshSettings(){
  for(const key of["assist","invertY","simplified"])
   UI.el("set-"+key).textContent=(key==="assist"?"Flight assist":key==="invertY"?"Invert pitch":"Simplified damage")+
    ": "+(this.settings[key]?"ON":"OFF");
 },
 saveSettings(){localStorage.setItem("velocity-settings",JSON.stringify(this.settings));},
 applyTheme(){
  World.reset(this.seed,this.theme);
  const th=World.themes[this.theme];
  Gfx.scene.fog.color.set(th.fog);
  Gfx.sun.color.set(th.sun);
  Gfx.trees.material.color.set(th.tree);
  Gfx.water.material.uniforms.colDeep.value.set(th.water);
  Gfx.chunks.forEach(c=>c.zIndex=null);Gfx.treeZ=null;this.placeAtStart();
 },
 bindTouch(){
  const zone=UI.el("stick-zone"),nub=UI.el("stick-nub");
  const setNub=(dx,dy)=>nub.style.transform=`translate(${dx*44}px,${dy*44}px)`;
  zone.addEventListener("touchstart",e=>{e.preventDefault();AudioSys.init();
   const t=e.changedTouches[0];Input.touch.id=t.identifier;Input.touch.active=true;
   this.touchOrigin={x:t.clientX,y:t.clientY};},{passive:false});
  zone.addEventListener("touchmove",e=>{e.preventDefault();
   for(const t of e.changedTouches)if(t.identifier===Input.touch.id){
    Input.touch.x=clamp((t.clientX-this.touchOrigin.x)/70,-1,1);
    Input.touch.y=clamp((t.clientY-this.touchOrigin.y)/70,-1,1);
    setNub(Input.touch.x,Input.touch.y);}},{passive:false});
  const end=e=>{for(const t of e.changedTouches)if(t.identifier===Input.touch.id){
   Input.touch.active=false;Input.touch.x=Input.touch.y=0;setNub(0,0);}};
  zone.addEventListener("touchend",end);zone.addEventListener("touchcancel",end);
  const thr=UI.el("throttle-zone");
  thr.addEventListener("touchstart",e=>{e.preventDefault();AudioSys.init();
   this.thrY=e.changedTouches[0].clientY;},{passive:false});
  thr.addEventListener("touchmove",e=>{e.preventDefault();
   const y=e.changedTouches[0].clientY;
   Flight.throttle=clamp(Flight.throttle+(this.thrY-y)*0.004,0.08,1);this.thrY=y;},
   {passive:false});
 },
 startRound(practice){
  AudioSys.init();this.practice=practice;
  World.reset(this.seed,this.theme);
  Gfx.chunks.forEach(c=>c.zIndex=null);Gfx.treeZ=null;
  Damage.reset();Damage.applyVisual(this.jet);
  Scoring.reset();Hostiles.reset(Gfx.scene);
  this.trailL.clear();this.trailR.clear();
  this.placeAtStart();this.state="flying";UI.show("flying");
  UI.banner(practice?"PRACTICE FLIGHT":"VELOCITY",
   "Survive the valley · speed tiers unlock as you fly");
 },
 pause(){if(this.state!=="flying")return;this.state="paused";UI.show("pause");},
 resume(){if(this.state!=="paused")return;this.state="flying";UI.show("flying");},
 toTitle(){this.state="title";Hostiles.reset(Gfx.scene);this.placeAtStart();
  UI.show("title");this.refreshTitle();},
 back(){
  if(UI.screen==="help"||UI.screen==="settings")
   UI.show(this.state==="paused"?"pause":"title");
  else if(UI.screen==="pause")this.resume();
 },
 toggleCamera(){
  this.cameraMode=this.cameraMode==="chase"?"cockpit":"chase";
  UI.toast(this.cameraMode==="cockpit"?"Cockpit camera":"Chase camera");
 },
 flare(){
  if(this.state!=="flying")return;
  if(Hostiles.deployFlare(Gfx.scene,Flight.pos)){AudioSys.flare();Input.rumble("fire",0.35);}
  else UI.toast(Hostiles.flares<=0?"No flares left":"Flares reloading…");
 },
 endRound(reason){
  this.state="ended";
  const r=Scoring.finishRound(this.practice);
  UI.el("end-title").textContent=reason;
  UI.el("end-rows").innerHTML=
   `<div><span>Survival</span><b>${fmtTime(r.time)}</b></div>
    <div><span>Distance</span><b>${(r.dist/1000).toFixed(1)} km</b></div>
    <div><span>Top speed tier</span><b>${r.topTier+1} · ${Math.round(Scoring.tiers[r.topTier]*100)}%</b></div>
    <div><span>Score</span><b>${r.total.toLocaleString()}</b></div>`+
   (this.practice?`<div><span>Practice</span><b>Unrated</b></div>`:
    r.placement?`<div><span>Placement</span><b>${r.placement} / 3</b></div>`+
     (r.rating?`<div><span>Skill Rating</span><b>${r.rating}</b></div>`:""):
    `<div><span>Skill Rating</span><b>${r.rating} (${r.ratingDelta>=0?"+":""}${r.ratingDelta})</b></div>`);
  UI.show("end");Input.rumble("explosion",1);
 },
 onHit(part,amount){
  Damage.hit(part,amount);Damage.applyVisual(this.jet);
  AudioSys.hit();Input.rumble("damage",0.9);this.shake=0.5;
  UI.toast("Hit — "+Damage.label(part)+" "+Math.round(Damage.parts[part]*100)+"%");
  if(Damage.hull()<0.32)this.endRound("Aircraft lost");
 },
 frame(now){
  requestAnimationFrame(t=>this.frame(t));
  let dt=Math.min(0.05,(now-this.last)/1000);this.last=now;
  this.time+=dt;
  Input.poll();
  const edges=Input.drainEdges();
  UI.handleNav(edges,dt);UI.tickBanner(dt);
  if(edges.includes("menu")||edges.includes("view")){
   if(this.state==="flying")this.pause();else if(this.state==="paused")this.resume();}
  if(edges.includes("y")&&this.state==="flying")this.toggleCamera();
  if(edges.includes("lb"))this.flare();
  if(this.state==="flying"){
   const sub=2,sdt=dt/sub;
   for(let i=0;i<sub;i++){
    Flight.step(sdt,{
     pitch:(this.settings.invertY?-Input.pitch:Input.pitch)*this.settings.sensitivity,
     roll:Input.roll*this.settings.sensitivity,yaw:Input.yaw,
     throttleDelta:Input.throttleDelta,assist:this.settings.assist},
     Scoring.tiers[Scoring.tier],Damage.modifiers());
   }
   const agl=Flight.pos.y-World.height(Flight.pos.x,Flight.pos.z,Scoring.dist);
   if(Scoring.update(dt,Flight.speed,agl)){
    UI.banner("SPEED TIER "+(Scoring.tier+1),
     "Permitted speed now "+Math.round(Scoring.tiers[Scoring.tier]*100)+"%");
    AudioSys.tier();
   }
   Hostiles.update(dt,Scoring.time,Flight.pos,Flight.vel,Gfx.scene,
    (p,a)=>this.onHit(p,a));
   if(Hostiles.warning>0.8&&Math.random()<dt*1.4)AudioSys.warn();
   // terrain collision: scrape = damage, hard = end
   if(agl<7){
    const sink=-Flight.vel.y;
    if(sink>26||agl<-6){this.endRound("Terrain impact");}
    else{
     Flight.pos.y=World.height(Flight.pos.x,Flight.pos.z,Scoring.dist)+7;
     Flight.vel.y=Math.abs(Flight.vel.y)*0.25;
     if(this.time-(this.lastScrape||0)>0.8){this.lastScrape=this.time;
      this.onHit(Math.random()<0.5?"wingL":"wingR",0.12);
      UI.toast("Terrain scrape!");}
    }
   }
   if(Flight.pos.y>2400)Flight.pos.y=2400;
   UI.updateHUD();
  }
  // jet transform + engine glow + trails
  this.jet.position.copy(Flight.pos);this.jet.quaternion.copy(Flight.quat);
  const glow=0.55+Flight.throttle*0.9;
  for(const g of this.jet.userData.parts.engineGlow)g.scale.set(glow,glow,1);
  const right=new THREE.Vector3(1,0,0).applyQuaternion(Flight.quat);
  const up=new THREE.Vector3(0,1,0).applyQuaternion(Flight.quat);
  if(this.state==="flying"){
   const strength=clamp((Flight.speed-150)/160,0,1)*(0.4+Flight.throttle*0.6);
   this.trailL.push(Flight.pos.clone().addScaledVector(right,-5.9).addScaledVector(up,-0.1),up,strength);
   this.trailR.push(Flight.pos.clone().addScaledVector(right,5.9).addScaledVector(up,-0.1),up,strength);
  }
  this.updateCamera(dt,right,up);
  Gfx.update(Flight.pos,Scoring.dist,this.time);
  AudioSys.update(Flight.throttle,Flight.speed,this.state==="flying");
  Gfx.renderer.render(Gfx.scene,Gfx.camera);
 },
 updateCamera(dt,right,up){
  const cam=Gfx.camera;
  this.shake=Math.max(0,this.shake-dt*1.6);
  const sh=this.shake*0.35;
  const shakeV=new THREE.Vector3((Math.random()-0.5)*sh,(Math.random()-0.5)*sh,0);
  if(this.state==="title"||this.state==="ended"){
   // slow orbit beauty shot over the valley
   const t=this.time*0.05;
   const cx=World.centerX(-500);
   cam.position.set(cx+Math.sin(t)*520,World.floorY(-500)+330,-500+Math.cos(t)*520);
   cam.lookAt(cx,World.floorY(-500)+120,-900);
   cam.fov=58;cam.updateProjectionMatrix();return;
  }
  if(this.cameraMode==="cockpit"){
   const fwd=new THREE.Vector3(0,0,-1).applyQuaternion(Flight.quat);
   cam.position.copy(Flight.pos).addScaledVector(up,1.15).addScaledVector(fwd,2.6).add(shakeV);
   cam.quaternion.copy(Flight.quat);
   cam.fov=72+Flight.throttle*8;
  }else{
   const back=new THREE.Vector3(0,0,1).applyQuaternion(Flight.quat);
   const want=Flight.pos.clone().addScaledVector(back,30)
    .addScaledVector(up,9.5).add(shakeV);
   // keep camera out of terrain
   const ground=World.height(want.x,want.z,Scoring.dist)+4;
   if(want.y<ground)want.y=ground;
   if(!this.camPos)this.camPos=want.clone();
   this.camPos.lerp(want,1-Math.exp(-dt*5.5));
   cam.position.copy(this.camPos);
   const look=Flight.pos.clone().addScaledVector(Flight.vel,0.14);
   cam.up.copy(up);cam.lookAt(look);
   cam.fov=66+clamp(Flight.speed/470,0,1)*14;
  }
  cam.updateProjectionMatrix();
 },
};
addEventListener("DOMContentLoaded",()=>Game.init());
