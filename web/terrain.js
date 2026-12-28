// terrain.js — seeded endless alpine valley. Analytic height(x,z) is the
// single source for mesh, collision, trees, water. Valley runs toward -Z;
// centerline wanders, corridor narrows with distance flown (always navigable:
// floor stays wide/flat enough, walls rise outside the corridor).
const World={
 seed:1, theme:0,
 themes:[
  {name:"Alpine", grass:0x5d8a3c, meadow:0x87a94e, forest:0x2e5d33, rock:0x8a7f72, rockDark:0x5b534c, snow:0xf4f7fa, sand:0xc2b28a, water:0x2e7ea6, fog:0xcfe0ee, sky:0x7fb2e0, sun:0xffe3b3, tree:0x2a5a34},
  {name:"Forested", grass:0x4d7d35, meadow:0x74a047, forest:0x1f4d2a, rock:0x7d7468, rockDark:0x4e4842, snow:0xeef3f6, sand:0xb8a67e, water:0x2a7a8c, fog:0xc4dcc8, sky:0x86b8dc, sun:0xffedb8, tree:0x1f5230},
  {name:"Coastal", grass:0x6d9a4a, meadow:0x9ab45e, forest:0x35684a, rock:0x96887a, rockDark:0x655c52, snow:0xf6f8fa, sand:0xdcc79a, water:0x1f8ab0, fog:0xd4e6ee, sky:0x74b4e4, sun:0xfff0c4, tree:0x2c6242},
  {name:"Arid", grass:0x9a9a58, meadow:0xb5a968, forest:0x5d6b3a, rock:0xa87f5e, rockDark:0x73543e, snow:0xf2ece2, sand:0xd8bc8c, water:0x3a90a8, fog:0xe8dcc4, sky:0x8fc0e4, sun:0xffdfa8, tree:0x4d6034},
 ],
 reset(seed,theme){this.seed=seed;this.theme=theme||0;},
 centerX(z){const s=this.seed%97;
  return Math.sin(z*0.00045+s)*420+Math.sin(z*0.0016+s*2.1)*150+Math.sin(z*0.004+s*4.3)*38;},
 // corridor half-width: 950m at start -> 380m after 80km, then holds
 halfWidth(dist){return lerp(720,340,sstep(0,80000,dist));},
 floorY(z){return 40+fbm(z*0.0006,3.7,this.seed,3)*70;},
 height(x,z,dist){
  const cx=this.centerX(z), d=Math.abs(x-cx), hw=this.halfWidth(dist||0);
  const fy=this.floorY(z);
  // valley floor: gentle meadow undulation, river channel carved at center
  let h=fy+(fbm(x*0.004,z*0.004,this.seed,4)-0.5)*26;
  const river=Math.exp(-(d*d)/(2*46*46));
  h-=river*14;
  // walls: rise beyond corridor, ridged multifractal peaks
  const t=sstep(hw*0.32,hw*1.85,d);
  const ridge=ridged(x*0.00055,z*0.00055,this.seed+7,5);
  const ridge2=ridged(x*0.0022,z*0.0022,this.seed+13,4);
  const peak=Math.pow(t,1.45)*(520+ridge*1150+ridge2*320);
  // foothill benches
  const bench=sstep(hw*0.25,hw*0.95,d)*(70+fbm(x*0.0016,z*0.0016,this.seed+21,4)*190);
  h+=peak+bench;
  // far backdrop mountains so horizon is never empty
  const far=sstep(2600,5200,d)*(500+ridged(x*0.00028,z*0.00028,this.seed+33,4)*1100);
  return h+far;
 },
 waterY(z){return this.floorY(z)-9;},
};
