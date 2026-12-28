// damage.js — per-part integrity -> handling modifiers + visual darkening.
// wing=lift loss/roll bias/drag, stab=pitch authority, fin=yaw wander,
// engine=thrust, fuselage=drag/structural. Minor = recoverable.
const Damage={
 parts:{wingL:1,wingR:1,stabL:1,stabR:1,finL:1,finR:1,engineL:1,engineR:1,fuselage:1},
 simplified:false,
 reset(){for(const k in this.parts)this.parts[k]=1;},
 hit(part,amount){
  if(this.simplified)amount*=0.45;
  this.parts[part]=clamp(this.parts[part]-amount,0,1);
 },
 hull(){const v=Object.values(this.parts);return v.reduce((a,b)=>a+b,0)/v.length;},
 worst(){let k=null,m=2;for(const p in this.parts)if(this.parts[p]<m){m=this.parts[p];k=p;}return k;},
 modifiers(){
  const p=this.parts;
  return {
   lift:0.45+0.55*((p.wingL+p.wingR)/2),
   rollBias:(p.wingR-p.wingL)*0.85,           // weak wing drops
   pitchAuth:0.35+0.65*((p.stabL+p.stabR)/2),
   yawAuth:0.4+0.6*((p.finL+p.finR)/2),
   yawWander:(1-(p.finL+p.finR)/2)*0.5,
   thrust:0.3+0.7*((p.engineL+p.engineR)/2),
   drag:(1-this.hull())*1.6+(1-p.fuselage)*0.8,
  };
 },
 applyVisual(jet){
  const parts=jet.userData.parts;
  for(const k in this.parts){
   const m=parts[k];if(!m||!m.material)continue;
   const d=1-this.parts[k];
   if(m.userData.baseColor===undefined)m.userData.baseColor=m.material.color.getHex();
   const c=new THREE.Color(m.userData.baseColor);
   c.lerp(new THREE.Color(0x1c1a18),d*0.75);
   m.material.color.copy(c);
  }
 },
 label(k){return{wingL:"Left wing",wingR:"Right wing",stabL:"Left stabilizer",
  stabR:"Right stabilizer",finL:"Left fin",finR:"Right fin",
  engineL:"Left engine",engineR:"Right engine",fuselage:"Fuselage"}[k]||k;},
};
