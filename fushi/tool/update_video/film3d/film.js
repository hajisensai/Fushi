// 3D 短片：由分镜 spec 驱动（字段见 README.md）。多次采样累积 = 运动模糊 + 景深 + 抗锯齿 + 软阴影 + 环境遮蔽 + 粗糙反射，一套采样全拿到。
import * as THREE from 'three';
import {EffectComposer} from 'three/addons/postprocessing/EffectComposer.js';
import {TexturePass} from 'three/addons/postprocessing/TexturePass.js';
import {UnrealBloomPass} from 'three/addons/postprocessing/UnrealBloomPass.js';
import {ShaderPass} from 'three/addons/postprocessing/ShaderPass.js';
import {toCreasedNormals} from 'three/addons/utils/BufferGeometryUtils.js';
import {FullScreenQuad} from 'three/addons/postprocessing/Pass.js';
const QS=new URLSearchParams(location.search), W=+QS.get('w')||1920, H=W*9/16, STEP=+QS.get('step')||1, OW=1920, OH=1080, FPS=60, V=THREE.Vector3;   // 草稿：低清 + 隔帧；字幕层始终按 1080p 画
const J=async u=>(await fetch(u)).json(), cfg=await J('/work/film.json');
const B=k=>cfg.bgm.first+cfg.bgm.beat*k;       // 配乐第 k 拍
// 片头固定 14 拍（三个标题 + 封面墙），第 14 拍起势；后面每段的长度由分镜给，BL / BO 是「查词」「片尾」两段的拍号换算
const TL=cfg.timeline, BL=k=>B(k-22+TL.lookup), BO=k=>B(k-39.4+TL.outro);
const clamp=(x,a=0,b=1)=>Math.min(b,Math.max(a,x)), seg=(t,a,b)=>clamp((t-a)/(b-a)), lerp=(a,b,x)=>a+(b-a)*x;
const io=x=>x<.5?4*x*x*x:1-Math.pow(-2*x+2,3)/2, out=x=>1-Math.pow(1-x,4), back=x=>1+2.2*Math.pow(x-1,3)+1.2*Math.pow(x-1,2);
let s0=7; const rnd=()=>{s0=(s0*16807)%2147483647;return s0/2147483647};
const FLOOR=-3.05, ST=-100;                    // 地面高度、主舞台 z
const r=new THREE.WebGLRenderer({antialias:false,preserveDrawingBuffer:true,powerPreference:'high-performance'});
r.setSize(W,H); document.body.append(r.domElement); r.toneMapping=THREE.NoToneMapping; r.transmissionResolutionScale=.5;
r.shadowMap.enabled=true; r.shadowMap.type=THREE.PCFShadowMap; r.shadowMap.autoUpdate=false;
const gl=r.getContext(); gl.getExtension('EXT_float_blend');
const scene=new THREE.Scene(), cam=new THREE.PerspectiveCamera(30,W/H,.1,260);
scene.fog=new THREE.Fog(0x0d0820,18,75);

// ── 影棚：自己摆的柔光箱，给所有材质提供高光形状（正前方留黑，屏幕正对镜头时不泛白）──
{const s=new THREE.Scene();s.add(new THREE.Mesh(new THREE.SphereGeometry(50,32,16),new THREE.MeshBasicMaterial({color:0x07050f,side:THREE.BackSide})));
 const box=(x,y,z,w,h,c,i)=>{const m=new THREE.Mesh(new THREE.PlaneGeometry(w,h),new THREE.MeshBasicMaterial({color:new THREE.Color(c).multiplyScalar(i),side:THREE.DoubleSide}));m.position.set(x,y,z);m.lookAt(0,0,0);s.add(m)};
 box(0,22,6,26,9,0xfff4e8,9); box(-22,5,9,3.2,24,0xcdbcff,13); box(22,4,8,3.2,24,0xffc2dc,11); box(-15,9,-18,12,5,0x7d5cff,7); box(17,3,-17,4,18,0x5fd8ff,6); box(0,-16,14,30,4,0x5a35c8,1.6);
 scene.environment=new THREE.PMREMGenerator(r).fromScene(s,.012).texture; scene.environmentIntensity=.42}
// 背景：深色渐变 + 舞台后方一团光
const sky=new THREE.Mesh(new THREE.SphereGeometry(180,48,32),new THREE.ShaderMaterial({side:THREE.BackSide,depthWrite:false,uniforms:{k:{value:0},s:{value:0}},
 vertexShader:'varying vec3 p;void main(){p=normalize(position);gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}',
 fragmentShader:`varying vec3 p;uniform float k,s;void main(){vec3 q=mix(vec3(.018,.008,.052),vec3(.004,.003,.012),smoothstep(-.1,.5,abs(p.y)));
 float d=length((p.xy-vec2(0.,.05))*vec2(.72,1.15));vec3 g=vec3(.23,.10,.72)*exp(-d*d*26.)*.20+vec3(.85,.20,.52)*exp(-pow(length((p.xy-vec2(-.34,-.03))*vec2(1.,1.7)),2.)*30.)*.07+vec3(.12,.50,.80)*exp(-pow(length((p.xy-vec2(.38,.02))*vec2(1.,1.6)),2.)*28.)*.07;
 vec3 tn=vec3(.165,.085,.45);q=mix(tn,q+g*step(p.z,0.),s);gl_FragColor=vec4(q*(1.+k),1.);}`}));
scene.add(sky);
const halo=(()=>{const c=new OffscreenCanvas(256,256),x=c.getContext('2d'),g=x.createRadialGradient(128,128,0,128,128,128);for(let i=0;i<=16;i++){const q=i/16;g.addColorStop(q,`rgba(${Math.round(190-60*q)},${Math.round(160-80*q)},255,${Math.pow(1-q,2.4)})`)}x.fillStyle=g;x.fillRect(0,0,256,256);const t=new THREE.CanvasTexture(c);t.colorSpace=THREE.SRGBColorSpace;const m=new THREE.Mesh(new THREE.PlaneGeometry(1,1),new THREE.MeshBasicMaterial({map:t,transparent:true,blending:THREE.AdditiveBlending,depthWrite:false,fog:false}));m.visible=false;scene.add(m);return m})();
// 开头大字背后的暗影：封面又花又快，不垫一层字会糊进去。字最后画，永远不会被它压暗
const shade=(()=>{const c=new OffscreenCanvas(256,256),x=c.getContext('2d'),g=x.createRadialGradient(128,128,0,128,128,128);for(let i=0;i<=16;i++){const q=i/16;g.addColorStop(q,`rgba(12,4,36,${Math.pow(1-q*q,1.6)})`)}x.fillStyle=g;x.fillRect(0,0,256,256);const t=new THREE.CanvasTexture(c);t.colorSpace=THREE.SRGBColorSpace;const m=new THREE.Mesh(new THREE.PlaneGeometry(1,1),new THREE.MeshBasicMaterial({map:t,transparent:true,depthWrite:false,fog:false}));m.renderOrder=2;m.visible=false;scene.add(m);return m})();
// 灯：主光（面光源，带阴影）+ 天光（每次采样换一个方向，叠出环境遮蔽）+ 两盏随拍子掠过的彩灯
const mkDir=(c)=>{const l=new THREE.DirectionalLight(c,1);l.castShadow=true;l.shadow.mapSize.set(2048,2048);l.shadow.normalBias=.055;l.shadow.bias=-.0012;l.shadow.radius=1.2;const q=l.shadow.camera;q.near=.5;q.far=110;scene.add(l,l.target);return l};
const key=mkDir(0xfff0e0), dome=mkDir(0xffffff);
const p1=new THREE.PointLight(0xad88ff,1,46,1.6), p2=new THREE.PointLight(0xff86ae,1,46,1.6), p3=new THREE.PointLight(0xffffff,0,16,1.8); scene.add(p1,p2,p3);
const tl=new THREE.TextureLoader(), tex=async u=>{const t=await tl.loadAsync(u);t.colorSpace=THREE.SRGBColorSpace;t.anisotropy=16;return t};
function rr(w,h,q){const s=new THREE.Shape(),x=-w/2,y=-h/2;s.moveTo(x+q,y);s.lineTo(x+w-q,y);s.absarc(x+w-q,y+q,q,-Math.PI/2,0);s.lineTo(x+w,y+h-q);s.absarc(x+w-q,y+h-q,q,0,Math.PI/2);s.lineTo(x+q,y+h);s.absarc(x+q,y+h-q,q,Math.PI/2,Math.PI);s.lineTo(x,y+q);s.absarc(x+q,y+q,q,Math.PI,1.5*Math.PI);return s}
function boxUV(g,w,h){const p=g.attributes.position,u=g.attributes.uv;for(let i=0;i<p.count;i++)u.setXY(i,p.getX(i)/w+.5,p.getY(i)/h+.5);return g}
const ENV=scene.environment;
// 高光只取自柔光箱：灯只负责漫反射，不在表面留点状白斑
THREE.ShaderChunk.lights_fragment_end+=`
reflectedLight.directSpecular=vec3(0.);
#ifdef USE_CLEARCOAT
clearcoatSpecularDirect=vec3(0.);
#endif
`;
const sh=m=>{m.castShadow=m.receiveShadow=true;return m};

// ── 立体字：字形轮廓 → 倒角挤出；同一份轮廓也用来给卡片 / 珠子撒目标点，两者严丝合缝 ──
const GL=await J('/work/glyphs.json');
function contours(d){const cs=[];let c;for(const[op,a]of d){if(op==='moveTo'){c=new THREE.Path();c.moveTo(...a[0]);cs.push(c)}else if(op==='lineTo')c.lineTo(...a[0]);else if(op==='qCurveTo'){for(let i=0;i<a.length-1;i++){const p=a[i],n=i===a.length-2?a[i+1]:[(a[i][0]+a[i+1][0])/2,(a[i][1]+a[i+1][1])/2];c.quadraticCurveTo(...p,...n)}}else if(op==='curveTo')c.bezierCurveTo(...a[0],...a[1],...a[2])}return cs}
const inside=(p,poly)=>{let q=false;for(let i=0,j=poly.length-1;i<poly.length;j=i++){const a=poly[i],b=poly[j];if((a.y>p.y)!==(b.y>p.y)&&p.x<(b.x-a.x)*(p.y-a.y)/(b.y-a.y)+a.x)q=!q}return q};
// 轮廓重采样：拐角原样保留，拐角 .02em 内不放曲线点——边比倒角还短时倒角会翻折，在笔锋上戳出小刺
function clean(c){let P=c.getPoints(12);P=P.filter((p,i)=>p.distanceTo(P[(i+P.length-1)%P.length])>1e-4);const n=P.length,G=.02,turn=i=>{const a=P[(i+n-1)%n],b=P[i],d=P[(i+1)%n],u=Math.atan2(b.y-a.y,b.x-a.x),v=Math.atan2(d.y-b.y,d.x-b.x);let w=Math.abs(v-u);return w>Math.PI?2*Math.PI-w:w};
 const K=P.map((_,i)=>turn(i)>.42),cs=P.filter((_,i)=>K[i]),out=[];P.forEach((p,i)=>{if(K[i]||(cs.every(q=>q.distanceTo(p)>=G)&&(!out.length||(out.at(-1).distanceTo(p)>=.007&&out[0].distanceTo(p)>=.007))))out.push(p)});return out}
function shapesOf(d){const cs=contours(d).map(c=>{const pts=c.getPoints(10);return {c,pts,a:THREE.ShapeUtils.area(pts)}}),sg=Math.sign(cs.reduce((m,c)=>Math.abs(c.a)>Math.abs(m)?c.a:m,0));
 const os=cs.filter(c=>c.a*sg>0).map(o=>{const s=new THREE.Shape(clean(o.c));return {...o,s}});for(const h of cs.filter(c=>c.a*sg<0)){const o=os.filter(o=>inside(h.pts[0],o.pts)).sort((a,b)=>Math.abs(a.a)-Math.abs(b.a))[0];o?.s.holes.push(new THREE.Path(clean(h.c)))}return os.map(o=>o.s)}
function layout(set,txt,size,track=0){let x=0;const L=[...txt].map(c=>{const g=GL[set][c],o={c,g,x};x+=g.w+track;return o});let x0=9,x1=-9,y0=9,y1=-9;for(const l of L)for(const c of contours(l.g.d))for(const p of c.getPoints(6)){x0=Math.min(x0,p.x+l.x);x1=Math.max(x1,p.x+l.x);y0=Math.min(y0,p.y);y1=Math.max(y1,p.y)}return {L,cx:(x0+x1)/2,cy:(y0+y1)/2,w:(x1-x0)*size,h:(y1-y0)*size,size}}
class Word{constructor(set,txt,size,track,mats,depth=.17,bevel=.016){const o=layout(set,txt,size,track);Object.assign(this,o);this.g=new THREE.Group();this.m=o.L.map(l=>{let g=new THREE.ExtrudeGeometry(shapesOf(l.g.d),{depth,bevelThickness:bevel,bevelSize:bevel*.8,bevelOffset:-bevel*.8,bevelSegments:5,curveSegments:12});g.computeBoundingBox();const b=g.boundingBox,cx=(b.min.x+b.max.x)/2,cy=(b.min.y+b.max.y)/2;g.translate(-cx,-cy,-depth/2);const gr=g.groups;g=toCreasedNormals(g,.55);if(!g.groups.length)for(const q of gr)g.addGroup(q.start,q.count,q.materialIndex);{const N=g.attributes.normal;for(const q of gr)if(q.materialIndex===0)for(let i=q.start;i<q.start+q.count;i++)N.setXYZ(i,0,0,Math.sign(N.getZ(i))||1)}
  const m=sh(new THREE.Mesh(g,mats));m.scale.setScalar(size);{const p=g.attributes.position,C=new Float32Array(p.count*3).fill(1),y0=-(b.max.y-b.min.y)/2,h=b.max.y-b.min.y;for(const q of g.groups)if(q.materialIndex===0)for(let i=q.start;i<q.start+q.count;i++){const k=clamp((p.getY(i)-y0)/h);C.set([lerp(.74,1.12,k),lerp(.62,1.1,k),lerp(1.02,1.14,k)],i*3)}g.setAttribute('color',new THREE.BufferAttribute(C,3))}m.userData={x:(l.x+cx-o.cx)*size,y:(cy-o.cy)*size};m.position.set(m.userData.x,m.userData.y,0);this.g.add(m);return m});this.g.visible=false;scene.add(this.g)}}
// 轮廓内均匀撒点（六边形网格，边缘一圈额外加密，字形更利落）
function glyphPts(set,txt,size,track,n){const o=layout(set,txt,size,track),K=420,c=new OffscreenCanvas(Math.ceil(o.w/size*K)+20,Math.ceil(o.h/size*K)+20),x=c.getContext('2d'),tx=v=>(v-o.cx)*K+c.width/2,ty=v=>c.height/2-(v-o.cy)*K;x.fillStyle='#fff';
 for(const l of o.L){x.beginPath();for(const q of contours(l.g.d)){q.getPoints(10).forEach((p,i)=>i?x.lineTo(tx(p.x+l.x),ty(p.y)):x.moveTo(tx(p.x+l.x),ty(p.y)));x.closePath()}x.fill('nonzero')}
 const d=x.getImageData(0,0,c.width,c.height).data,on=(i,j)=>i>=0&&j>=0&&i<c.width&&j<c.height&&d[((j|0)*c.width+(i|0))*4+3]>128;let ar=0;for(let i=3;i<d.length;i+=4)if(d[i]>128)ar++;
 let cell=Math.sqrt(ar/n*1.1547),P=[];for(let it=0;it<14;it++){P=[];const ch=cell*.866;for(let j=0,k=0;j<c.height;j+=ch,k++)for(let i=(k%2)*cell/2;i<c.width;i+=cell)if(on(i,j))P.push([i,j]);if(P.length<=n)break;cell*=1.012}
 return P.map(([i,j])=>[(i-c.width/2)/K*size,(c.height/2-j)/K*size])}

// ── 封面：带倒角的亚克力卡，侧边透出海报自己的颜色 ──
const at=await J('/work/atlas.json'), atlas=await tex('/work/atlas.jpg');
const NC=2600, CW=1,CH=1.5, WC=66,WR=40;
const cg=boxUV(new THREE.ExtrudeGeometry(rr(CW-.03,CH-.03,.065),{depth:.045,bevelThickness:.014,bevelSize:.015,bevelSegments:2,curveSegments:4}),CW,CH);cg.translate(0,0,-.022);
const ord=[...Array(at.n).keys()];for(let i=at.n-1;i>0;i--){const j=(rnd()*(i+1))|0;[ord[i],ord[j]]=[ord[j],ord[i]]}
let mul=1,best=0;for(let m=17;m<at.n;m++){let q=1e9;for(let d=1;d<=9;d++){const v=(m*d)%at.n,e=Math.min(v,at.n-v);q=Math.min(q,e*1.14+d*1.66)}if(q>best){best=q;mul=m}}   // 同一张海报在墙上离得最远的排法
const off=new Float32Array(NC*2);for(let i=0;i<NC;i++){const n=ord[(i%WC+Math.floor(i/WC)*mul)%at.n];off[i*2]=(n%at.col)/at.col;off[i*2+1]=1-(Math.floor(n/at.col)+1)/at.row}
cg.setAttribute('aOff',new THREE.InstancedBufferAttribute(off,2));
const atl=(m,mip=0)=>{m.onBeforeCompile=s=>{s.vertexShader='attribute vec2 aOff;\n'+s.vertexShader.replace('#include <uv_vertex>',`#include <uv_vertex>\n vMapUv=clamp(uv,.006,.994)*vec2(1./${at.col}.,1./${at.row}.)+aOff;`);if(mip)s.fragmentShader=s.fragmentShader.replace('#include <map_fragment>','vec4 em=textureLod(map,vMapUv,3.5);diffuseColor.rgb*=mix(em.rgb*1.7,vec3(1.),.22);');else s.fragmentShader=s.fragmentShader.replace('#include <map_fragment>','#include <map_fragment>\ndiffuseColor.rgb=max(vec3(0.),mix(vec3(dot(diffuseColor.rgb,vec3(.2126,.7152,.0722))),diffuseColor.rgb,1.16));')};m.customProgramCacheKey=()=>'atl'+mip;return m};
const face=atl(new THREE.MeshPhysicalMaterial({map:atlas,roughness:.55,clearcoat:.8,clearcoatRoughness:.06,envMapIntensity:.62})), edge=atl(new THREE.MeshPhysicalMaterial({map:atlas,roughness:.12,clearcoat:1,clearcoatRoughness:.03,envMapIntensity:2.2}),1);
const cards=sh(new THREE.InstancedMesh(cg,[face,edge],NC)); cards.frustumCulled=false; cards.instanceColor=new THREE.InstancedBufferAttribute(new Float32Array(NC*3).fill(1),3); scene.add(cards);

// ── 字的材质 ──
const porcelain=(c,e=.0)=>new THREE.MeshPhysicalMaterial({vertexColors:true,color:c,roughness:.34,clearcoat:1,clearcoatRoughness:.06,emissive:c,emissiveIntensity:e});
const candy=c=>new THREE.MeshPhysicalMaterial({color:c,roughness:.2,metalness:.35,clearcoat:1,clearcoatRoughness:.04,envMapIntensity:1.6});
const T1=[porcelain(0xf3efff,.20),candy(0x6a35f0)], TT=(()=>{const f=porcelain(0xf3efff,.20),e=candy(0x6a35f0);f.color.multiplyScalar(.40);e.color.multiplyScalar(.6);f.transparent=e.transparent=true;return [f,e]})();
const words=cfg.titles.map(w=>new Word('sans',w,2.75,.05,TT)).map(w=>{w.m.forEach(m=>{m.receiveShadow=false;m.renderOrder=3});return w}), all=new Word('sans',cfg.wall.word,2.35,.06,[porcelain(0xe9e4f8,.08),T1[1]],.24);
const LOGO=4.9,LTR=.03,LY=FLOOR+1.93, pearl=new THREE.MeshPhysicalMaterial({color:0xf4f0ff,roughness:.26,clearcoat:1,clearcoatRoughness:.03,iridescence:.8,iridescenceIOR:1.6,iridescenceThicknessMinimum:180,iridescenceThicknessMaximum:420,emissive:0xe9ddff,emissiveIntensity:.34,envMapIntensity:.13});
pearl.envMap=ENV;const logo=new Word('sans',cfg.outro.word,LOGO,LTR,[pearl,candy(0x7a42ff)],.13,.02), LET=glyphPts('sans',cfg.outro.word,LOGO,LTR,NC*.985);
const gold=new THREE.MeshPhysicalMaterial({color:0xffc87a,metalness:.6,roughness:.3,clearcoat:.8,clearcoatRoughness:.08,envMapIntensity:.26,emissive:0xff9c3c,emissiveIntensity:.13});
gold.envMap=ENV;const WSZ=2.22,WTR=.03, kusu=new Word('serif',cfg.lookup.word,WSZ,WTR,[gold,new THREE.MeshPhysicalMaterial({color:0xffb45e,metalness:1,roughness:.24,envMapIntensity:1.5})],.13,.008);
const LG=[new THREE.Color(0xff9ac4),new THREE.Color(0xb69bff),new THREE.Color(0x8fdcff)], logoCol=(x,c)=>{const k=clamp(x/logo.w+.5)*2;return k<1?c.copy(LG[0]).lerp(LG[1],k):c.copy(LG[1]).lerp(LG[2],k-1)};

const tun=[],wal=[],orb=[],lt=[],sd=[],C0=new THREE.Color();
for(let i=0;i<NC;i++){const a=i*2.399963+rnd()*.3,R=4.5+rnd()*rnd()*7,z=10-i*.042-rnd()*2;
 tun.push({a,R,z,ry:(rnd()-.5)*.8,rx:(rnd()-.5)*.5,rz:(rnd()-.5)*.45,w:.13+.09*rnd()});
 const c=i%WC,q=Math.floor(i/WC);wal.push(new V((c-WC/2+.5)*1.13,(q-WR/2+.5)*1.64,ST));
 orb.push({a:rnd()*Math.PI*2,R:18+rnd()*20,y:FLOOR+.4+Math.pow(rnd(),1.5)*19,rx:rnd()*6,ry:rnd()*6,w:.04+rnd()*.07});
 const l=LET[i%LET.length];lt.push(new V(l[0],l[1]+LY,ST+(i>=LET.length?-.35:0)+rnd()*.18));sd.push([rnd(),rnd(),rnd()])}
const CF=new V(),DV=new V(),O=new V(0,0,ST),M=new THREE.Matrix4(),Q=new THREE.Quaternion(),Q2=new THREE.Quaternion(),E=new THREE.Euler(),P=new V(),P2=new V(),S=new V(),dirs=wal.map(w=>w.clone().sub(O).setZ(0).normalize());
const LX=logo.m.map(m=>m.userData.x), pop=i=>BO(44.1)+i*.12;            // 片尾每个字母由卡片变成实体的时刻
const nearL=x=>{let b=0;for(let i=1;i<LX.length;i++)if(Math.abs(LX[i]-x)<Math.abs(LX[b]-x))b=i;return b}, li=lt.map(l=>nearL(l.x));
function setCards(t){const ic=cards.instanceColor.array;for(let i=0;i<NC;i++){const T=tun[i],d=sd[i];let cr=1,cgn=1,cb=1;
 const a=T.a+T.w*t*.9;P.set(Math.cos(a)*T.R,Math.sin(a)*T.R,T.z*1.02);E.set(T.rx+Math.sin(t*.8+i)*.1,T.ry+Math.cos(a)*-.55,T.rz+Math.sin(t*.6+i*2)*.08);Q.setFromEuler(E);let sc=1.25;
 // → 墙
 const w=wal[i],dl=Math.hypot(w.x*.6,w.y)/22;let k=io(seg(t,B(6.6)+dl*.7+d[0]*.3,B(9.5)+dl*.7+d[0]*.3));
 if(k>0){const sw=Math.sin(k*Math.PI);P.lerp(w,k);P.x+=sw*Math.cos(i)*2.2;P.y+=sw*Math.sin(i)*2.2;   // 飞得直、转得少：绕大圈再转整圈，动态模糊一叠就糊成一片

  const rp=clamp(1-Math.abs((t-B(11))*20-Math.hypot(w.x,w.y))/3.4);P.z+=(io(rp)*2.2+(d[2]-.5)*.22+Math.sin(w.x*.5+t*2.2)*.14)*k;
  E.set((d[0]-.5)*.05,sw*.75*(d[1]>.5?1:-1)+(io(rp)*.5+(d[1]-.5)*.09)*k,0);Q2.setFromEuler(E);Q.slerp(Q2,k);if(k>.02&&k<1)Q.slerp(Q2,k);sc=lerp(sc,1.08,k)}
 if(k>0&&k<1){DV.subVectors(P,cam.position);const dep=DV.dot(CF);if(dep>-1&&dep<20){DV.addScaledVector(CF,-dep);const q=DV.length()||.01,mn=lerp(6.4,0,seg(dep,9,20));if(q<mn)P.addScaledVector(DV,(mn-q)/q)}}
 // 起势 → 炸开成远景
 const o=orb[i];let e=1-Math.pow(1-seg(t,B(14)-.05+d[2]*.1,B(18.6)+d[2]*.6),2.6);
 if(e>0){const oa=o.a+o.w*(t-B(14));P2.set(Math.cos(oa)*o.R*1.3,o.y+Math.sin(t*.4+i)*.4,ST-30+Math.sin(oa)*o.R*.42);
  P.lerp(P2,e);const b=Math.sin(e*Math.PI);P.addScaledVector(dirs[i],b*15);P.z+=b*(4+d[0]*13)*(Math.hypot(w.x,w.y)>4?1:0);E.set(o.rx+t*.3*d[0],o.ry+t*.38*d[1],0);Q2.setFromEuler(E);Q.slerp(Q2,e);sc=lerp(sc,i%7?0.001:1.5,e*e*e)}
 if(e>0&&e<1){DV.subVectors(P,cam.position);const dep=DV.dot(CF);if(dep>-1&&dep<16){DV.addScaledVector(CF,-dep);DV.y*=1.5;const q=DV.length()||.01,mn=(dep*.46+1)*seg(t,B(14)+.04,B(14)+.3);if(q<mn){DV.multiplyScalar((mn-q)/q);DV.y/=1.5;P.add(DV)}}}
 // → 拼成 Fushi，随后每个字母的卡片依次散成碎屑，露出实体字
 const L=lt[i];let g=io(seg(t,BO(39.4)+d[0]*.7,BO(42.4)+d[0]*.7));
 if(g>0){const b=Math.sin(g*Math.PI),an=i*.7+g*5;P.lerp(L,g);P.x+=Math.cos(an)*b*5;P.y+=Math.sin(an)*b*3.4;if(P.y<FLOOR+.2)P.y=FLOOR+.2+(FLOOR+.2-P.y)*.3;P.z+=b*5;
  E.set((1-g)*6*d[1],(1-g)*9*d[2]+Math.sin(t*.9+L.x*.4)*.14,(d[1]-.5)*.2);Q2.setFromEuler(E);Q.slerp(Q2,g);sc=lerp(sc,i<LET.length?.185+d[2]*.025:.001,g);
  logoCol(L.x,C0);const tn=g*g*.72;cr=lerp(1,C0.r*2.1,tn);cgn=lerp(1,C0.g*2.1,tn);cb=lerp(1,C0.b*2.1,tn);
  const x=seg(t,pop(li[i])+d[1]*.12,pop(li[i])+.85+d[1]*.5);if(x>0){const y=out(x),q=i*2.399;P.x+=Math.cos(q)*y*(1.2+d[0]*3.4);P.y+=Math.sin(q)*y*(.8+d[2]*2.2)-x*x*1.2;P.z+=y*(1.5+d[1]*4.5);E.set(x*7*d[0],x*9*d[1],0);Q2.setFromEuler(E);Q.multiply(Q2);sc*=1-io(x)}}
 S.setScalar(Math.max(sc,.0001));M.compose(P,Q,S);cards.setMatrixAt(i,M);ic[i*3]=cr;ic[i*3+1]=cgn;ic[i*3+2]=cb}cards.instanceMatrix.needsUpdate=cards.instanceColor.needsUpdate=true}

// ── M3E 形状：磨砂玻璃 / 缎面瓷 ──
function cookie(n,d,R){const s=new THREE.Shape();for(let i=0;i<n*24;i++){const a=i/(n*24)*Math.PI*2,q=R*(1+d*Math.cos(n*a));i?s.lineTo(Math.cos(a)*q,Math.sin(a)*q):s.moveTo(q,0)}s.closePath();return s}
const glass=c=>new THREE.MeshPhysicalMaterial({color:new THREE.Color(c).lerp(new THREE.Color(0xffffff),.25),transmission:.72,roughness:.24,thickness:.9,ior:1.4,attenuationColor:c,attenuationDistance:2.4,emissive:c,emissiveIntensity:.06,clearcoat:1,clearcoatRoughness:.05,envMapIntensity:1.7,specularIntensity:1});
const satin=c=>new THREE.MeshPhysicalMaterial({color:new THREE.Color(c).multiplyScalar(.8),roughness:.42,clearcoat:.6,clearcoatRoughness:.2,envMapIntensity:1.1});
const shapes=[[9,.07,0x9d7bff,1],[4,.16,0xff86b4,0],[6,.12,0x57dcd0,1],[12,.05,0xffc661,0],[5,.13,0x6a3df2,1],[8,.09,0xff7a96,1],[7,.1,0x8fdcff,0]].map(([n,d,c,gls],i)=>{
 let g=new THREE.ExtrudeGeometry(cookie(n,d,1),{depth:.26,bevelThickness:.2,bevelSize:.17,bevelOffset:-.05,bevelSegments:12});g.center();g=toCreasedNormals(g,.9);const m=sh(new THREE.Mesh(g,gls?glass(c):satin(c)));if(gls)m.castShadow=true;scene.add(m);
 return {m,i,h:[[-7.3,3.1,ST-4.5],[7.3,-1.35,ST-1.5],[8.1,3.3,ST-7],[-7.1,-1.7,ST-1],[-10.6,.6,ST-11],[10.9,.9,ST-10],[1.7,5.1,ST-10]][i],s:[1.05,.85,1.1,.62,1.5,1.35,1][i]}});

// ── 屏幕：钛合金边框 + 黑边 + 画面 + 一层只反光的玻璃 ──
const SW=9.6,SH=5.4;
class Screen{constructor(clip,a){this.clip=clip;this.at=a;this.n=cfg.clips[clip].n;this.last=-1;this.t=new THREE.Texture();this.t.colorSpace=THREE.SRGBColorSpace;this.t.flipY=false;this.t.anisotropy=16;this.t.generateMipmaps=true;this.t.minFilter=THREE.LinearMipmapLinearFilter;this.avg=new THREE.Color(1,1,1);
 this.g=new THREE.Group();const pg=boxUV(new THREE.ShapeGeometry(rr(SW,SH,.2),24),SW,SH);
 const p=new THREE.Mesh(pg,new THREE.MeshBasicMaterial({map:this.t,fog:false}));p.position.z=.104;
 const bz=new THREE.Mesh(new THREE.ShapeGeometry(rr(SW+.14,SH+.14,.27),24),new THREE.MeshStandardMaterial({color:0x020204,roughness:.3}));bz.position.z=.1025;
 const gs=new THREE.Mesh(new THREE.ShapeGeometry(rr(SW+.14,SH+.14,.27),24),new THREE.MeshPhysicalMaterial({color:0,roughness:.05,transparent:true,blending:THREE.AdditiveBlending,depthWrite:false,envMapIntensity:1.5,fog:false}));gs.position.z=.108;
 const b=sh(new THREE.Mesh(new THREE.ExtrudeGeometry(rr(SW+.2,SH+.2,.3),{depth:.13,bevelThickness:.035,bevelSize:.035,bevelSegments:6,curveSegments:20}),new THREE.MeshPhysicalMaterial({color:0xb9b2cc,metalness:1,roughness:.34,envMapIntensity:4.2})));b.position.z=-.068;
 this.g.add(p,bz,b,gs);scene.add(this.g)}
 async load(t){if(!this.g.visible)return;const f=clamp(Math.floor((this.at+(t-this.from))*FPS),0,this.n-1);if(f===this.last)return;this.last=f;const b=await createImageBitmap(await (await fetch(`/work/clips/${this.clip}/${String(f+1).padStart(5,'0')}.jpg`)).blob(),{imageOrientation:'flipY'});
  const c=Screen.c??=new OffscreenCanvas(8,8).getContext('2d',{willReadFrequently:true});c.drawImage(b,0,0,8,8);const d=c.getImageData(0,0,8,8).data;let R=0,G=0,L=0;for(let i=0;i<256;i+=4){R+=d[i];G+=d[i+1];L+=d[i+2]}this.avg.setRGB(R/16320,G/16320,L/16320,THREE.SRGBColorSpace);
  const old=this.t.image;this.t.image=b;this.t.needsUpdate=true;r.initTexture(this.t);old?.close?.()}
 put(x,y,z,rx,ry,rz,s){this.g.visible=s>.001;this.g.position.set(x,y,z);this.g.rotation.set(rx,ry,rz);this.g.scale.setScalar(Math.max(s,.001))}}
const rip=[0,1].map(i=>{const m=new THREE.Mesh(i?new THREE.CircleGeometry(.2,40):new THREE.RingGeometry(.86,1,72),new THREE.MeshBasicMaterial({color:0xffe08a,transparent:true,depthWrite:false,fog:false}));m.position.set((cfg.lookup.click[0]/1920-.5)*SW,(.5-cfg.lookup.click[1]/1080)*SH,.112+i*.001);m.visible=false;return m});
function setRip(t){const q=(t-B(TL.lookup+cfg.lookup.clickBeat))/.55;rip.forEach((m,i)=>{m.visible=q>0&&q<1;if(!m.visible)return;const k=out(clamp(q));m.scale.setScalar(i?1+k*.6:.12+k*.75);m.material.opacity=(i?.75:1)*(1-q)*(1-q*.4)})}
const sc={},addSc=(k,v,from)=>{sc[k]=new Screen(v.clip,v.at||0);sc[k].from=from};
cfg.pages.forEach((v,i)=>addSc('p'+i,v,B(TL.pages[i])));addSc('vid',cfg.lookup,BL(22));cfg.features.forEach((v,i)=>addSc('f'+i,v,B(TL.features[i]-1.6)));sc.vid.g.add(...rip);

// ── 查到的词：一串金色小珠从字幕里涌出来，落成立体字 ──
const BN=5200, WP=glyphPts('serif',cfg.lookup.word,WSZ,WTR,BN), bn=WP.length, ps=WP.map(()=>[rnd(),rnd(),rnd(),rnd()]);
const beads=(m=>{m.receiveShadow=true;return m})(new THREE.InstancedMesh(new THREE.IcosahedronGeometry(.018,1),new THREE.MeshPhysicalMaterial({metalness:.75,roughness:.22,envMapIntensity:2,emissive:0xffffff,emissiveIntensity:.0}),bn));beads.frustumCulled=false;scene.add(beads);
beads.material.onBeforeCompile=s=>{s.fragmentShader=s.fragmentShader.replace('#include <emissivemap_fragment>','totalEmissiveRadiance+=diffuseColor.rgb*.55;')};
const cA=new THREE.Color(0xffc46b),cB=new THREE.Color(0xff6aa6);for(let i=0;i<bn;i++)beads.setColorAt(i,C0.copy(cA).lerp(cB,clamp(WP[i][0]/kusu.w+.5)));
const SRC=new V(-2.9,-1.9,ST-.6),WCN=new V(3.5,.36,ST+1.6);
function setPts(t){const a=BL(25.2),z=BL(30.3),on=t>a-.05&&t<z+.7;beads.visible=on;kusu.g.visible=on;if(!on)return;
 for(let i=0;i<bn;i++){const s=ps[i],k=out(seg(t,a+s[0]*.45,a+.85+s[0]*.45)),w=WP[i],e=seg(t,z+s[3]*.12,z+.5+s[3]*.12),q=1-k,b=Math.sin(k*Math.PI);
  const an=s[1]*40+t*3;let x=lerp(SRC.x+s[1]*.7,WCN.x+w[0],k)+Math.sin(an)*q*k*2.2,y=lerp(SRC.y,WCN.y+w[1],k*k*k)-b*.35*s[2]+Math.cos(an)*q*k*1.1,zz=lerp(SRC.z,WCN.z+.2+s[1]*.1,k)+b*1.8*s[3];
  // 落定后一部分珠子沉进字里，剩下的浮在表面微微游动
  const st=io(seg(t,BL(26.7)+s[0]*.35,BL(27.8)+s[0]*.35)), keep=s[2]>.955;if(keep){x+=Math.sin(t*1.1+s[1]*30)*.12*st;y+=Math.cos(t*.9+s[0]*30)*.12*st;zz+=st*(.15+s[3]*.7)}else zz-=st*.3;
  y+=e*e*(2.4+s[1]*5);x+=e*e*(s[2]-.3)*8;zz+=e*3*s[0];S.setScalar(Math.max(.0001,(t>a+s[0]*.5?1:0)*(.7+s[3]*.8)*(1-e)*(1+q*.6)*(keep?.8:1-st*(1-Math.min(1,e*6)))));M.compose(P.set(x,y,zz),Q.identity(),S);beads.setMatrixAt(i,M)}
 beads.instanceMatrix.needsUpdate=true;gold.envMapRotation.set(1.05+Math.sin(t*.9)*.1,lerp(-.7,.5,seg(t,BL(26.8),BL(31))),0);kusu.g.position.copy(WCN);kusu.g.rotation.set(0,-.16+Math.sin(t*.8)*.05,0);kusu.m.forEach((m,i)=>{const k=out(seg(t,BL(26.4)+i*.1,BL(27.6)+i*.1)),e=io(seg(t,z-.05+i*.06,z+.4+i*.06));m.visible=k>0&&e<1;m.scale.set(WSZ*(1-e*.3),WSZ*(1-e*.3),Math.max(.002,WSZ*k*(1-e)))})}

// ── 空气里的浮尘：景深下化成光斑 ──
const DN=1100,dp=new Float32Array(DN*3),dc=new Float32Array(DN*3),ds=[];for(let i=0;i<DN;i++){const s=i%2;ds.push([(rnd()-.5)*(s?34:9),s?FLOOR+rnd()*13:(rnd()-.5)*9,s?ST+16-rnd()*34:14-rnd()*95,rnd()*9]);const b=.25+rnd()*rnd()*1.6;C0.set(rnd()>.5?0xc9b4ff:0xffd9b0).multiplyScalar(b);dc.set([C0.r,C0.g,C0.b],i*3)}
const dg=new THREE.BufferGeometry();dg.setAttribute('position',new THREE.BufferAttribute(dp,3));dg.setAttribute('color',new THREE.BufferAttribute(dc,3));
const dot=(()=>{const c=new OffscreenCanvas(64,64),x=c.getContext('2d'),g=x.createRadialGradient(32,32,0,32,32,32);g.addColorStop(0,'#fff');g.addColorStop(.4,'#fff');g.addColorStop(1,'#0000');x.fillStyle=g;x.fillRect(0,0,64,64);return new THREE.CanvasTexture(c)})();
const dust=new THREE.Points(dg,new THREE.PointsMaterial({size:.045,map:dot,vertexColors:true,transparent:true,depthWrite:false,blending:THREE.AdditiveBlending}));dust.frustumCulled=false;scene.add(dust);
function setDust(t){for(let i=0;i<DN;i++){const d=ds[i];dp[i*3]=d[0]+Math.sin(t*.35+d[3]*3)*.4;dp[i*3+1]=d[1]+Math.sin(t*.28+d[3]*5)*.35;dp[i*3+2]=d[2]+Math.cos(t*.3+d[3])*.4}dg.attributes.position.needsUpdate=true}

// ── 地面：镜像相机渲一遍，按「离地多远」决定糊多少 ──
const rf=new THREE.WebGLRenderTarget(W*2/3,H*2/3,{type:THREE.HalfFloatType});rf.depthTexture=new THREE.DepthTexture(W*2/3,H*2/3,THREE.FloatType);
const vc=new THREE.PerspectiveCamera(),clipP=[new THREE.Plane(new V(0,1,0),-FLOOR-.005)];
const floor=new THREE.Mesh(new THREE.PlaneGeometry(400,400).rotateX(-Math.PI/2),new THREE.ShaderMaterial({transparent:true,depthWrite:true,uniforms:{c:{value:rf.texture},d:{value:rf.depthTexture},m:{value:new THREE.Matrix4()},cp:{value:new V()},j:{value:0},o:{value:0},n:{value:.1},f:{value:260}},
 vertexShader:'uniform mat4 m;varying vec4 q;varying vec3 w;void main(){vec4 p=modelMatrix*vec4(position,1.);w=p.xyz;q=m*p;gl_Position=projectionMatrix*viewMatrix*p;}',
 fragmentShader:`varying vec4 q;varying vec3 w;uniform sampler2D c,d;uniform vec3 cp;uniform float j,o,n,f;float h(vec2 p){return fract(sin(dot(p,vec2(12.9898,78.233)))*43758.5453);}
 float hit(vec2 u){return n*f/(f-(f-n)*texture2D(d,u).r);}
 void main(){vec2 u=q.xy/q.w*.5+.5;float z=min(hit(u),min(hit(u+vec2(0.,.03)),hit(u-vec2(0.,.03))));float g=clamp((z-q.w)/z,0.,1.);vec3 s=vec3(0.);float a=6.2832*(h(gl_FragCoord.xy)+j*.618034);
 for(int i=0;i<6;i++){float t=a+float(i)*2.39996,k=sqrt((float(i)+fract(j*.754877+h(gl_FragCoord.yx)))/6.);s+=min(texture2D(c,u+vec2(cos(t)*.055,sin(t)*.15)*k*g).rgb,vec3(3.));}s/=6.;
 float nv=normalize(cp-w).y,fr=.10+.90*pow(1.-nv,4.);float D=length((w.xz-vec2(0.,${ST}.))*vec2(1.,.8));vec3 b=vec3(.010,.006,.026)+vec3(.030,.016,.085)*exp(-D*D*.014);
 gl_FragColor=vec4(b+s*fr*.95*exp(-g*1.5),o*(1.-smoothstep(16.,46.,D)));}`}));
floor.position.set(0,FLOOR,ST);floor.visible=false;scene.add(floor);

const beams=[-1,0,1,2].map(i=>{const m=new THREE.Mesh(new THREE.PlaneGeometry(1,1).translate(0,-.5,0),new THREE.ShaderMaterial({transparent:true,depthWrite:false,side:THREE.DoubleSide,blending:THREE.AdditiveBlending,uniforms:{c:{value:new THREE.Color([0x7c50ff,0xc76bff,0x4f7dff,0xff6fae][i+1])},o:{value:0}},vertexShader:'varying vec2 u;void main(){u=uv;gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}',fragmentShader:'varying vec2 u;uniform vec3 c;uniform float o;void main(){float y=1.-u.y,w=mix(.05,.5,y),d=abs(u.x-.5)/w;float a=exp(-d*d*3.5)*(1.-smoothstep(.25,1.,y))*smoothstep(0.,.05,y);gl_FragColor=vec4(c*a*o,1.);}'}));m.visible=false;scene.add(m);return m});
// ── 应用图标：片尾的一块小砖 ──
const it=await tex('/work/icon.png');it.repeat.set(1,1);const icon=new THREE.Group();{const w=1.25,b=sh(new THREE.Mesh(new THREE.ExtrudeGeometry(rr(w,w,.32),{depth:.16,bevelThickness:.04,bevelSize:.04,bevelSegments:6,curveSegments:16}),new THREE.MeshPhysicalMaterial({color:0xf3eeff,roughness:.25,clearcoat:1,envMapIntensity:1.4})));b.position.z=-.2;const p=new THREE.Mesh(boxUV(new THREE.ShapeGeometry(rr(w,w,.32),16),w,w),new THREE.MeshPhysicalMaterial({map:it,transparent:true,roughness:.35,clearcoat:1,clearcoatRoughness:.05,emissiveMap:it,emissive:0xffffff,emissiveIntensity:.3}));p.position.z=.006;icon.add(b,p);icon.visible=false;scene.add(icon)}

// ── 运镜 ──
const look=new V();
function setCam(t){
 const f=io(seg(t,B(6),B(10.4)));const tz=lerp(16,-34,Math.pow(seg(t,0,B(11.2)),1.2));
 cam.position.set(Math.sin(t*.7)*.6*(1-f),Math.cos(t*.55)*.4*(1-f),lerp(tz,-82,f));look.set(Math.sin(t*.5)*.9*(1-f),0,lerp(tz-20,ST,f));
 const h=Math.sin(seg(t,B(8),B(14))*Math.PI);cam.position.x+=h*7.5;cam.position.y+=h*2.6;
 let roll=(1-f)*Math.sin(t*.45)*.14-h*.05;
 const g=out(seg(t,B(14),B(16)));if(g>0){const q=t-B(16);P.set(Math.sin(q*.33)*.55,.42+Math.sin(q*.21)*.16,ST+14.6);cam.position.lerp(P,g);look.lerp(P.set(Math.sin(q*.33)*.12,-.2,ST),g)}
 const L=io(seg(t,BO(39.3),BO(43)));if(L>0){const q=t-BO(43);P.set(Math.sin(q*.2-.42)*5.2*L,.35,ST+20.5-q*.42);cam.position.lerp(P,L);look.lerp(P.set(0,-.75,ST),L);cam.position.x+=Math.sin(L*Math.PI)*6}
 const im=t>=B(14)?Math.exp(-(t-B(14))*7):0;roll+=Math.sin(t*70)*im*.01;cam.position.y+=Math.sin(t*83)*im*.1;
 cam.up.set(Math.sin(roll),Math.cos(roll),0);cam.lookAt(look);
 const tn=1-f;return {ap:lerp(.03,.075,tn)*(1-g)+.058*g, fd:tn>.5?lerp(cam.position.distanceTo(look),11.5,tn):cam.position.distanceTo(look)}}
const Rr=new V(),Uu=new V();
function setWords(t){{const k=seg(t,B(1)-.14,B(1)+.2)*(1-seg(t,B(8.3),B(8.3)+.3));shade.visible=k>0;shade.position.copy(cam.position).addScaledVector(CF,12.4);shade.quaternion.copy(cam.quaternion);shade.scale.set(15,8.5,1);shade.material.opacity=.72*k}
 words.forEach((w,i)=>{const a=B(1+i*2),b=B(2.3+i*2),e=seg(t,b,b+.27),on=t>a-.14&&t<b+.27;w.g.visible=on;if(!on)return;
  // 整个字始终完整：近处弹到位（逐字错开），停住让人看清，再从镜头两侧掠过去
  const D=lerp(15.5,11.4,out(seg(t,a-.14,a+.36)))-(t-a)*.45-e*e*13;Rr.crossVectors(CF,cam.up).normalize();Uu.crossVectors(Rr,CF);w.g.position.copy(cam.position).addScaledVector(CF,D);w.g.quaternion.copy(cam.quaternion);
  w.m.forEach((m,n)=>{const s=n-(w.m.length-1)/2,k=seg(t,a-.1+n*.05,a+.24+n*.05),p=back(k),q=1-out(k);m.visible=k>0;m.scale.setScalar(Math.max(.001,w.size*lerp(.2,1,p)));m.position.set(m.userData.x+s*e*e*7,m.userData.y-q*.9+e*e*s*2,0);m.rotation.set(q*.5,-q*.55+Math.sin((t-a)*1.4)*.12+s*e*1.6,s*e*.5)})});
 const a=B(TL.wall),b=B(13.9),on=t>a&&t<b+.5;all.g.visible=on;if(on){all.g.position.set(0,.25,ST+5.2);all.m.forEach((m,i)=>{const k=back(seg(t,a+i*.09,a+.55+i*.09)),e=seg(t,b,b+.45),s=i-1.5;m.visible=k>.01;m.scale.setScalar(Math.max(.001,all.size*k));m.position.set(m.userData.x+s*e*7,m.userData.y+(1-k)*-1.5+e*(i%2?3:-2),e*13);m.rotation.set((1-k)*1.6+e*2*(i%2?1:-1),e*s*2+.0,e*s*.7)})}
 pearl.envMapRotation.set(.9,lerp(-1.1,1.1,seg(t,BO(45.5),BO(52))),0);logo.g.visible=t>pop(0);logo.g.position.set(0,LY,ST);logo.m.forEach((m,i)=>{const k=back(seg(t,pop(i),pop(i)+.5));m.visible=k>.001;m.scale.setScalar(Math.max(.001,LOGO*lerp(.8,1,k)));m.scale.z=Math.max(.001,LOGO*k*1.15);m.rotation.y=(1-k)*.7+Math.sin(t*.9-i*.5)*.05;m.position.z=Math.sin(seg(t,pop(i),pop(i)+.5)*Math.PI)*.8});
 const q=back(seg(t,BO(46),BO(47.2)));icon.visible=t>BO(46);icon.position.set(0,2.55+(1-q)*1.4,ST);icon.scale.setScalar(Math.max(.001,q));icon.rotation.set(0,(1-q)*3+Math.sin(t*.8)*.18,0)}
function setScreens(t){const z=ST,NP=cfg.pages.length,NF=cfg.features.length;for(const k in sc)sc[k].put(0,0,0,0,0,0,0);
 // 媒体库：每页一块屏，叠成一摞，最底下那块就是查词的视频；看完一页，最前面那块沿弧线滑走，后一块顺势顶上来
 {const a=back(seg(t,B(14)-.12,B(15.6))),st=[...TL.pages.slice(1),TL.lookup];let s=0;for(const k of st)s+=io(seg(t,B(k-.85),B(k+.75)));
  if(t>B(14)-.12&&t<BL(33))for(let i=0;i<=NP;i++){const u=i-s;if(u<=-1)continue;const f=clamp(-u),q=clamp(u,0,3),d=out(seg(t,B(14.6)+i*.1,B(16.6)+i*.1));
   if(i>0&&d<=0)continue;const px=q*1.5*d-f*f*4-f*9.5,py=lerp(0,.12,a)+q*.5*d+Math.sin(f*Math.PI)*.35,pz=z-6*(1-a)-q*2.5*d+Math.sin(f*Math.PI)*1.6,ry=(1-a)*.9-q*.13*d+f*.95;
   if(i<NP)sc['p'+i].put(px,py,pz,(1-a)*-.5,ry,f*.05,lerp(.45,1,a));
   else{const m=io(seg(t,BL(24.9),BL(26.6))),o=io(seg(t,BL(31.4),BL(33)));sc.vid.put(px-m*3-o*13,py-m*.02,pz-m*2.2-o*3,0,ry+m*.36-o*.8,0,lerp(.45,1,a))}}}
 // 功能：几块屏排成弧，一块一块滑过正中
 {const a=t-BL(31.1),e=io(seg(t,BO(39.2),BO(41)));let s=0;for(let i=1;i<NF;i++)s+=io(seg(t,B(TL.features[i]-.6),B(TL.features[i]+.6)));
  for(let i=0;i<NF;i++){const q=out(seg(a,.1+Math.min(i,2)*.12,1.1+Math.min(i,2)*.12));if(a<=0||e>=1)break;const u=i-s;if(Math.abs(u)>2.2)continue;
   sc['f'+i].put(u*8.7+(1-q)*15,.12+e*6,z-Math.abs(u)*3.6-e*26,0,-u*.62,e*(i-(NF-1)/2)*.6,q*(1-e*.75))}}}
function setShapes(t){for(const o of shapes){const a=back(seg(t,B(14.3)+o.i*.09,B(16.6)+o.i*.09)),e=io(seg(t,BO(39.4),BO(41))),b=t>BO(45)?back(seg(t,BO(45)+o.i*.07,BO(46.6)+o.i*.07)):0;let s=o.s*Math.max(0,a*(1-e)),k=1;if(b>0){s=o.s*.72*b;k=1.24}
  if(o.h[0]>0&&o.h[0]<12&&b===0)s*=1-io(seg(t,BL(24.6),BL(25.8)))*(1-io(seg(t,BL(31.2),BL(32.4))));o.m.visible=s>.01;o.m.scale.setScalar(Math.max(s,.001)*(1+.05*Math.exp(-((t-cfg.bgm.first)%cfg.bgm.beat)*9)));o.m.position.set(b>0&&o.i===6?4.6:o.h[0]*k,Math.max(o.h[1]*(b>0?.8:1)+(b>0?.3:0)+Math.sin(t*.8+o.i*1.7)*.22,FLOOR+s*1.25),o.h[2]);o.m.rotation.set(Math.sin(t*.6+o.i)*.45,Math.sin(t*.45+o.i*2)*.6,t*.3*(o.i%2?1:-1))}}
let lens={ap:0,fd:10};const A=new V(),D0=new V(),T0=new V(),ctr=new V();
function aim(l,dir,dist,half,ju,jv){l.target.position.copy(ctr);T0.set(0,1,0).cross(dir).normalize();l.target.position.addScaledVector(T0,ju*half/1024);l.position.copy(l.target.position).addScaledVector(dir,dist);l.position.y+=jv*half/1024;const q=l.shadow.camera;if(q.right!==half){q.left=q.bottom=-half;q.right=q.top=half;q.updateProjectionMatrix()}}
function update(t,i=0){lens=setCam(t);CF.subVectors(look,cam.position).normalize();setCards(t);setScreens(t);setWords(t);setShapes(t);setPts(t);setRip(t);setDust(t);
 const n=seg(t,B(8),B(10.8)),st=io(seg(t,B(13.9),B(15.4))),flash=t>=B(14)?Math.exp(-(t-B(14))*4):0;
 {const h=1-seg(t,B(7),B(9.6));halo.visible=h>0;halo.position.copy(cam.position).addScaledVector(CF,48);halo.quaternion.copy(cam.quaternion);halo.scale.setScalar(30);halo.material.opacity=.9*h}
 sky.position.copy(cam.position);sky.material.uniforms.k.value=2.2*flash;sky.material.uniforms.s.value=n;scene.fog.near=lerp(15,30,n);scene.fog.far=lerp(62,100,n);scene.fog.color.setRGB(lerp(.165,.0040,n),lerp(.085,.0024,n),lerp(.45,.0144,n));
 beams.forEach((m,i)=>{m.visible=st>0;m.position.set((i-1.5)*9.5,15,ST-17-i);m.scale.set(13,27,1);m.rotation.z=Math.sin(t*.5+i*1.9)*.24+(1.5-i)*.05;m.material.uniforms.o.value=st*(.09+.06*Math.exp(-((t-cfg.bgm.first+i*cfg.bgm.beat/2)%(cfg.bgm.beat*2))*4)+flash*.5)});
 floor.visible=st>0;floor.material.uniforms.o.value=st;
 // 灯光：采样序号决定这一次打在哪个角度
 ctr.set(0,st>0?0:cam.position.y,Math.max(cam.position.z-17,ST-1));const half=lerp(20,15,st),u=hal(i+1,2),v=hal(i+1,3),ph=u*Math.PI*2,rd=Math.sqrt(v);
 D0.set(lerp(3.2,-5.5,st),8,lerp(9,7.5,st)).normalize();const ca=.085;D0.x+=Math.cos(ph)*rd*ca;D0.y+=Math.sin(ph)*rd*ca;D0.normalize();aim(key,D0,34,half,u-.5,v-.5);key.intensity=lerp(lerp(3.6,2.5,n),1.7,st)*(1+flash*1.2);
 const u2=hal(i+1,5),v2=hal(i+1,7),p=u2*Math.PI*2,q=Math.sqrt(v2);A.set(0,.55,1).normalize();T0.set(1,0,0);Uu.crossVectors(A,T0);D0.copy(A).multiplyScalar(Math.sqrt(1-v2)).addScaledVector(T0,Math.cos(p)*q).addScaledVector(Uu,Math.sin(p)*q).normalize();if(D0.y<-.2)D0.y*=-.4;D0.normalize();
 dome.color.setRGB(lerp(.86,1,clamp(D0.x*.5+.5)),.82,lerp(1.12,.92,clamp(D0.x*.5+.5)));aim(dome,D0,34,half,v2-.5,u2-.5);dome.intensity=lerp(lerp(3.2,1.45,n),.85,st);
 // 彩灯：隧道里从深处迎面掠过，一拍半一盏；舞台上固定做轮廓光
 const w1=((t/.72)%1),w2=((t/.72+.5)%1),tn=1-n;p1.position.set(lerp(-11,-1.1,tn),lerp(7,.7,tn),lerp(lerp(ST+9,ST+4,st),cam.position.z-44*(1-w1)+4,tn));p2.position.set(lerp(12,1.1,tn),lerp(5,-.7,tn),lerp(lerp(ST+9,ST+4,st),cam.position.z-44*(1-w2)+4,tn));{const g1=Math.sin(w1*Math.PI)*io(seg(44*(1-w1)-4,15,26)),g2=Math.sin(w2*Math.PI)*io(seg(44*(1-w2)-4,15,26)),wall=io(seg(t,B(9.8),B(11.5)));p1.intensity=lerp(lerp(16,60,st)*wall,120*g1,tn);p2.intensity=lerp(lerp(13,50,st)*wall,105*g2,tn)}
 let m=null,bs=0;for(const k in sc)if(sc[k].g.visible){const s=1/(1+Math.abs(sc[k].g.position.x)*.4);if(s>bs){bs=s;m=sc[k]}}if(m){p3.color.copy(m.avg);p3.position.set(m.g.position.x,m.g.position.y-.6,m.g.position.z+2.6);p3.intensity=26*bs}else p3.intensity=0}

// ── 字幕层 ──
const ov=new OffscreenCanvas(OW,OH),x=ov.getContext('2d'),ovt=new THREE.CanvasTexture(ov);ovt.colorSpace=THREE.NoColorSpace;ovt.generateMipmaps=false;ovt.minFilter=THREE.LinearFilter;ovt.premultiplyAlpha=false;
const F='"Noto Sans SC","Noto Sans CJK SC","Microsoft YaHei UI",sans-serif';
const line=(t,a,b,txt,y,size,wt=600)=>{if(t<a||t>b)return;const e=io(seg(t,b-.3,b));x.save();x.font=`${wt} ${size}px ${F}`;x.textBaseline='middle';x.shadowColor='rgba(4,0,16,.75)';x.shadowBlur=24;x.letterSpacing='3px';let px=(OW-x.measureText(txt).width)/2;[...txt].forEach((c,i)=>{const q=out(seg(t,a+i*.022,a+.45+i*.022));x.globalAlpha=q*(1-e);x.fillStyle='#fff';x.fillText(c,px,y+(1-q)*26);px+=x.measureText(c).width});x.restore()};
function cap(t,a,b,tag,txt){if(t<a||t>b)return;const e=io(seg(t,b-.3,b)),y=982;x.save();x.textBaseline='middle';x.font=`700 30px ${F}`;const tw=x.measureText(tag).width+50;x.font=`800 47px ${F}`;x.letterSpacing='1px';const w=x.measureText(txt).width,L=(OW-tw-24-w)/2,k=back(seg(t,a,a+.3));
 x.globalAlpha=clamp(k)*(1-e);x.save();x.translate(L+tw/2,y+e*30);x.scale(Math.max(k,.01),Math.max(k,.01));const g=x.createLinearGradient(0,-29,0,29);g.addColorStop(0,'#efe6ff');g.addColorStop(1,'#c9b2ff');x.fillStyle=g;x.shadowColor='rgba(120,70,255,.55)';x.shadowBlur=26;x.beginPath();x.roundRect(-tw/2,-29,tw,58,29);x.fill();x.shadowBlur=0;x.fillStyle='#2a0d6b';x.font=`700 30px ${F}`;x.textAlign='center';x.fillText(tag,0,2);x.restore();
 x.font=`800 47px ${F}`;x.textAlign='left';x.shadowColor='rgba(4,0,16,.85)';x.shadowBlur=22;const q=out(seg(t,a,a+.2));x.globalAlpha=q*(1-e);x.fillStyle='#fff';x.fillText(txt,L+tw+24+(1-q)*18,y+e*30);x.restore()}   // 整句一起出来：逐字打会吃掉本来就不多的阅读时间

function overlay(t){x.clearRect(0,0,OW,OH);
 {const a=B(TL.wall+.35),k=out(seg(t,a,a+.22))*(1-io(seg(t,B(13.65),B(13.95))));if(k>0){x.save();x.globalAlpha=k;x.font=`700 50px ${F}`;x.letterSpacing='3px';const w=x.measureText(cfg.wall.line).width+110;x.fillStyle='rgba(13,5,36,.92)';x.shadowColor='rgba(8,2,24,.9)';x.shadowBlur=60;x.beginPath();x.roundRect((OW-w)/2,816,w,100,50);x.fill();x.shadowBlur=0;x.fillStyle='#fff';x.textAlign='center';x.textBaseline='middle';x.fillText(cfg.wall.line,OW/2+1.5,868);x.restore()}}
 cfg.pages.forEach((v,i)=>cap(t,B(TL.pages[i]+(i?.35:2)),B(i+1<TL.pages.length?TL.pages[i+1]-.35:TL.lookup-.4),v.tag,v.caption));
 cap(t,BL(22.6),BL(30.9),cfg.lookup.tag,cfg.lookup.caption);
 cfg.features.forEach((v,i)=>cap(t,B(TL.features[i]+(i?.35:1)),i+1<TL.features.length?B(TL.features[i+1]-.35):BO(39.3),v.tag,v.caption));
 if(t>BL(27.3)&&t<BL(30.7)){const k=out(seg(t,BL(27.3),BL(28)))*(1-seg(t,BL(30.2),BL(30.7))),pill=(txt,y,font,c)=>{x.font=font;const w=x.measureText(txt).width+64;x.fillStyle='rgba(10,4,28,.72)';x.shadowColor='rgba(6,2,20,.8)';x.shadowBlur=30;x.beginPath();x.roundRect(1478-w/2,y-38,w,76,38);x.fill();x.shadowBlur=0;x.fillStyle=c;x.fillText(txt,1478,y+2)};x.save();x.globalAlpha=k;x.textAlign='center';x.textBaseline='middle';pill([...cfg.lookup.reading].join(' '),262+(1-k)*20,'700 50px "Noto Serif JP","Yu Mincho",serif','#ffe2b8');pill(cfg.lookup.meaning,722-(1-k)*20,`700 44px ${F}`,'#fff');x.restore()}
 {const k=out(seg(t,BO(46),BO(47)));if(k>0){x.save();x.globalAlpha=k*.8;x.translate(OW/2,912);x.scale(1,.2);const g=x.createRadialGradient(0,0,60,0,0,560);g.addColorStop(0,'rgba(10,3,28,.95)');g.addColorStop(.55,'rgba(10,3,28,.7)');g.addColorStop(1,'rgba(10,3,28,0)');x.fillStyle=g;x.fillRect(-560,-560,1120,1120);x.restore()}}
 line(t,BO(46.2),cfg.end+9,cfg.outro.line,912,58,700);
 const fo=seg(t,cfg.end-.5,cfg.end),fi=1-seg(t,0,.35);if(fo||fi){x.globalAlpha=1;x.fillStyle=`rgba(0,0,0,${Math.max(fo,fi)})`;x.fillRect(0,0,OW,OH)}ovt.needsUpdate=true}

// ── 累积渲染 ──
const rt=new THREE.WebGLRenderTarget(W,H,{type:THREE.HalfFloatType}),acc=new THREE.WebGLRenderTarget(W,H,{type:THREE.FloatType,depthBuffer:false});
const add=new FullScreenQuad(new THREE.ShaderMaterial({uniforms:{m:{value:rt.texture},w:{value:1}},vertexShader:'varying vec2 u;void main(){u=uv;gl_Position=vec4(position.xy,0.,1.);}',fragmentShader:'varying vec2 u;uniform sampler2D m;uniform float w;void main(){gl_FragColor=min(texture2D(m,u),vec4(4.))*w;}',blending:THREE.CustomBlending,blendSrc:THREE.OneFactor,blendDst:THREE.OneFactor,depthTest:false,depthWrite:false}));
const comp=new EffectComposer(r,new THREE.WebGLRenderTarget(W,H,{type:THREE.HalfFloatType}));comp.addPass(new TexturePass(acc.texture));comp.addPass(new UnrealBloomPass(new THREE.Vector2(W,H),.34,.8,1.0));
const fin=new ShaderPass({uniforms:{tDiffuse:{value:null},o:{value:null},s:{value:0}},vertexShader:'varying vec2 u;void main(){u=uv;gl_Position=vec4(position.xy,0.,1.);}',fragmentShader:`varying vec2 u;uniform sampler2D tDiffuse,o;uniform float s;
 float n(vec2 p){return fract(sin(dot(p,vec2(12.9898,78.233))+s)*43758.5453);}vec3 e(vec3 c){return mix(c*12.92,1.055*pow(c,vec3(1./2.4))-.055,step(.0031308,c));}
 vec3 sh(vec3 x){vec3 k=vec3(.62)+.38*tanh((x-.62)/.38);return mix(x,k,step(.62,x));}      // 高光肩部：亮处柔和收住，不硬切成白块
 void main(){vec2 d=u-.5;float R=dot(d,d);vec2 ca=d*R*.0045;vec3 c=vec3(texture2D(tDiffuse,u+ca).r,texture2D(tDiffuse,u).g,texture2D(tDiffuse,u-ca).b);
 c*=1.-.5*smoothstep(.40,.86,length(d*vec2(1.,.8)));float l=dot(c,vec3(.2126,.7152,.0722));c=mix(vec3(l),c,1.08);c=sh(max(c,0.));c+=vec3(.0016,.0008,.0045)*(1.-smoothstep(0.,.2,l));
 c=e(clamp(c,0.,1.));vec4 q=texture2D(o,u);c=mix(c,q.rgb,q.a);c+=(n(gl_FragCoord.xy)+n(gl_FragCoord.yx+7.)-1.)*.011*(1.-.6*l);gl_FragColor=vec4(c,1.);}`});
fin.uniforms.o.value=ovt;comp.addPass(fin);
function hal(i,b){let f=1,q=0;while(i>0){f/=b;q+=f*(i%b);i=Math.floor(i/b)}return q}
const R3=new V(),U3=new V(),D3=new V(),fp=new V(),lk=new V();
function reflect(i){vc.position.copy(cam.position);vc.position.y=2*FLOOR-vc.position.y;lk.copy(fp);lk.y=2*FLOOR-lk.y;vc.up.set(cam.up.x,-cam.up.y,cam.up.z);vc.lookAt(lk);vc.near=cam.near;vc.far=cam.far;vc.projectionMatrix.copy(cam.projectionMatrix);vc.projectionMatrixInverse.copy(cam.projectionMatrixInverse);vc.updateMatrixWorld();
 floor.material.uniforms.m.value.multiplyMatrices(vc.projectionMatrix,vc.matrixWorldInverse);floor.material.uniforms.cp.value.copy(cam.position);floor.material.uniforms.j.value=i;floor.visible=false;r.clippingPlanes=clipP;r.setRenderTarget(rf);r.render(scene,vc);r.clippingPlanes=[];floor.visible=true}
async function frame(n,N){const t=n/FPS;update(t);for(const k in sc)await sc[k].load(t);overlay(t);
 r.setRenderTarget(acc);r.setClearColor(0,0);r.clear();add.material.uniforms.w.value=1/N;
 for(let i=0;i<N;i++){update(t+(i/N)*.55*STEP/FPS,i);const a=hal(i+1,2)*Math.PI*2,q=Math.sqrt(hal(i+1,3))*lens.ap;
  D3.subVectors(look,cam.position).normalize();R3.crossVectors(D3,cam.up).normalize();U3.crossVectors(R3,D3);fp.copy(cam.position).addScaledVector(D3,lens.fd);
  cam.position.addScaledVector(R3,Math.cos(a)*q).addScaledVector(U3,Math.sin(a)*q);cam.lookAt(fp);cam.setViewOffset(W,H,hal(i+1,5)-.5,hal(i+1,7)-.5,W,H);cam.updateMatrixWorld();
  r.shadowMap.needsUpdate=true;r.autoClear=true;if(floor.visible)reflect(i);
  r.setRenderTarget(rt);r.render(scene,cam);r.setRenderTarget(acc);r.autoClear=false;add.render(r);r.autoClear=true}
 r.setRenderTarget(null);fin.uniforms.s.value=n%97;comp.render()}
const buf=new Uint8Array(W*H*4);
window.shot=async(t,N=16)=>{const a=performance.now();await frame(Math.round(t*FPS),N);const d=r.domElement.toDataURL('image/jpeg',.92);console.warn(t,'ms',Math.round(performance.now()-a));return d};
window.run=async(a,b,N)=>{let prev=Promise.resolve();for(let n=a;n<b;n+=STEP){await frame(n,N);gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.readPixels(0,0,W,H,gl.RGBA,gl.UNSIGNED_BYTE,buf);await prev;prev=fetch('/frame',{method:'POST',body:buf.slice()})}await prev};
window.ready=true;
