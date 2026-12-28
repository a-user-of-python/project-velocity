// scoring.js — speed tiers, score components, Skill Rating + placement.
const Scoring={
 tiers:[1,1.2,1.4,1.65,1.85,2],tier:0,tierAt:[0,45,110,200,320,470],
 score:0,dist:0,time:0,clean:0,topTier:0,
 save:JSON.parse(localStorage.getItem("velocity-save")||"{}"),
 reset(){this.tier=0;this.score=0;this.dist=0;this.time=0;this.clean=0;this.topTier=0;},
 update(dt,speed,altAboveGround){
  this.time+=dt;this.dist+=speed*dt;
  let unlocked=false;
  while(this.tier<5&&this.time>=this.tierAt[this.tier+1]){this.tier++;unlocked=true;}
  this.topTier=Math.max(this.topTier,this.tier);
  const speedScore=speed*dt*0.55*(1+this.tier*0.35);
  const lowBonus=altAboveGround<130?dt*14*(1-altAboveGround/130):0; // capped risk
  this.score+=dt*22+speedScore+lowBonus;
  this.clean+=dt;
  return unlocked;
 },
 breakdown(){return{
  survival:Math.round(this.time*22),
  speed:Math.round(this.score-this.time*22),
  total:Math.round(this.score),
  time:this.time,dist:this.dist,topTier:this.topTier};},
 // rating: expected curve vs normalized performance, bounded change
 finishRound(practice){
  const b=this.breakdown();
  if(practice)return{...b,ratingDelta:0,placement:null};
  const s=this.save;
  s.rounds=(s.rounds||0)+1;
  s.best=Math.max(s.best||0,b.total);
  const perf=clamp(b.total/26000,0,1.6); // normalized performance
  let delta,placement=null;
  if(s.rounds<=3){ // placement rounds establish rating
   s.placementPerf=[...(s.placementPerf||[]),perf];
   placement=s.rounds;
   if(s.rounds===3){
    const avg=s.placementPerf.reduce((a,x)=>a+x,0)/3;
    s.rating=Math.round(600+avg*900);
   }
   delta=0;
  }else{
   const expected=clamp((s.rating-600)/900,0,1.6);
   delta=Math.round(clamp((perf-expected)*160,-60,60));
   s.rating=clamp((s.rating||1000)+delta,100,3000);
  }
  localStorage.setItem("velocity-save",JSON.stringify(s));
  return{...b,ratingDelta:delta,placement,rating:s.rating||null,rounds:s.rounds,best:s.best};
 },
 ratingText(){
  const s=this.save;
  if(!s.rounds)return"Unrated — 3 placement rounds";
  if(s.rounds<3)return"Placement "+s.rounds+" / 3";
  return"Skill Rating "+s.rating;
 },
};
