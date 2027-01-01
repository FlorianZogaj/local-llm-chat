'use strict';
const $ = id => document.getElementById(id);
const el = (tag,cls='',text='') => { const node=document.createElement(tag); if(cls)node.className=cls;node.textContent=text;return node; };
function icon(name) {
  const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
  const use=document.createElementNS(svg.namespaceURI,'use');
  use.setAttribute('href','#'+name); svg.append(use);return svg;
}
function button(label,symbol,handler,cls='icon',caption='') {
  const b=el('button',cls,caption);
  b.title=label;b.setAttribute('aria-label',label);
  b.prepend(icon(symbol));b.onclick=handler;return b;
}
const bridge=(op,data={})=>window.webkit.messageHandlers.local.postMessage({op,...data});
const uid=()=>crypto.randomUUID();
const blank=()=>({id:uid(),messages:[],draft:''});
let state={chats:[],thinking:false,model:''}, models=[], thread=blank(), generating=null, removing=null, timer;
const text=$('input'), area=$('messages'), container=$('scroll');
function notify(s){clearTimeout(timer);$('toast').textContent=s;$('toast').hidden=false;timer=setTimeout(()=>$('toast').hidden=true,3000)}
function save(){
  const records=state.chats.map(({id,messages})=>({id,messages}));
  bridge('save',{state:{chats:records,thinking:state.thinking,model:state.model}});
}
function online(v) {
  $('status').textContent=v?'On this Mac':'Disconnected';
  $('status').className=v?'online':'error';
}
// The app supplies the list of models; budget is how many characters of conversation a model can take.
const current=()=>models.find(m=>m.id===state.model)||models[0]||{id:'',label:'Qwen',badge:'',note:'',budget:29000};
function showModel(){
  const chosen=current();
  $('modelName').textContent=chosen.label;$('modelBadge').textContent=chosen.badge;
  const list=$('models');list.replaceChildren();
  for(const m of models){
    const option=el('button','option'+(m.id===chosen.id?' selected':''));
    option.setAttribute('role','menuitemradio');option.setAttribute('aria-checked',String(m.id===chosen.id));
    const name=el('span','title',m.label);name.append(el('span','badge',m.badge));
    option.append(icon('check'),name,el('span','note',m.note));
    option.onclick=()=>{modelMenu(false);chooseModel(m.id)};
    list.append(option);
  }
}
function modelMenu(open=$('models').hidden){
  $('models').hidden=!open;$('model').setAttribute('aria-expanded',String(open));
}
function chooseModel(id){
  if(id===state.model||!models.some(m=>m.id===id))return;
  if(generating)stop();
  state.model=id;save();showModel();warn();
  $('status').textContent='Loading '+current().label+'…';$('status').className='';
  bridge('select',{model:id});text.focus();
}
function warn(s=''){
  $('warn').hidden=!s;$('warn').querySelector('span').textContent=s;
  $('retry').textContent=thread.messages.at(-1)?.role==='user'?'Retry':'Reconnect';
}
function thinking(value){
  state.thinking=value;
  $('thinking').setAttribute('aria-checked',String(value));$('mode').textContent=value?'on':'off';
}
function switchThinking() {
  thinking(!state.thinking);save();text.focus();
  if(generating)notify('Change applies to your next message.');
}
function sizeInput(){
  text.style.height='auto';text.style.height=text.scrollHeight+'px';
  $('submit').disabled=!generating&&!text.value.trim();
}
function sendState(){
  const b=$('submit');b.replaceChildren(icon(generating?'stop':'send'));
  b.title=generating?'Stop (Esc)':'Send (Return)';b.setAttribute('aria-label',b.title);sizeInput();
}
function clipboard(content,btn,withText=false){
  bridge('copy',{text:content});
  btn.replaceChildren(icon('check'),withText?'Copied':'');
  setTimeout(()=>btn.replaceChildren(icon('copy'),withText?'Copy code':''),1400);
}
function inline(node,line) {
  const pattern=/(\x60[^\x60\n]+\x60|\*\*[^*\n]+\*\*|__[^_\n]+__|\*[^*\n]+\*)/g;
  for (const part of line.split(pattern)) {
    if(part.length>2&&part.startsWith('\x60')&&part.endsWith('\x60')) node.append(el('code','',part.slice(1,-1)));
    else if((part.startsWith('**')&&part.endsWith('**'))||(part.startsWith('__')&&part.endsWith('__')))node.append(el('strong','',part.slice(2,-2)));
    else if(part.length>2&&part.startsWith('*')&&part.endsWith('*'))node.append(el('em','',part.slice(1,-1)));
    else node.append(document.createTextNode(part));
  }
}
function format(node,raw){
  const out=document.createDocumentFragment();
  const lines=raw.trim().split('\n');
  let para=[],list=null;
  function flush(){
    if(para.length){const p=el('p');inline(p,para.join('\n'));out.append(p);para=[]}
  }
  for(let i=0;i<lines.length;i++){
    const line=lines[i], match=line.match(/^\s*(\x60{3,}|~{3,})\s*([^\s]*)/);
    if(match){
      flush();list=null;
      const code=[];
      while(++i<lines.length && !lines[i].trimStart().startsWith(match[1]))code.push(lines[i]);
      const content=code.join('\n');
      const wrap=el('div','snippet'),bar=el('div','',match[2]||'Code');
      const cp=button('Copy code','copy',()=>clipboard(content,cp,true),'','Copy code');
      bar.append(cp);wrap.append(bar,el('pre','',content));out.append(wrap);continue;
    }
    const item=line.match(/^\s*(\d+\.|[-+*])\s+(.+)/);
    if(item){
      flush();
      const tag=/^\d/.test(item[1])?'ol':'ul';
      if(!list||list.localName!==tag){list=el(tag);if(tag==='ol')list.start=parseInt(item[1]);out.append(list)}
      const li=el('li');inline(li,item[2]);list.append(li);continue;
    }
    list=null;
    if(!line.trim()){flush();continue}
    const h=line.match(/^(#{1,6}|>)\s+(.+)/);
    if(h){flush();const heading=el(h[1]==='>'?'blockquote':'h'+Math.min(4,h[1].length+1));inline(heading,h[2]);out.append(heading);continue}
    para.push(line);
  }
  flush();node.replaceChildren(out);
}
function row(message, pending=false, last=false){
  if(message.role==='user'){area.append(el('div','user',message.content));return}
  const wrap=el('div','answer'),body=el('div','body'),content=el('div','text');
  wrap.append(icon('logo'),body);body.append(content);
  if(pending){
    content.append(el('div','progress',generating.think?'Thinking…':'Working…'));
    generating.view=content;
  } else {
    format(content,message.content);
    const buttons=el('div','actions'),copy=button('Copy answer','copy',()=>clipboard(message.content,copy));
    buttons.append(copy);
    if(last)buttons.append(button('Regenerate answer','refresh',regenerate));
    if(message.stopped)buttons.append(el('span','','Stopped'));
    body.append(buttons);
  }
  area.append(wrap);
}
function bottom(){container.scrollTop=container.scrollHeight}
function render(keep=false){
  const pos=container.scrollTop,follow=container.scrollHeight-pos-container.clientHeight<100;
  $('main').classList.toggle('start',thread.messages.length===0);
  area.replaceChildren();
  thread.messages.forEach((m,i)=>row(m,false,!generating&&i===thread.messages.length-1));
  if(generating)row({role:'assistant'},true);
  listChats();sendState();
  if(keep&&!follow)container.scrollTop=pos;else bottom();
}
function title(t){return (t.messages[0]?.content||'New chat').trim().replace(/\s+/g,' ').slice(0,84)}
function listChats(){
  const nav=$('history');nav.replaceChildren();
  if(!state.chats.length)nav.append(el('p','','No chats yet'));
  for(const t of state.chats){
    const wrap=el('div','historyRow'+(t.id===thread.id?' selected':''));
    const name=el('button','name',title(t));name.title=title(t);
    name.onclick=()=>{if(t.id!==thread.id)openThread(t);if(innerWidth<740)panel(false)};
    const del=button('Delete chat','delete',()=>{removing=t;$('delTitle').textContent=title(t);$('confirm').showModal()});
    wrap.append(name,del);nav.append(wrap);
  }
}
function openThread(t){
  if(generating)stop();
  thread.draft=text.value;
  thread=t;text.value=t.draft||'';warn(t.messages.at(-1)?.role==='user'?'Your last message has no reply.':'');render();text.focus();
}
function newChat(){if(!$('confirm').open){openThread(blank());if(innerWidth<740)panel(false)}}
function panel(show=document.body.classList.contains('folded')){
  document.body.classList.toggle('folded',!show);
  sizeInput();
}
function send(){
  if(generating){stop();return}
  const content=text.value.trim();if(!content)return;
  if(content.length>current().budget){notify('Send a shorter message or split your code into parts.');return}
  thread.messages.push({role:'user',content});thread.draft='';text.value='';
  state.chats=[thread,...state.chats.filter(t=>t.id!==thread.id)];
  save();ask();
}
function ask(){
  warn();generating={id:uid(),think:state.thinking,text:''};
  render();text.focus();
  let budget=current().budget, messages=[];
  for(const m of thread.messages.slice().reverse()){
    if(m.content.length>budget)break;
    budget-=m.content.length;messages.unshift({role:m.role,content:m.content});
  }
  if(messages[0]?.role==='assistant')messages.shift();
  bridge('ask',{id:generating.id,thinking:generating.think,model:state.model,messages});
}
function regenerate(){
  if(generating)return;
  if(thread.messages.at(-1)?.role==='assistant')thread.messages.pop();
  if(thread.messages.at(-1)?.role==='user')ask();
}
function finish(stopped=false,error=''){
  if(!generating)return;
  const result=generating.text.trim();
  if(result)thread.messages.push({role:'assistant',content:result,stopped});
  generating=null;save();render(true);
  if(error)warn(error);
  else if(!result)warn(stopped?'Generation stopped.':'Qwen returned an empty reply. Try again with thinking off.');
}
function stop(){if(generating){bridge('cancel');finish(true)}}
window.receive=e=>{
  if(e.type==='load'){
    if(Array.isArray(e.state?.chats))state=e.state;
    if(Array.isArray(e.models))models=e.models;
    state.model=e.model||(models.some(m=>m.id===state.model)?state.model:models[0]?.id)||'';
    showModel();
    thinking(state.thinking===true);
    panel(innerWidth>=760);
    openThread(state.chats[0]||blank());return;
  }
  // Answers about a model that is no longer the chosen one arrive late and are ignored.
  if((e.type==='ready'||e.type==='unavailable')&&e.model&&e.model!==state.model)return;
  if(e.type==='ready'){online(true);if(!generating&&thread.messages.at(-1)?.role!=='user')warn();return}
  if(e.type==='unavailable'){online(false);warn(e.error);return}
  if(e.type==='saveError'){notify('Unable to save chat history on this Mac.');return}
  if(e.type==='new'){newChat();return}
  if(e.type==='panel'){panel();return}
  if(e.type==='toggle'){switchThinking();return}
  if(e.type==='model'){chooseModel(e.id);return}
  if(!generating||generating.id!==e.id)return;
  if(e.type==='part'){
    online(true);
    const follow=container.scrollHeight-container.scrollTop-container.clientHeight<100;
    generating.text+=e.content;
    format(generating.view,generating.text);
    if(follow)bottom();
  }
  if(e.type==='done'){online(true);finish()}
  if(e.type==='failed'){finish(true,e.error)}
};
$('retry').onclick=()=>{
  if(thread.messages.at(-1)?.role==='user')ask();
  else if(thread.messages.at(-1)?.role==='assistant')regenerate();
  else {warn();$('status').textContent='Connecting';bridge('reconnect')}
};
$('cancel').onclick=()=>$('confirm').close();
$('remove').onclick=()=>{
  $('confirm').close();
  if(removing===thread&&generating)stop();
  state.chats=state.chats.filter(t=>t!==removing);
  if(removing===thread)openThread(state.chats[0]||blank());else listChats();
  removing=null;save();
};
$('fresh').onclick=$('newMini').onclick=newChat;
$('model').onclick=()=>modelMenu();
document.addEventListener('click',e=>{if(!e.target.closest('.picker'))modelMenu(false)});
$('fold').onclick=()=>panel();
$('thinking').onclick=switchThinking;
$('submit').onclick=send;
text.oninput=sizeInput;
for (const b of document.querySelectorAll('[data-text]'))b.onclick=()=>{
  text.value=b.dataset.text+text.value;sizeInput();text.focus();text.setSelectionRange(text.value.length,text.value.length);
};
text.onkeydown=e=>{
  if(e.key==='Enter'&&!e.shiftKey&&!e.isComposing){
    e.preventDefault();if(!generating)send();
  }
};
window.addEventListener('keydown',e=>{
  if(e.key!=='Escape'||$('confirm').open)return;
  if(!$('models').hidden)modelMenu(false);else stop();
});
window.addEventListener('resize',sizeInput);
bridge('ready');
