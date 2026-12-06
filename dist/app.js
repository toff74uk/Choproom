import {names,factorySounds,startRack,effects,makeFx,displayValue,context,release,invalidate,silence,trigger,playTime,peak,decode,base64} from './sound.js';
import {icon} from './icons.js';
const $=s=>document.querySelector(s);
const make=(tag,cls,text)=>{const el=document.createElement(tag);if(cls)el.className=cls;if(text!==undefined)el.textContent=text;return el};
const btn=(text,cls,fn)=>{const b=make('button',cls,text);b.onclick=fn;return b};
const padNo=i=>String(i+1).padStart(2,'0');
const letters='ABCD',keys='ZXCVASDFQWER1234';
let sounds=factorySounds(),bank=0,selection=12,kitName='Midnight Dust',kitType='Factory kit',keyboard=true,play=null,expanded=-1;
const defaultPad=(id=null,name='')=>({id,name,start:0,end:id?sounds.get(id).duration:0,mode:'one',fx:startRack()});
const newBanks=()=>Array.from({length:4},(_,b)=>Array.from({length:16},(_,i)=>b===0?defaultPad('f'+i,names[i]):defaultPad()));
let banks=newBanks();
const current=()=>banks[bank][selection],sound=()=>sounds.get(current().id),keyFor=(b,i)=>b*16+i;
let toastTimer=0,drag=null,pendingSample=null;
function notify(message){const t=$('#toast');t.textContent=message;t.classList.add('show');clearTimeout(toastTimer);toastTimer=setTimeout(()=>t.classList.remove('show'),3200)}
function report(e){notify(e.message||'That operation could not be completed.')}
function guarded(fn){return (...args)=>Promise.resolve().then(()=>fn(...args)).catch(report)}
function edit(){kitType='Edited kit';$('#kitType').textContent=kitType}
function select(b,i){
  if(bank!==b||selection!==i){expanded=-1;play=null}
  const changedBank=b!==bank;bank=b;selection=i;
  if(changedBank)drawPads();else document.querySelectorAll('.pad').forEach(p=>{const on=Number(p.dataset.i)===i;p.classList.toggle('selected',on);p.setAttribute('aria-pressed',String(on))});
  drawDetails();
}
function hit(b,i,choose=true){
  if(choose&&(bank!==b||selection!==i))select(b,i);
  const p=banks[b][i],s=sounds.get(p.id);if(!s){notify('Select Load sample to fill this pad.');return}
  try{const run=trigger(keyFor(b,i),p,s);if(b===bank&&i===selection)play=run;$('#status').textContent='Audio online'}catch(e){report(e);return}
  const el=b===bank&&document.querySelector('[data-i="'+i+'"]');if(el){el.classList.add('hit');clearTimeout(el.flash);el.flash=setTimeout(()=>el.classList.remove('hit'),110)}
}
function drawPads(){
  const area=$('#pads');area.replaceChildren();area.classList.toggle('no-keys',!keyboard);
  for(const i of [12,13,14,15,8,9,10,11,4,5,6,7,0,1,2,3]){
    const p=banks[bank][i],el=make('button','pad'+(p.id?'':' empty')+(i===selection?' selected':''));
    el.dataset.i=i;el.dataset.group=Math.floor(i/4);el.setAttribute('aria-label','Pad '+letters[bank]+padNo(i)+' '+(p.name||'Empty'));el.setAttribute('aria-pressed',String(i===selection));
    const top=make('div','pad-top');top.append(make('span','pad-num',padNo(i)),make('kbd','',keys[i]));
    const wave=make('canvas');wave.setAttribute('aria-hidden','true');
    el.append(top,wave,make('span','pad-name',p.name||'Empty'));area.append(el);
    const padBank=bank;let activePointer=null;
    el.onpointerdown=e=>{if(e.button!==0)return;e.preventDefault();activePointer=e.pointerId;el.setPointerCapture(e.pointerId);hit(padBank,i)};
    const up=e=>{if(activePointer!==e.pointerId)return;activePointer=null;if(banks[padBank][i].mode==='gate')release(keyFor(padBank,i))};
    el.onpointerup=el.onpointercancel=el.onlostpointercapture=up;
    el.onclick=e=>{if(e.detail===0)hit(padBank,i)};
    plot(wave,sounds.get(p.id),getComputedStyle(el).getPropertyValue('--c').trim(),false,p.start,p.end);
  }
  $('#banks').replaceChildren(...Array.from(letters,(l,b)=>{const x=btn(l,b===bank?'active':'',()=>select(b,selection));x.ariaLabel='Bank '+l;x.setAttribute('aria-pressed',String(b===bank));return x}));
}
function plot(canvas,s,color,editor=false,start=0,end=s?.duration){
  const r=canvas.getBoundingClientRect(),d=Math.min(window.devicePixelRatio||1,2);
  if(r.width<1)return;const w=Math.max(2,Math.round(r.width*d)),h=Math.max(2,Math.round(r.height*d));canvas.width=w;canvas.height=h;
  const c=canvas.getContext('2d');c.clearRect(0,0,w,h);
  if(editor){c.fillStyle='#2b1a26';c.fillRect(0,0,w,h);c.strokeStyle='#4a2b3e';c.lineWidth=.65*d;c.beginPath();for(let i=1;i<16;i++){c.moveTo(w*i/16,0);c.lineTo(w*i/16,h)}for(let i=1;i<6;i++){c.moveTo(0,h*i/6);c.lineTo(w,h*i/6)}c.stroke()}
  c.fillStyle=color;c.fillRect(0,h/2,w,Math.max(1,d*.55));if(!s)return;
  const from=editor?0:Math.floor(start*s.rate),to=editor?s.data.length:Math.ceil(end*s.rate),n=Math.max(1,to-from);
  const bar=editor?Math.max(1,d):Math.max(2,2.6*d),count=Math.max(1,Math.floor(w/bar)),amp=editor?.46:.49;
  for(let j=0;j<count;j++){
    const a=from+Math.floor(n*j/count),b=Math.min(s.data.length,from+Math.max(1,Math.floor(n*(j+1)/count)));
    const stride=Math.max(1,Math.floor((b-a)/120));let hi=0,lo=0;
    for(let i=a;i<b;i+=stride){const v=s.data[i];hi=Math.max(hi,v);lo=Math.min(lo,v)}
    const top=h/2-Math.pow(hi,.72)*h*amp,bot=h/2+Math.pow(-lo,.72)*h*amp;
    c.fillRect(j*w/count,top,editor?Math.ceil(w/count):Math.max(1,w/count-d*.7),Math.max(1,bot-top));
  }
  if(editor){const p=current();c.fillStyle='#0c0b11a8';c.fillRect(0,0,w*p.start/s.duration,h);c.fillRect(w*p.end/s.duration,0,w,h)}
}
function drawWave(){
  const s=sound(),p=current();plot($('#wave'),s,'#ff69a6',true);
  $('#trimStart').style.left=(s?p.start/s.duration*100:0)+'%';
  $('#trimEnd').style.left='calc('+(s?p.end/s.duration*100:100)+'% - 2px)';
  $('#startTime').value=p.start.toFixed(3);$('#endTime').value=p.end.toFixed(3);
}
function drawDetails(){
  const p=current(),s=sound();
  $('#editorTag').textContent='PAD '+letters[bank]+padNo(selection);
  $('#fileName').textContent=s?.name||'Empty pad';
  $('#fileMeta').textContent=s?[(s.rate/1000).toFixed(s.rate%1000?1:0)+' kHz',s.channels===1?'Mono':s.channels===2?'Stereo':s.channels+' channels',s.duration.toFixed(2)+' s'].join('  ·  '):'Load a sample to begin';
  ['audition','chop','startTime','endTime'].forEach(id=>$('#'+id).disabled=!s);
  $('#timeline').replaceChildren(...[0,.25,.5,.75,1].map(t=>make('span','',((s?.duration||0)*t).toFixed(2)+'s')));
  drawWave();drawRack();
  for(const [id,mode] of [['oneShot','one'],['gate','gate']]){$('#'+id).classList.toggle('active',p.mode===mode);$('#'+id).setAttribute('aria-pressed',String(p.mode===mode))}
  $('#keyboard').setAttribute('aria-pressed',String(keyboard));$('#keyboard .light').style.background=keyboard?'':'#65636a';
}
function render(){$('#kitName').textContent=kitName;$('#kitType').textContent=kitType;$('#sampleCount').textContent=new Set(banks.flat().map(p=>p.id).filter(Boolean)).size+' samples';drawPads();drawDetails()}
function updateTrim(start,end){
  const p=current(),s=sound();if(!s)return;
  const gap=Math.min(.005,s.duration/2);
  p.start=Math.max(0,Math.min(s.duration-gap,start,end-gap));p.end=Math.min(s.duration,Math.max(p.start+gap,end));
  edit();drawWave();
}
const scope=$('#scope');
const pointerPos=e=>Math.max(0,Math.min(1,(e.clientX-scope.getBoundingClientRect().left)/scope.clientWidth))*(sound()?.duration||0);
scope.onpointerdown=e=>{if(!sound())return;e.preventDefault();scope.setPointerCapture(e.pointerId);const v=pointerPos(e),p=current();drag=Math.abs(v-p.start)<=Math.abs(v-p.end)?'start':'end';scope.onpointermove(e)};
scope.onpointermove=e=>{if(!drag)return;const v=pointerPos(e),p=current();drag==='start'?updateTrim(v,p.end):updateTrim(p.start,Math.max(p.start+.005,v))};
scope.onpointerup=scope.onpointercancel=()=>{if(drag){drag=null;drawPads()}};
for(const id of ['startTime','endTime'])$('#'+id).onchange=()=>{const p=current(),v=Number($('#'+id).value);if(Number.isFinite(v))id==='startTime'?updateTrim(v,p.end):updateTrim(p.start,Math.max(p.start+.005,v));drawPads()};
function drawRack(){
  const box=$('#rack');box.replaceChildren();
  current().fx.forEach((fx,i)=>{
    const def=effects[fx.type],item=make('div','fx-item'),head=make('div','fx-head');item.style.setProperty('--fx',def.color);
    const symbol=make('span','fx-symbol');symbol.innerHTML=icon(def.icon);
    const toggleDetail=()=>{expanded=expanded===i?-1:i;drawRack()};
    const title=btn(def.name,'fx-title',toggleDetail);title.insertAdjacentHTML('beforeend',icon('down'));title.setAttribute('aria-expanded',String(expanded===i));
    const right=make('div','fx-right'),value=make('span','fx-value',displayValue(fx));
    const dial=btn('','knob',toggleDetail);dial.ariaLabel='Adjust '+def.name;
    const rot=()=>dial.style.setProperty('--rot',(-135+270*(fx.value-def.min)/(def.max-def.min))+'deg');rot();
    const toggle=btn('','toggle'+(fx.on?' on':''),()=>{fx.on=!fx.on;invalidate(keyFor(bank,selection));edit();drawRack()});
    toggle.setAttribute('role','switch');toggle.setAttribute('aria-checked',String(fx.on));toggle.ariaLabel='Enable '+def.name;
    right.append(value,dial,toggle);head.append(symbol,title,right);item.append(head);
    if(expanded===i){const row=make('div','fx-detail'),r=make('input');r.type='range';r.min=def.min;r.max=def.max;r.step=def.step;r.value=fx.value;r.ariaLabel=def.param;
      r.oninput=()=>{fx.value=Number(r.value);value.textContent=displayValue(fx);rot();invalidate(keyFor(bank,selection));edit()};
      const remove=btn('','',()=>{current().fx.splice(i,1);invalidate(keyFor(bank,selection));expanded=-1;edit();drawRack()});remove.innerHTML=icon('trash');remove.ariaLabel='Remove '+def.name;
      row.append(make('span','',def.param),r,remove);item.append(row)}
    box.append(item);
  });
  if(!box.children.length)box.append(make('p','fx-empty','Add an effect to this pad.'));
}
const dlg=$('#modal'),content=$('#modalContent');
function close(){dlg.close()}
function openDialog(title,...nodes){$('#modalTitle').textContent=title;content.replaceChildren(...nodes);if(!dlg.open)dlg.showModal()}
$('#closeModal').onclick=close;dlg.onclick=e=>{if(e.target===dlg){const r=dlg.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)close()}};
const field=(name,control)=>{const l=make('label','field',name);l.append(control);return l};
const sel=(options,index=0)=>{const x=make('select');options.forEach((v,i)=>x.add(new Option(v,i)));x.selectedIndex=index;return x};
const actions=(...els)=>{const r=make('div','dialog-actions');r.append(...els);return r};
const choice=(name,type,fn,meta='')=>{const el=btn('','choice',fn);el.innerHTML=icon(type);el.append(make('strong','',name));if(meta)el.append(make('small','',meta));return el};
$('#addFx').onclick=()=>{const list=make('div','modal-grid');for(const [type,def] of Object.entries(effects))list.append(choice(def.name,def.icon,()=>{current().fx.push(makeFx(type));invalidate(keyFor(bank,selection));expanded=current().fx.length-1;edit();drawRack();close()}));openDialog('Add an effect',list)};
function pickSample(){pendingSample={bank,selection};$('#sampleInput').click()}
$('#loadSample').onclick=$('#swapSample').onclick=pickSample;
$('#sampleInput').onchange=guarded(async e=>{
  const f=e.target.files[0],target=pendingSample||{bank,selection};e.target.value='';if(!f)return;
  const model=banks;notify('Opening '+f.name+'…');
  const s=await decode(new Uint8Array(await f.arrayBuffer()),f.name);if(banks!==model)return;
  const id='u'+crypto.randomUUID(),p=defaultPad();sounds.set(id,s);p.id=id;p.name=f.name.replace(/\.[^.]+$/,'');p.end=s.duration;
  invalidate(keyFor(target.bank,target.selection));banks[target.bank][target.selection]=p;select(target.bank,target.selection);edit();render();notify('Loaded onto '+letters[target.bank]+padNo(target.selection));
});
$('#audition').onclick=()=>hit(bank,selection);
$('#stopAll').onclick=()=>{silence();play=null;notify('All pads stopped')};
$('#oneShot').onclick=()=>{current().mode='one';edit();drawDetails()};$('#gate').onclick=()=>{current().mode='gate';edit();drawDetails()};
$('#keyboard').onclick=()=>{keyboard=!keyboard;drawPads();drawDetails()};
const held=new Map();
document.addEventListener('keydown',e=>{if(dlg.open||!keyboard||e.repeat||e.ctrlKey||e.metaKey||e.altKey||/INPUT|SELECT|TEXTAREA/.test(e.target.tagName))return;
  const i=keys.indexOf(e.key.toUpperCase());if(i<0||e.key.length!==1)return;e.preventDefault();held.set(e.code,{b:bank,i});hit(bank,i)});
document.addEventListener('keyup',e=>{const h=held.get(e.code);if(h){if(banks[h.b][h.i].mode==='gate')release(keyFor(h.b,h.i));held.delete(e.code)}});
window.addEventListener('blur',()=>{held.clear();silence()});
$('#chop').onclick=()=>{
  const p=current(),s=sound();if(!s)return;
  const count=sel(['2 slices','4 slices','8 slices','16 slices'],1),dest=sel(Array.from(letters,l=>'Bank '+l),banks.findIndex(b=>b.every(x=>!x.id))<0?bank:banks.findIndex(b=>b.every(x=>!x.id))),first=sel(['Pad 01']),info=make('div','modal-info'),preview=make('div','slices');
  const n=()=>[2,4,8,16][count.selectedIndex];
  let cuts=[],activeCut=1;
  const cutBox=make('div','cut-box'),cutCanvas=make('canvas'),markerLayer=make('div','cut-markers');
  cutCanvas.setAttribute('aria-label','Trimmed sample waveform with editable slice markers');
  cutBox.append(cutCanvas,markerLayer);
  const cutTime=make('input');cutTime.type='number';cutTime.step='0.001';
  const fine=field('Cut position in seconds',cutTime);
  function resetCuts(){cuts=Array.from({length:n()+1},(_,i)=>p.start+(p.end-p.start)*i/n());activeCut=1}
  function drawCuts(syncInput=true){
    plot(cutCanvas,s,'#ff76aa',false,p.start,p.end);
    markerLayer.replaceChildren(...cuts.slice(1,-1).map((v,j)=>{
      const marker=make('span',j+1===activeCut?'cut-marker active':'cut-marker');
      marker.style.left=(v-p.start)/(p.end-p.start)*100+'%';return marker;
    }));
    fine.firstChild.textContent='Cut '+activeCut+' position in seconds';
    if(syncInput)cutTime.value=Number(cuts[activeCut].toFixed(6));
  }
  function moveCut(v,syncInput=true){
    const gap=Math.min(.001,(p.end-p.start)/(n()*4));
    cuts[activeCut]=Math.min(cuts[activeCut+1]-gap,Math.max(cuts[activeCut-1]+gap,v));drawCuts(syncInput);
  }
  const cutPosition=e=>p.start+Math.max(0,Math.min(1,(e.clientX-cutBox.getBoundingClientRect().left)/cutBox.clientWidth))*(p.end-p.start);
  cutBox.onpointerdown=e=>{
    const v=cutPosition(e);activeCut=1;
    for(let j=2;j<n();j++)if(Math.abs(cuts[j]-v)<Math.abs(cuts[activeCut]-v))activeCut=j;
    cutBox.setPointerCapture(e.pointerId);moveCut(v);
  };
  cutBox.onpointermove=e=>{if(cutBox.hasPointerCapture(e.pointerId))moveCut(cutPosition(e))};
  cutTime.oninput=()=>{if(Number.isFinite(cutTime.valueAsNumber))moveCut(cutTime.valueAsNumber,false)};
  cutTime.onchange=()=>{if(Number.isFinite(cutTime.valueAsNumber))moveCut(cutTime.valueAsNumber);else drawCuts()};
  function refresh(){const size=n(),at=Math.min(Math.max(0,first.selectedIndex),16-size);first.replaceChildren(...Array.from({length:17-size},(_,i)=>new Option('Pad '+padNo(i),i)));first.selectedIndex=at;
    const b=dest.selectedIndex,occupied=banks[b].slice(at,at+size).filter(x=>x.id).length;
    info.textContent=letters[b]+padNo(at)+' – '+letters[b]+padNo(at+size-1)+(occupied?' · Replaces '+occupied+' assigned pad'+(occupied===1?'':'s'):' · Empty destination pads');
    preview.replaceChildren(...Array.from({length:size},(_,i)=>btn(padNo(i),'',()=>{trigger('preview',{...p,start:cuts[i],end:cuts[i+1]},s)})));
    drawCuts();
  }
  count.onchange=()=>{resetCuts();refresh()};dest.onchange=first.onchange=refresh;resetCuts();refresh();
  const assign=btn('Assign slices','button primary',()=>{const b=dest.selectedIndex,at=first.selectedIndex,size=n();if(Number.isFinite(cutTime.valueAsNumber))moveCut(cutTime.valueAsNumber);invalidate('preview');
    for(let j=0;j<size;j++){invalidate(keyFor(b,at+j));banks[b][at+j]={...p,name:p.name+' '+padNo(j),start:cuts[j],end:cuts[j+1],fx:p.fx.map(x=>({...x}))}}
    bank=b;selection=at;expanded=-1;play=null;edit();render();close();notify(size+' slices assigned to bank '+letters[b])});
  openDialog('Chop to pads',make('p','hint','Drag a cut marker to line it up with a hit. Tap a numbered slice to hear it.'),field('Slices',count),cutBox,fine,preview,field('Destination bank',dest),field('Starting pad',first),info,actions(btn('Cancel','button',close),assign));drawCuts();
};
dlg.addEventListener('close',()=>{invalidate('preview');$('#library').classList.remove('active');$('#studio').classList.add('active')});
function dbRequest(mode,fn){return new Promise((resolve,reject)=>{
  const req=indexedDB.open('choproom-kits',1);
  req.onupgradeneeded=()=>req.result.createObjectStore('kits',{keyPath:'name'});
  req.onerror=()=>reject(new Error('Device storage is unavailable. Use a kit file instead.'));
  req.onsuccess=()=>{const db=req.result,tx=db.transaction('kits',mode);const op=fn(tx.objectStore('kits'));tx.oncomplete=()=>{db.close();resolve(op.result)};tx.onabort=tx.onerror=()=>{db.close();reject(new Error('The kit could not be stored on this device. Use Download file.'))}};
})}
function pack(name){
  const ids=new Set(banks.flat().map(p=>p.id).filter(id=>id?.startsWith('u')));
  const assets=Array.from(ids,id=>{const s=sounds.get(id);return {id,name:s.name,bytes:base64(s.bytes)}});
  return {format:'choproom',version:1,name,bank,selection,banks:structuredClone(banks),assets};
}
let openGeneration=0;
async function unpack(data){
  const generation=++openGeneration;
  const fail=()=>{throw new Error('This file is not a valid Choproom kit.')};
  if(data?.format!=='choproom'||data.version!==1||!Array.isArray(data.assets)||!Array.isArray(data.banks)||data.banks.length!==4||typeof data.name!=='string')fail();
  const next=new Map([...sounds].filter(([id])=>id.startsWith('f')));
  for(const a of data.assets){if(typeof a.id!=='string'||!a.id.startsWith('u')||next.has(a.id)||typeof a.name!=='string'||typeof a.bytes!=='string')fail();
    const bytes=Uint8Array.from(atob(a.bytes),c=>c.charCodeAt(0));next.set(a.id,await decode(bytes,a.name))}
  for(const b of data.banks){if(!Array.isArray(b)||b.length!==16)fail();
    for(const p of b){if(!p||typeof p.name!=='string'||!['one','gate'].includes(p.mode)||!Array.isArray(p.fx))fail();
      const s=next.get(p.id);if(p.id!==null&&!s)fail();
      if(!Number.isFinite(p.start)||!Number.isFinite(p.end)||p.start<0||(s&&(p.start>=p.end||p.end>s.duration+.005)))fail();
      if(s)p.end=Math.min(p.end,s.duration);
      for(const fx of p.fx){if(!Object.hasOwn(effects,fx.type)||typeof fx.on!=='boolean'||!Number.isFinite(fx.value)||fx.value<effects[fx.type].min||fx.value>effects[fx.type].max)fail()}
    }
  }
  if(generation!==openGeneration)return;silence();sounds=next;banks=data.banks;kitName=data.name;kitType='Saved kit';bank=Number.isInteger(data.bank)&&letters[data.bank]?data.bank:0;selection=Number.isInteger(data.selection)&&data.selection>=0&&data.selection<16?data.selection:0;expanded=-1;play=null;render();close();notify('Kit opened');
}
function saveDialog(){
  const input=make('input');input.value=kitName;input.maxLength=80;
  const name=()=>input.value.trim()||'Untitled kit';
  const download=btn('Download file','button',guarded(()=>{const k=pack(name()),blob=new Blob([JSON.stringify(k)],{type:'application/json'}),url=URL.createObjectURL(blob),a=make('a');a.href=url;a.download=k.name.replace(/[^\p{L}\p{N} _-]+/gu,'_')+'.chopkit';document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),60000);close();notify('Kit file exported')}));
  const save=btn('Save on device','button primary',guarded(async()=>{const k=pack(name());const existing=await dbRequest('readonly',store=>store.getKey(k.name));
    const write=guarded(async()=>{await dbRequest('readwrite',store=>store.put(k));kitName=k.name;kitType='Saved kit';render();close();notify('Kit saved on this device')});
    if(existing!==undefined){openDialog('Replace saved kit?',make('p','hint','A kit named “'+k.name+'” already exists on this device.'),actions(btn('Back','button',saveDialog),btn('Replace kit','button primary',write)))}else await write()}));
  openDialog('Save kit',field('Kit name',input),make('p','hint','Save on this device, or download a portable kit with your samples, chops and effects.'),actions(download,save));
}
$('#saveKit').onclick=saveDialog;
function safeLoad(fn){if(kitType!=='Edited kit'){fn();return}openDialog('Switch kit?',make('p','hint','Your current kit has unsaved edits.'),actions(btn('Keep editing','button',close),btn('Switch kit','button primary',fn)))}
function showLibrary(){
  $('#library').classList.add('active');$('#studio').classList.remove('active');
  const local=make('div','kit-list');local.style.display='grid';local.style.gap='8px';
  openDialog('Kit library',choice('Midnight Dust','pads',()=>safeLoad(()=>{openGeneration++;silence();sounds=new Map([...sounds].filter(([k])=>k.startsWith('f')));banks=newBanks();bank=0;selection=12;kitName='Midnight Dust';kitType='Factory kit';expanded=-1;play=null;close();render()}),'Factory'),local,choice('Open kit file','folder',()=>$('#kitInput').click()));
  dbRequest('readonly',s=>s.getAllKeys()).then(names=>{if(!names.length)local.remove();else for(const name of names)local.append(choice(name,'stack',()=>safeLoad(guarded(async()=>{await unpack(await dbRequest('readonly',s=>s.get(name)))})),'Device'))}).catch(()=>{local.replaceChildren(make('p','hint','Device storage is unavailable. Open a kit file instead.'))});
}
$('#library').onclick=showLibrary;$('#studio').onclick=()=>{if(dlg.open)close()};
$('#kitInput').onchange=guarded(async e=>{const f=e.target.files[0];e.target.value='';if(!f)return;const data=JSON.parse(await f.text());safeLoad(guarded(()=>unpack(data)))});
document.querySelectorAll('[data-icon]').forEach(el=>el.innerHTML=icon(el.dataset.icon));
let resize=0;window.addEventListener('resize',()=>{clearTimeout(resize);resize=setTimeout(()=>{drawPads();drawWave()},90)});
const meterLevels=[0,0];let lastFrame=0;
const meterBars=document.querySelectorAll('.meter b'),head=$('#playhead');
function animate(t){if(t-lastFrame>=30){
  const pos=playTime(play),s=sound();head.style.display=pos!==null&&s&&pos<=current().end?'block':'none';
  if(pos!==null&&s)head.style.left=100*pos/s.duration+'%';
  meterBars.forEach((el,i)=>{
    const db=20*Math.log10(Math.max(.001,peak(i)));
    meterLevels[i]=Math.max(meterLevels[i]*.87,Math.min(1,Math.max(0,(db+54)/54)));
    el.style.width=meterLevels[i]*100+'%';
  });lastFrame=t}
  requestAnimationFrame(animate)}
render();requestAnimationFrame(animate);
