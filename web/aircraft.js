// aircraft.js — procedural jet (player + hostiles), contrails, flares.
// Built from shaped primitives with PBR-ish materials; damage darkens parts.
function buildJet(paint,accent){
 const g=new THREE.Group();
 const body=new THREE.MeshStandardMaterial({color:paint,roughness:0.38,metalness:0.55});
 const dark=new THREE.MeshStandardMaterial({color:0x2c3138,roughness:0.5,metalness:0.6});
 const acc=new THREE.MeshStandardMaterial({color:accent,roughness:0.42,metalness:0.4});
 const glass=new THREE.MeshStandardMaterial({color:0x18324a,roughness:0.08,metalness:0.9});
 const parts={};
 function add(name,geo,mat,x,y,z,rx,ry,rz){
  const m=new THREE.Mesh(geo,mat.clone());m.position.set(x,y,z);
  m.rotation.set(rx||0,ry||0,rz||0);m.castShadow=true;g.add(m);
  if(name)parts[name]=m;return m;
 }
 // fuselage: tapered lathe-ish stack (nose toward -Z)
 const fus=new THREE.CylinderGeometry(0.62,0.95,9.5,14);fus.rotateX(Math.PI/2);
 add("fuselage",fus,body,0,0,0.4);
 const nose=new THREE.ConeGeometry(0.62,4.6,14);nose.rotateX(-Math.PI/2);
 add(null,nose,body,0,0.02,-6.4);
 const tail=new THREE.CylinderGeometry(0.95,0.72,2.6,14);tail.rotateX(Math.PI/2);
 add(null,tail,body,0,0.08,6.4);
 const canopy=new THREE.SphereGeometry(0.62,16,12);canopy.scale(0.82,0.62,2.5);
 add(null,canopy,glass,0,0.62,-2.9);
 const spine=new THREE.BoxGeometry(0.7,0.5,5.5);add(null,spine,acc,0,0.72,1.6);
 // intakes
 for(const s of[-1,1]){
  const ink=new THREE.BoxGeometry(0.85,1.0,4.4);add(null,ink,dark,s*1.05,-0.28,0.9);
  const lip=new THREE.BoxGeometry(0.9,1.05,0.35);add(null,lip,acc,s*1.05,-0.28,-1.35);
 }
 // swept wings (extruded shape)
 function wingGeo(sign,span,chord,sweep,thick){
  const sh=new THREE.Shape();
  sh.moveTo(0,-chord*0.5);sh.lineTo(sign*span,-chord*0.5+sweep);
  sh.lineTo(sign*span,-chord*0.5+sweep+chord*0.34);sh.lineTo(0,chord*0.5);sh.closePath();
  const geo=new THREE.ExtrudeGeometry(sh,{depth:thick,bevelEnabled:false});
  geo.rotateX(Math.PI/2);return geo;
 }
 add("wingL",wingGeo(-1,5.6,3.6,2.5,0.16),body,-0.5,-0.18,1.4);
 add("wingR",wingGeo(1,5.6,3.6,2.5,0.16),body,0.5,-0.18,1.4);
 for(const s of[-1,1]){ // wingtip rails + accent tips
  const tip=new THREE.BoxGeometry(0.5,0.22,1.5);add(null,tip,acc,s*5.95,-0.1,3.35);
 }
 add("stabL",wingGeo(-1,2.7,2.0,1.3,0.13),body,-0.35,0.12,6.6);
 add("stabR",wingGeo(1,2.7,2.0,1.3,0.13),body,0.35,0.12,6.6);
 // twin fins canted outward
 for(const s of[-1,1]){
  const sh=new THREE.Shape();
  sh.moveTo(0,0);sh.lineTo(2.4,0.25);sh.lineTo(1.7,2.3);sh.lineTo(0.5,2.3);sh.closePath();
  const fin=new THREE.ExtrudeGeometry(sh,{depth:0.14,bevelEnabled:false});
  fin.rotateY(Math.PI/2);
  add(s<0?"finL":"finR",fin,s<0?body:acc,s*0.85,0.55,5.1,0,0,s*-0.22);
 }
 // engines + glow
 parts.engineGlow=[];
 for(const s of[-1,1]){
  const noz=new THREE.CylinderGeometry(0.52,0.62,1.1,14);noz.rotateX(Math.PI/2);
  add(s<0?"engineL":"engineR",noz,dark,s*0.58,0.02,7.9);
  const glow=new THREE.Mesh(new THREE.CircleGeometry(0.44,16),
   new THREE.MeshBasicMaterial({color:0xffa040,transparent:true,opacity:0.9}));
  glow.position.set(s*0.58,0.02,8.46);g.add(glow);parts.engineGlow.push(glow);
  const flame=new THREE.Mesh(new THREE.ConeGeometry(0.4,2.6,12),
   new THREE.MeshBasicMaterial({color:0xffc060,transparent:true,opacity:0.35,depthWrite:false}));
  flame.rotation.x=Math.PI/2;flame.position.set(s*0.58,0.02,9.7);g.add(flame);
  parts.engineGlow.push(flame);
 }
 g.userData.parts=parts;
 return g;
}
// contrail ribbon trail
class Trail{
 constructor(scene,color,width){
  this.max=90;this.pts=[];this.width=width||0.55;
  const geo=new THREE.BufferGeometry();
  geo.setAttribute("position",new THREE.BufferAttribute(new Float32Array(this.max*2*3),3));
  geo.setAttribute("aFade",new THREE.BufferAttribute(new Float32Array(this.max*2),1));
  const idx=[];for(let i=0;i<this.max-1;i++){const a=i*2;idx.push(a,a+1,a+2,a+1,a+3,a+2);}
  geo.setIndex(idx);
  this.mesh=new THREE.Mesh(geo,new THREE.ShaderMaterial({transparent:true,depthWrite:false,
   uniforms:{col:{value:new THREE.Color(color)}},
   vertexShader:"attribute float aFade;varying float vF;void main(){vF=aFade;gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.0);}",
   fragmentShader:"varying float vF;uniform vec3 col;void main(){gl_FragColor=vec4(col,vF*0.5);}"}));
  this.mesh.frustumCulled=false;scene.add(this.mesh);
 }
 push(p,side,strength){
  this.pts.unshift({p:p.clone(),s:side.clone(),a:strength});
  if(this.pts.length>this.max)this.pts.pop();
  const pos=this.mesh.geometry.attributes.position,f=this.mesh.geometry.attributes.aFade;
  for(let i=0;i<this.max;i++){
   const pt=this.pts[Math.min(i,this.pts.length-1)]||{p:new THREE.Vector3(),s:new THREE.Vector3(1,0,0),a:0};
   const w=this.width*(1+i*0.05);
   pos.setXYZ(i*2,pt.p.x-pt.s.x*w,pt.p.y-pt.s.y*w,pt.p.z-pt.s.z*w);
   pos.setXYZ(i*2+1,pt.p.x+pt.s.x*w,pt.p.y+pt.s.y*w,pt.p.z+pt.s.z*w);
   const fade=pt.a*Math.max(0,1-i/this.max);
   f.setX(i*2,fade);f.setX(i*2+1,fade);
  }
  pos.needsUpdate=true;f.needsUpdate=true;
 }
 clear(){this.pts=[];}
}
