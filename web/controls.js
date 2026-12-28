// controls.js — GameSir/native pad bridge, web gamepad, touch, keyboard.
// Latched edge events: UI drains queue each frame, no dropped presses.
const Input={
 pitch:0,roll:0,yaw:0,throttleDelta:0,padActive:false,padName:"",
 edges:[],prevButtons:[],touch:{active:false,x:0,y:0,id:null},
 keys:{},
 init(){
  addEventListener("keydown",e=>{this.keys[e.code]=true;
   if(["ArrowUp","ArrowDown","Space"].includes(e.code))e.preventDefault();});
  addEventListener("keyup",e=>{this.keys[e.code]=false;});
 },
 padState(){
  if(window.__nativePadState&&Date.now()-window.__nativePadState.t<900)
   return window.__nativePadState;
  const gps=navigator.getGamepads?navigator.getGamepads():[];
  for(const g of gps)if(g&&g.connected)return{axes:g.axes,
   buttons:g.buttons.map(b=>({pressed:b.pressed,value:b.value})),id:g.id};
  return null;
 },
 poll(){
  const dz=v=>Math.abs(v)<0.14?0:(v-Math.sign(v)*0.14)/0.86;
  let pitch=0,roll=0,yaw=0,thr=0;
  const pad=this.padState();
  this.padActive=!!pad;
  if(pad){
   this.padName=pad.id||"Controller";
   roll=dz(pad.axes[0]||0);pitch=dz(pad.axes[1]||0);
   yaw=dz(pad.axes[2]||0)*0.8;
   const rt=pad.buttons[7]?.value||0,lt=pad.buttons[6]?.value||0;
   thr=rt-lt;
   const names=["a","b","x","y","lb","rb","lt","rt","view","menu","l3","r3","up","down","left","right"];
   pad.buttons.forEach((b,i)=>{
    const was=this.prevButtons[i]||false;
    if(b.pressed&&!was)this.edges.push(names[i]||("b"+i));
    this.prevButtons[i]=b.pressed;
   });
   // stick-as-menu-nav edges with repeat handled in UI via axes
   this.menuX=dz(pad.axes[0]||0);this.menuY=dz(pad.axes[1]||0);
  }else{this.menuX=0;this.menuY=0;}
  if(this.touch.active){roll=this.touch.x;pitch=this.touch.y;}
  const k=this.keys;
  if(k.KeyA||k.ArrowLeft)roll-=1; if(k.KeyD||k.ArrowRight)roll+=1;
  if(k.KeyW||k.ArrowUp)pitch-=1; if(k.KeyS||k.ArrowDown)pitch+=1;
  if(k.KeyQ)yaw-=1; if(k.KeyE)yaw+=1;
  if(k.ShiftLeft||k.ShiftRight)thr+=1; if(k.ControlLeft)thr-=1;
  for(const[code,name]of[["Enter","a"],["Escape","b"],["KeyF","lb"],["KeyC","y"],
   ["KeyP","menu"],["Space","a"]]){
   if(k[code]&&!this["prev_"+code])this.edges.push(name);
   this["prev_"+code]=!!k[code];
  }
  const sm=0.22;
  this.pitch=lerp(this.pitch,clamp(pitch,-1,1),sm);
  this.roll=lerp(this.roll,clamp(roll,-1,1),sm);
  this.yaw=lerp(this.yaw,clamp(yaw,-1,1),sm);
  this.throttleDelta=clamp(thr,-1,1);
 },
 drainEdges(){const e=this.edges;this.edges=[];return e;},
 rumble(pattern,intensity){
  try{window.webkit?.messageHandlers?.haptics?.postMessage(
   {pattern,intensity,durationMs:pattern==="damage"?220:90});}catch(e){}
  const pad=this.padState();
  if(navigator.getGamepads)for(const g of navigator.getGamepads())
   g?.vibrationActuator?.playEffect("dual-rumble",
    {duration:160,strongMagnitude:intensity,weakMagnitude:intensity*0.6}).catch(()=>{});
 },
};
