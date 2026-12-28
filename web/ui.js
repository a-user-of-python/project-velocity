// ui.js — menus/HUD. Clean, labeled, uncrowded. Focus nav: D-pad/stick+A/B,
// touch taps, mouse. Flow: title -> flying -> pause -> resume/quit -> title.
const UI={
 screen:"title",focus:0,bannerT:0,navCd:0,
 el:id=>document.getElementById(id),
 show(screen){
  this.screen=screen;this.focus=0;
  for(const s of["title","pause","end","help","settings"])
   this.el("scr-"+s).classList.toggle("hidden",s!==screen);
  this.el("hud").classList.toggle("hidden",screen!=="flying"&&screen!=="pause");
  this.el("touch").classList.toggle("hidden",screen!=="flying"||Input.padActive);
  this.refreshFocus();
 },
 buttons(){return[...this.el("scr-"+this.screen).querySelectorAll("button:not(.hidden)")];},
 refreshFocus(){
  if(this.screen==="flying")return;
  this.buttons().forEach((b,i)=>b.classList.toggle("focused",i===this.focus));
 },
 banner(title,sub){
  const b=this.el("banner");b.querySelector(".b-title").textContent=title;
  b.querySelector(".b-sub").textContent=sub||"";
  b.classList.remove("hidden");this.bannerT=3.2;
 },
 toast(msg){const t=this.el("toast");t.textContent=msg;t.classList.remove("hidden");
  clearTimeout(this._tt);this._tt=setTimeout(()=>t.classList.add("hidden"),2600);},
 handleNav(edges,dt){
  this.navCd-=dt;
  if(this.screen==="flying")return;
  const btns=this.buttons();if(!btns.length)return;
  let move=0;
  if(edges.includes("down"))move=1;
  if(edges.includes("up"))move=-1;
  if(this.navCd<=0&&Math.abs(Input.menuY)>0.6){move=Math.sign(Input.menuY);this.navCd=0.24;}
  if(move){this.focus=(this.focus+move+btns.length)%btns.length;this.refreshFocus();
   AudioSys.blip(520,0.06,"sine",0.06);}
  if(edges.includes("a"))btns[this.focus]?.click();
  if(edges.includes("b"))Game.back();
 },
 updateHUD(){
  const s=Flight.speed;
  this.el("hud-speed").textContent=Math.round(s*3.6)+" km/h";
  this.el("hud-tier").textContent="SPEED TIER "+(Scoring.tier+1)+" · "+Math.round(Scoring.tiers[Scoring.tier]*100)+"%";
  const next=Scoring.tier<5?Scoring.tierAt[Scoring.tier+1]-Scoring.time:null;
  this.el("hud-next").textContent=next!==null?"Next tier in "+Math.ceil(next)+"s":"MAX TIER";
  this.el("hud-score").textContent=Math.round(Scoring.score).toLocaleString();
  this.el("hud-time").textContent=fmtTime(Scoring.time);
  const agl=Flight.pos.y-World.height(Flight.pos.x,Flight.pos.z,Scoring.dist);
  this.el("hud-alt").textContent=Math.max(0,Math.round(agl))+" m AGL";
  this.el("hud-throttle").style.width=(Flight.throttle*100)+"%";
  this.el("hud-flares").textContent="Flares "+"●".repeat(Hostiles.flares)+"○".repeat(6-Hostiles.flares);
  const hull=Damage.hull();
  this.el("hud-hull").style.width=(hull*100)+"%";
  this.el("hud-hull").style.background=hull>0.65?"#7dd87d":hull>0.4?"#e8c84a":"#e85a4a";
  const worst=Damage.worst();
  this.el("hud-damage").textContent=Damage.parts[worst]<0.75?
   "⚠ "+Damage.label(worst)+" "+Math.round(Damage.parts[worst]*100)+"%":"";
  this.el("hud-warn").classList.toggle("hidden",Hostiles.warning<0.8);
  this.el("hud-stall").classList.toggle("hidden",!Flight.stalled);
  this.el("pad-chip").textContent=Input.padActive?"🎮 "+Input.padName:"Touch controls";
  // artificial horizon
  const right=new THREE.Vector3(1,0,0).applyQuaternion(Flight.quat);
  const fwd=new THREE.Vector3(0,0,-1).applyQuaternion(Flight.quat);
  const roll=Math.asin(clamp(right.y,-1,1)),pitch=Math.asin(clamp(fwd.y,-1,1));
  this.el("horizon").style.transform=
   `rotate(${roll}rad) translateY(${pitch*90}px)`;
 },
 tickBanner(dt){
  if(this.bannerT>0){this.bannerT-=dt;
   if(this.bannerT<=0)this.el("banner").classList.add("hidden");}
 },
};
