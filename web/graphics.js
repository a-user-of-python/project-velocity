// graphics.js — renderer, sky/sun/fog, terrain chunk streaming, forest,
// river, clouds. Visual target: reference alpine photos — warm low sun,
// blue-shadowed rock, green valley floor, haze, snow peaks, dense pines.
const Gfx={
 renderer:null,scene:null,camera:null,sun:null,hemi:null,chunks:[],trees:null,
 water:null,clouds:[],sunSprite:null,sky:null,chunkLen:700,chunkCount:14,
 init(canvas){
  const r=this.renderer=new THREE.WebGLRenderer({canvas,antialias:true,powerPreference:"high-performance"});
  r.setPixelRatio(Math.min(devicePixelRatio||1,2));
  r.shadowMap.enabled=true;r.shadowMap.type=THREE.PCFSoftShadowMap;
  r.toneMapping=THREE.ACESFilmicToneMapping;r.toneMappingExposure=1.12;
  r.outputColorSpace=THREE.SRGBColorSpace;
  this.scene=new THREE.Scene();
  this.camera=new THREE.PerspectiveCamera(68,1,0.5,16000);
  const th=World.themes[World.theme];
  this.scene.fog=new THREE.Fog(th.fog,900,9500);
  // sky dome gradient + sun glow baked in shader
  this.sky=new THREE.Mesh(new THREE.SphereGeometry(12000,24,14),new THREE.ShaderMaterial({
   side:THREE.BackSide,depthWrite:false,fog:false,
   uniforms:{sunDir:{value:new THREE.Vector3(-0.55,0.42,-0.72).normalize()},
    top:{value:new THREE.Color(0x2f6fc4)},mid:{value:new THREE.Color(0x8fc2ea)},
    bot:{value:new THREE.Color(0xe8f0f4)},sunCol:{value:new THREE.Color(0xfff0c8)}},
   vertexShader:"varying vec3 vW;void main(){vW=normalize(position);gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.0);}",
   fragmentShader:`varying vec3 vW;uniform vec3 sunDir,top,mid,bot,sunCol;
    void main(){float h=clamp(vW.y,-0.1,1.0);
     vec3 c=mix(bot,mid,smoothstep(0.0,0.18,h));c=mix(c,top,smoothstep(0.15,0.65,h));
     float s=max(dot(vW,sunDir),0.0);
     c+=sunCol*(pow(s,350.0)*1.6+pow(s,24.0)*0.35+pow(s,4.0)*0.12);
     gl_FragColor=vec4(c,1.0);}`}));
  this.scene.add(this.sky);
  this.hemi=new THREE.HemisphereLight(0xbdd8f2,0x5d6b4a,0.85);this.scene.add(this.hemi);
  this.sun=new THREE.DirectionalLight(0xffe6bb,2.6);
  this.sun.castShadow=true;
  const sc=this.sun.shadow.camera;sc.left=-700;sc.right=700;sc.top=700;sc.bottom=-700;sc.near=1;sc.far=4200;
  this.sun.shadow.mapSize.set(2048,2048);this.sun.shadow.bias=-0.0006;
  this.scene.add(this.sun);this.scene.add(this.sun.target);
  this.buildChunks();this.buildForest();this.buildWater();this.buildClouds();
  this.resize();
 },
 resize(){const w=innerWidth,h=innerHeight;this.renderer.setSize(w,h,false);
  this.camera.aspect=w/h;this.camera.updateProjectionMatrix();},
 terrainMaterial(){
  const m=new THREE.MeshStandardMaterial({vertexColors:true,roughness:0.96,metalness:0});
  m.onBeforeCompile=sh=>{
   sh.vertexShader=sh.vertexShader.replace("#include <common>",
    "#include <common>\nvarying vec3 vWp;varying vec3 vNw;")
    .replace("#include <worldpos_vertex>",
    "#include <worldpos_vertex>\nvWp=(modelMatrix*vec4(position,1.0)).xyz;vNw=normalize(mat3(modelMatrix)*normal);");
   sh.fragmentShader=sh.fragmentShader.replace("#include <common>",
    `#include <common>
     varying vec3 vWp;varying vec3 vNw;
     float gh(vec2 p){return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453);}
     float gn(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.0-2.0*f);
      return mix(mix(gh(i),gh(i+vec2(1,0)),f.x),mix(gh(i+vec2(0,1)),gh(i+vec2(1,1)),f.x),f.y);}`)
    .replace("#include <color_fragment>",
    `#include <color_fragment>
     { // world-locked multi-scale detail: grass grain, rock strata, scree
       float d1=gn(vWp.xz*0.55), d2=gn(vWp.xz*0.07), d3=gn(vWp.xz*2.6);
       float strata=sin(vWp.y*0.55+d2*6.0)*0.5+0.5;
       float slope=1.0-clamp(vNw.y,0.0,1.0);
       diffuseColor.rgb*=0.82+d1*0.30+d3*0.14;
       diffuseColor.rgb*=mix(1.0,0.86+strata*0.26,smoothstep(0.25,0.6,slope));
       diffuseColor.rgb=mix(diffuseColor.rgb,diffuseColor.rgb*vec3(1.06,1.0,0.88),d2*0.5);
     }`);
  };
  return m;
 },
 buildChunks(){
  const segX=72,segZ=44,W=5600;
  this.chunkGeo=new THREE.PlaneGeometry(W,this.chunkLen,segX,segZ);
  this.chunkGeo.rotateX(-Math.PI/2);
  const mat=this.terrainMaterial();
  for(let i=0;i<this.chunkCount;i++){
   const mesh=new THREE.Mesh(this.chunkGeo.clone(),mat);
   mesh.receiveShadow=true;mesh.castShadow=true;mesh.frustumCulled=false;
   const n=mesh.geometry.attributes.position.count;
   mesh.geometry.setAttribute("color",new THREE.BufferAttribute(new Float32Array(n*3),3));
   this.scene.add(mesh);this.chunks.push({mesh,zIndex:null});
  }
 },
 colorAt(x,y,z,slope,out){
  const th=World.themes[World.theme],s=World.seed;
  const moist=fbm(x*0.0011,z*0.0011,s+41,3);
  const cGrass=new THREE.Color(th.grass),cMead=new THREE.Color(th.meadow),
   cFor=new THREE.Color(th.forest),cRock=new THREE.Color(th.rock),
   cDark=new THREE.Color(th.rockDark),cSnow=new THREE.Color(th.snow),
   cSand=new THREE.Color(th.sand);
  let c=cGrass.clone().lerp(cMead,moist);
  c.lerp(cFor,sstep(0.42,0.72,fbm(x*0.0009,z*0.0009,s+53,3))*sstep(620,380,y));
  c.lerp(cSand,sstep(16,4,Math.abs(y-World.waterY(z)))*0.8);
  const rockMix=sstep(0.24,0.52,slope);
  c.lerp(cRock.clone().lerp(cDark,fbm(x*0.003,z*0.003,s+61,3)),rockMix);
  c.lerp(cRock,sstep(700,1150,y)*0.55);
  const snowLine=980+fbm(x*0.001,z*0.001,s+71,3)*320;
  c.lerp(cSnow,sstep(snowLine,snowLine+180,y)*sstep(0.75,0.35,slope));
  out[0]=c.r;out[1]=c.g;out[2]=c.b;
 },
 fillChunk(ch,zIndex,dist){
  const pos=ch.mesh.geometry.attributes.position,col=ch.mesh.geometry.attributes.color;
  const z0=-zIndex*this.chunkLen;
  ch.mesh.position.set(0,0,z0-this.chunkLen/2);
  const cx=World.centerX(z0-this.chunkLen/2);
  ch.mesh.position.x=cx;
  const tmp=[0,0,0];
  for(let i=0;i<pos.count;i++){
   const lx=pos.getX(i),lz=pos.getZ(i);
   const wx=cx+lx,wz=z0-this.chunkLen/2+lz;
   const y=World.height(wx,wz,dist);
   pos.setY(i,y);
   const e=14,slope=clamp((Math.abs(World.height(wx+e,wz,dist)-y)+Math.abs(World.height(wx,wz+e,dist)-y))/(2*e),0,1.4)/1.4;
   this.colorAt(wx,y,wz,slope,tmp);
   col.setXYZ(i,tmp[0],tmp[1],tmp[2]);
  }
  pos.needsUpdate=true;col.needsUpdate=true;
  ch.mesh.geometry.computeVertexNormals();ch.zIndex=zIndex;
 },
 buildForest(){
  const trunk=new THREE.CylinderGeometry(0.35,0.55,3.2,5);trunk.translate(0,1.6,0);
  const cone=new THREE.ConeGeometry(2.6,9,7);cone.translate(0,7.2,0);
  const cone2=new THREE.ConeGeometry(1.8,6.5,7);cone2.translate(0,11,0);
  const geo=mergeGeos([trunk,cone,cone2]);
  const mat=new THREE.MeshStandardMaterial({color:World.themes[World.theme].tree,roughness:1});
  this.trees=new THREE.InstancedMesh(geo,mat,2600);
  this.trees.castShadow=true;this.trees.frustumCulled=false;
  this.scene.add(this.trees);this.treeZ=null;
 },
 fillForest(centerZ,dist){
  const rnd=mulberry(World.seed*7919+Math.floor(-centerZ/this.chunkLen));
  const m=new THREE.Matrix4(),q=new THREE.Quaternion(),e=new THREE.Euler(),
   p=new THREE.Vector3(),sc=new THREE.Vector3(),col=new THREE.Color();
  let placed=0,tries=0;
  while(placed<2600&&tries<9000){tries++;
   const z=centerZ+(rnd()-0.62)*this.chunkLen*this.chunkCount*0.92;
   const cx=World.centerX(z),side=rnd()<0.5?-1:1;
   const off=70+Math.pow(rnd(),1.4)*1500;
   const x=cx+side*off,y=World.height(x,z,dist);
   if(y>640||y<World.waterY(z)+2)continue;
   const slope=Math.abs(World.height(x+10,z,dist)-y)/10;
   if(slope>0.85)continue;
   if(fbm(x*0.0009,z*0.0009,World.seed+53,3)<0.42)continue;
   const s=0.8+rnd()*1.5;
   e.set((rnd()-0.5)*0.06,rnd()*6.28,(rnd()-0.5)*0.06);q.setFromEuler(e);
   p.set(x,y-0.4,z);sc.set(s,s*(0.9+rnd()*0.5),s);
   m.compose(p,q,sc);this.trees.setMatrixAt(placed,m);
   col.setHSL(0.33+rnd()*0.05,0.45,0.16+rnd()*0.13);this.trees.setColorAt(placed,col);
   placed++;
  }
  this.trees.count=placed;this.trees.instanceMatrix.needsUpdate=true;
  if(this.trees.instanceColor)this.trees.instanceColor.needsUpdate=true;
 },
 buildWater(){
  // river ribbon following centerline, rebuilt as player advances
  const seg=180;this.waterSeg=seg;
  const geo=new THREE.BufferGeometry();
  geo.setAttribute("position",new THREE.BufferAttribute(new Float32Array((seg+1)*2*3),3));
  geo.setAttribute("uv",new THREE.BufferAttribute(new Float32Array((seg+1)*2*2),2));
  const idx=[];for(let i=0;i<seg;i++){const a=i*2;idx.push(a,a+1,a+2,a+1,a+3,a+2);}
  geo.setIndex(idx);
  const mat=new THREE.ShaderMaterial({transparent:true,depthWrite:false,fog:true,
   uniforms:THREE.UniformsUtils.merge([THREE.UniformsLib.fog,{
    colDeep:{value:new THREE.Color(World.themes[World.theme].water)},
    colSky:{value:new THREE.Color(0xbfe0f2)},time:{value:0},
    sunDir:{value:new THREE.Vector3(-0.55,0.42,-0.72).normalize()}}]),
   vertexShader:`#include <fog_pars_vertex>
    varying vec2 vUv;varying vec3 vWp;
    void main(){vUv=uv;vec4 wp=modelMatrix*vec4(position,1.0);vWp=wp.xyz;
     vec4 mvPosition=viewMatrix*wp;gl_Position=projectionMatrix*mvPosition;
     #include <fog_vertex>}`,
   fragmentShader:`#include <fog_pars_fragment>
    varying vec2 vUv;varying vec3 vWp;uniform vec3 colDeep,colSky,sunDir;uniform float time;
    float wh(vec2 p){return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453);}
    float wn(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.0-2.0*f);
     return mix(mix(wh(i),wh(i+vec2(1,0)),f.x),mix(wh(i+vec2(0,1)),wh(i+vec2(1,1)),f.x),f.y);}
    void main(){
     float flow=wn(vec2(vWp.x*0.14,vWp.z*0.05+time*0.55))*0.6
               +wn(vec2(vWp.x*0.5,vWp.z*0.22+time*1.1))*0.4;
     vec3 viewDir=normalize(cameraPosition-vWp);
     float fres=pow(1.0-max(viewDir.y,0.0),2.2);
     vec3 c=mix(colDeep,colSky,0.25+fres*0.65);
     c+=vec3(1.0,0.95,0.85)*smoothstep(0.78,0.95,flow)*0.35; // sparkle
     float edge=smoothstep(0.0,0.16,vUv.x)*smoothstep(1.0,0.84,vUv.x);
     gl_FragColor=vec4(c,0.88*edge+0.1);
     #include <fog_fragment>}`});
  this.water=new THREE.Mesh(geo,mat);this.water.frustumCulled=false;
  this.scene.add(this.water);
 },
 updateWater(centerZ,time){
  const pos=this.water.geometry.attributes.position,uv=this.water.geometry.attributes.uv;
  const span=this.chunkLen*this.chunkCount;
  for(let i=0;i<=this.waterSeg;i++){
   const z=centerZ+span*0.32-span*(i/this.waterSeg);
   const cx=World.centerX(z),y=World.waterY(z)+1.2,w=52;
   pos.setXYZ(i*2,cx-w,y,z);pos.setXYZ(i*2+1,cx+w,y,z);
   uv.setXY(i*2,0,i*0.4);uv.setXY(i*2+1,1,i*0.4);
  }
  pos.needsUpdate=true;uv.needsUpdate=true;
  this.water.material.uniforms.time.value=time;
 },
 buildClouds(){
  const c=document.createElement("canvas");c.width=c.height=128;
  const g=c.getContext("2d");
  for(let i=0;i<26;i++){const x=24+Math.random()*80,y=48+Math.random()*36,r=14+Math.random()*24;
   const gr=g.createRadialGradient(x,y,0,x,y,r);
   gr.addColorStop(0,"rgba(255,255,255,0.55)");gr.addColorStop(1,"rgba(255,255,255,0)");
   g.fillStyle=gr;g.beginPath();g.arc(x,y,r,0,7);g.fill();}
  const tex=new THREE.CanvasTexture(c);
  const rnd=mulberry(4242);
  for(let i=0;i<46;i++){
   const sp=new THREE.Sprite(new THREE.SpriteMaterial({map:tex,transparent:true,
    opacity:0.5+rnd()*0.4,depthWrite:false,fog:false}));
   const s=900+rnd()*1900;sp.scale.set(s,s*0.34,1);
   sp.position.set((rnd()-0.5)*11000,1250+rnd()*750,-rnd()*11000);
   this.scene.add(sp);this.clouds.push(sp);
  }
 },
 update(playerPos,dist,time){
  const base=Math.floor(-playerPos.z/this.chunkLen);
  for(let i=0;i<this.chunkCount;i++){
   const zi=base-2+i,ch=this.chunks[i%this.chunkCount];
   if(ch.zIndex!==zi)this.fillChunk(ch,zi,dist);
  }
  if(this.treeZ===null||Math.abs(playerPos.z-this.treeZ)>this.chunkLen*2){
   this.treeZ=playerPos.z;this.fillForest(playerPos.z,dist);
  }
  this.updateWater(playerPos.z,time);
  // sun + shadow frustum follow player; sky centered on camera
  const sd=new THREE.Vector3(-0.55,0.42,-0.72).normalize();
  this.sun.position.copy(playerPos).addScaledVector(sd,2600);
  this.sun.target.position.copy(playerPos);
  this.sky.position.copy(this.camera.position);
  for(const c of this.clouds){
   if(c.position.z>playerPos.z+1600){c.position.z-=11500;c.position.x=playerPos.x+(Math.random()-0.5)*11000;}
   c.position.x+=0.9*0.016;
  }
 },
};
function mergeGeos(geos){ // minimal non-indexed merge (position+normal+uv)
 let total=0;const parts=geos.map(g=>g.toNonIndexed());
 for(const g of parts)total+=g.attributes.position.count;
 const pos=new Float32Array(total*3),nor=new Float32Array(total*3),uv=new Float32Array(total*2);
 let o=0;
 for(const g of parts){const n=g.attributes.position.count;
  pos.set(g.attributes.position.array,o*3);nor.set(g.attributes.normal.array,o*3);
  if(g.attributes.uv)uv.set(g.attributes.uv.array,o*2);o+=n;}
 const out=new THREE.BufferGeometry();
 out.setAttribute("position",new THREE.BufferAttribute(pos,3));
 out.setAttribute("normal",new THREE.BufferAttribute(nor,3));
 out.setAttribute("uv",new THREE.BufferAttribute(uv,2));
 return out;
}
