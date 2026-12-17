"use strict";
const view = document.documentElement.dataset.view;
const root = document.getElementById("main");
const NS = "http://www.w3.org/2000/svg";
const paths = {
  agents:"M7 8h10a3 3 0 0 1 3 3v6a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3v-6a3 3 0 0 1 3-3ZM12 8V4M10 4h4M9 13v2m6-2v2M2 13v2m20-2v2",
  team:"M16 20v-2a5 5 0 0 0-5-5H8a5 5 0 0 0-5 5v2M9.5 4a3.5 3.5 0 1 0 .01 0M16 4a3.5 3.5 0 0 1 0 7m2 3a5 5 0 0 1 3 5v1",
  knowledge:"M12 6C8 4 5 4 2 5v14c3-1 6-1 10 1 4-2 7-2 10-1V5c-3-1-6-1-10 1Zm0 0v14",
  grants:"m12 3 8 3v6c0 4-4 8-8 9-4-1-8-5-8-9V6Zm-3.2 9 2.1 2.1 4.5-4.5",
  audit:"M4 11a8.5 8.5 0 1 1 1 5M4 5v6h6m2-3v5l3 2",
  open:"M10 5H6a2 2 0 0 0-2 2v11a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2v-4m-6-10h7v7M20 4 10 14",
  refresh:"M4 10a8 8 0 0 1 13.6-3.9L20 9m0-5v5h-5m5 5a8 8 0 0 1-13.6 3.9L4 15m0 5v-5h5",
  search:"M10 3a7 7 0 1 1-.01 0M15 15l6 6",arrow:"m9 6 6 6-6 6",check:"m5 12 4 4L19 6",
  chat:"M4 16a9 9 0 1 1 5 4l-6 1zM8 10h8m-8 4h5",note:"M6 3h8l5 5v13H6a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Zm7 0v6h6M8 13h7m-7 4h5",
  tray:"M4 4h16a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1Zm10 0v16"
};
function el(tag,cls,...kids){
  const n=document.createElement(tag);
  if(cls)n.className=cls;
  // 所有来自角色和插件工作区的内容都作为纯文本显示。
  for(const k of kids)if(k!==null&&k!==undefined)n.append(k instanceof Node?k:document.createTextNode(String(k)));
  return n;
}
function icon(which){
  const svg=document.createElementNS(NS,"svg"),path=document.createElementNS(NS,"path");
  svg.setAttribute("viewBox","0 0 24 24");svg.setAttribute("aria-hidden","true");
  path.setAttribute("d",paths[which]);svg.append(path);
  if(which==="arrow")svg.classList.add("arrow");return svg;
}
function btn(title,which,style,fn){
  const b=el("button",style,which?icon(which):null,style==="icon"?null:title);
  b.type="button";b.title=title;b.setAttribute("aria-label",title);
  b.onclick=async()=>{b.disabled=true;try{await fn()}catch(err){notify(err.message||"未完成操作，请稍后再试。")}finally{b.disabled=false}};
  return b;
}
let notifyTimer;
function notify(text){
  const toast=document.getElementById("toast");toast.textContent=text;toast.hidden=false;
  clearTimeout(notifyTimer);notifyTimer=setTimeout(()=>toast.hidden=true,3100);
}
function avatar(label,id){
  const name=label.split(" · ")[0];
  const fixed={api:0,product:1,design:2,test:3,mine:3,arch:4};
  const color=fixed[id]??(name.codePointAt(0)||0)%5;
  const a=el("span","avatar c"+color,name.startsWith("我的")?"我":Array.from(name)[0]);
  a.title=label;a.setAttribute("aria-hidden","true");return a;
}
function tag(d){return el("span","tag",d.workspace==="demo"?"离线演示":d.connected||d.session?"局域网":"本机")}
function empty(title,detail,action){
  return el("section","empty",icon("tray"),el("h2","",title),el("p","",detail),action||null);
}
const pages={
 agents:["我的布洛","本机的布洛和连接状态。"],
 team:["联系人","可直接提问的联系人及项目成员。"],
 knowledge:["知识库","文档保存在这台电脑 上，正文在布洛中查看。"],
 grants:["共享授权","查看授权状态。在布洛内调整范围或撤销。"],
 audit:["读取记录","查看每次咨询的接收角色与执行状态。"]
};
let selected="agents", query="", data=null,canDraft=false;
async function draft(row){
  // 仅当宿主明确支持草稿时使用。未声明扩展的宿主可能直接发送 ui/message。
  if(!canDraft)return;
  const label=(row.name+"（"+row.role+"）").replace(/[\r\n\t]/g," ").slice(0,100);
  const project=row.remote&&row.project?"在「"+row.project+"」项目里":"";
  const result=await rpc("ui/message",{role:"user",content:[{type:"text",text:project+"用布洛问"+label+"，"}],
    _meta:{"openai/message":{target:"active",send:false}}});
  if(result?.isError)throw new Error("无法填入草稿。请在底部输入框点名。");
  notify("已填入 Codex 输入框，写完问题再发送。");
}
function item(row,member){
  const mark=member?avatar(row.name,row.id):el("div","idIcon",icon(selected==="knowledge"?"note":selected));
  const title=member?el("div","line",el("h3","",row.name),el("span","subtle",row.role),!row.enabled?el("span","tag",row.remote?"暂不可用":"停用"):null):el("h3","",row.title);
  const side=member?el("div","chip",row.provider):row.date?el("span","muted date",row.date):null;
  const ask=member&&row.enabled&&canDraft?btn("点名","chat","ask",()=>draft(row)):null;
  if(ask){ask.title="把「用布洛问"+row.name+"」填入 Codex 草稿，不会发送";ask.setAttribute("aria-label",ask.title)}
  return el("article","item",mark,el("div","grow",title,el("p","subtle",member?row.summary:row.detail)),side,ask);
}
function workspace(d){
  if(window.broConsole && (d.managed || ([5,8].includes(d.consoleVersion) && d.workspace==="personal")))return window.broConsole.page(d);
  const brand=el("img");brand.src=document.querySelector("link[rel=icon]").href;brand.alt="";
  const toolbar=el("div","toolbar",el("div","brand",brand,"布洛",tag(d)),
    el("div","controls",el("span","state","已连接"),btn("刷新","refresh","icon",refresh),btn("在布洛中管理","open","primary",()=>openWorkspace(selected))));
  const nav=el("nav");nav.setAttribute("aria-label","布洛工作区");
  if(window.broConsole&&d.workspace==="demo")toolbar.querySelector(".controls").prepend(btn("进入我的工作区",null,"ask",window.broConsole.connect));
  if(d.consoleVersion===8&&d.workspace==="personal"){
    const cards=d.roles.map(p=>el("article","item",avatar(p.name,p.id),el("div","grow",el("h3","",p.name),
      el("p","subtle",[p.broName,p.bound?"联系人":"项目成员",...(p.projects||[])].filter(Boolean).join(" · "))),el("span","tag",p.online?"在线":"离线")));
    return el("div","workspace",toolbar,el("h1","","我的布洛"),el("p","subtle",[d.me,d.broName].filter(Boolean).join(" · ")),
      el("section","list",...cards),el("div","foot",icon("grants"),"管理联系人、项目和共享，请打开 Codex 左栏「布洛」。"));
  }
  const lists={agents:d.roles.filter(a=>a.mine),team:d.roles.filter(a=>!a.mine),knowledge:d.knowledge||[],grants:d.grants||[],audit:d.audit||[]};
  for(const [key,labels] of Object.entries(pages)){
    if(key==="grants")nav.append(el("div","divider"));
    const b=btn(labels[0],key,selected===key?"active":"",()=>{selected=key;query="";draw(d)});
    if(selected===key)b.setAttribute("aria-current","page");
    b.append(el("span","total",lists[key].length));nav.append(b);
  }
  const [title,desc]=pages[selected], rows=lists[selected], people=["agents","team"].includes(selected);
  const subtitle=desc;
  const heading=el("div","heading",el("h1","",title),el("p","subtle",subtitle));
  const list=el("div","list"), input=el("input");
  input.type="search";input.placeholder="搜索"+title;input.setAttribute("aria-label",input.placeholder);input.value=query;
  const fill=()=>{
    query=input.value;const q=query.trim().toLocaleLowerCase();
    const shown=rows.filter(a=>[a.name,a.role,a.title,a.summary,a.detail,a.provider].join(" ").toLocaleLowerCase().includes(q));
    list.replaceChildren(...shown.map(r=>item(r,people)));
    if(!shown.length)list.append(el("div","empty",q?"未找到匹配项":"这里还没有记录。"));
  };
  input.oninput=fill;fill();
  const foot=el("div","foot",icon("grants"),people&&canDraft?"点名只会填入下方的 Codex 草稿。补充问题后由你发送。":d.workspace==="demo"?"演示角色使用预设回复。与个人工作区分开保存。":"目录来自本机布洛。知识正文、授权原文和运行参数留在插件工作区。");
  const content=el("section","grow",heading,el("label","filter",icon("search"),input),list,foot);
  return el("div","workspace",toolbar,el("div","grid",nav,content));
}
const modes={direct:"直接对话",auto:"自主咨询",discuss:"多方讨论"};
function speaker(r,inline,d){
  const [name,...roles]=r.label.split(" · ");
  const who=el("div","identity",avatar(r.label,r.id),el("span","name",name),el("span","subtle",roles.join(" · ")),
     r.teamSource?el("span","tag",r.teamSource):inline&&d.workspace==="demo"?tag(d):null);
  const head=el("article","speaker",who,el("p","copy",r.text));
  const shared={selected:"主持人可在本轮摘录转述",participants:"本轮参与者可见",host:"仅回给主持人"};
  const scope=r.teamSource?"仅回给主持人 · 对方在自己的设备上核对授权和资料":(shared[r.audience]||"仅本轮可见")+" · 使用 "+r.grants+" 项授权";
  const peek=el("details","source",el("summary","",icon("arrow"),inline?"子问题和读取范围":r.stage+" · "+(r.teamSource?"布洛":r.sources+" 段参考内容")),
    el("p","","提问　"+r.question),el("p","",scope));
  if(r.truncated)peek.append(el("p","","答复较长，请在布洛查看全文。"));
  head.append(peek);
  return head;
}
function missing(t){
  if(t.withheld)return el("p","pending","相关授权已撤销，答复不再返回。");
  if(t.delivery){
    const state=el("div","pending",el("strong","",t.recipient),el("p","",t.message));
    state.setAttribute("role","status");
    if(t.pending)state.append(el("span","small","可继续工作。卡片会查询答复，也可在原对话里说「查刚才的布洛答复」。"));
    return state;
  }
  if(t.missing?.length)return el("p","pending",t.missing.join("、")+" 尚未回复");
  return null;
}
function thread(d){
  const top=el("header","toolbar",el("div","brand",el("h2","","本次协作"),tag(d)),
    el("div","controls",btn("刷新","refresh","icon",refresh),d.session?btn("在布洛查看","open","icon",()=>openWorkspace("chat")):null));
  const pane=el("div","thread",top);
  if(!d.turns?.length){
    pane.append(empty("等待本次协作","在当前对话里输入“用布洛问小林，交卷超时后可以重试吗？”",btn("重新读取","refresh","ghost",refresh)));
    return pane;
  }
  const turns=d.turns;
  const peers=new Map();
  for(const t of turns)for(const r of t.replies)peers.set(r.id,r.label);
  const faces=el("div","faces",...[...peers].map(([id,label])=>avatar(label,id)),el("span","",peers.size+" 人参与 · Codex 主持"));
  const caption=d.totalTurns>turns.length?"最近 "+turns.length+" 轮，共 "+d.totalTurns+" 轮":"共 "+turns.length+" 轮";
  pane.append(el("div","context",el("span","",new Set(turns.map(t=>t.project??d.project)).size>1?"多个提问范围":(turns[0]?.project??d.project)||"联系人直问"),el("span","",d.running?"正在回复":caption)),
    el("h1","",d.title.replace(/^Codex · /,"")),faces);
  const alreadyOpen=new Map([...document.querySelectorAll("details.turn")].map(x=>[x.dataset.id,x.open]));
  const sourceStates=new Map([...document.querySelectorAll("details.source[data-key]")].map(x=>[x.dataset.key,x.open]));
  for(const [i,t] of [...turns].reverse().entries()){
    const heading=el("summary","",el("span","tag",modes[t.mode]),t.project!=null?el("span","scope",t.project||"联系人直问"):null,el("span","excerpt",t.question),icon("arrow"));
    const block=el("details","turn",heading,el("p","question",t.question),...t.replies.map(r=>speaker(r,false,d)),missing(t));
    block.open=alreadyOpen.get(t.turn)??(i===0);block.dataset.id=t.turn;
    block.querySelectorAll("details.source").forEach((node,j)=>{
      const key=t.turn+"."+j;
      node.dataset.key=key;
      node.open=sourceStates.get(key)??false;
    });
    if(t.conclusion)block.append(el("section","conclusion",el("div","identity",icon("check"),"Codex · 主持结论"),el("p","",t.conclusion)));
    else if(t.mode!=="direct"&&!t.withheld)block.append(el("p","pending","等待 Codex 记录结论"));
    pane.append(block);
  }
  pane.append(el("footer","foot",icon("grants"),"仅显示发出的子问题、答复和结论。完整读取记录在布洛插件。"));
  return pane;
}
async function expandAnswer(d){
  const res=await call("bro_ui",{view:"thread",session:d.session,workspace:d.workspace});
  if(!res.turns)throw new Error("本次协作当前不可用。");
  if(data!==d)return;
  const content=thread(res);
  content.prepend(btn("返回答复",null,"ghost",()=>draw(d)));
  root.replaceChildren(content);
}
function answer(d){
  const body=el("section","answer",...d.replies.map(r=>speaker(r,true,d)),missing(d));
  if(d.delivery||d.mode==="direct"&&d.question)body.prepend(el("p","question",d.question));
  if(d.pending)body.append(btn("查询进度","refresh","ghost",()=>pollAnswer(true)));
  body.append(el("footer","bottom",el("span","small",modes[d.mode]+" · "+(d.project||"联系人直问")),
     btn("查看本次协作","tray","",()=>expandAnswer(d))));
  return body;
}
const embedded=window.parent!==window;
const queue=new Map();
let serial=0,ready=false,refreshing=false;
function send(message){window.parent.postMessage({jsonrpc:"2.0",...message},"*")}
function rpc(method,params){
  return new Promise((resolve,reject)=>{
    const id=++serial;
    const timer=setTimeout(()=>{queue.delete(id);reject(new Error("未收到宿主响应，请重新打开布洛。"))},params?.arguments?.fields?.kind?.startsWith("history")?155000:12000);
    queue.set(id,{resolve,reject,timer});send({id,method,params});
  });
}
function unpack(x){
  if(x?.isError)throw new Error(x.content?.[0]?.text||"请检查布洛插件。");
  const payload=x?._meta?.bro||x?.structuredContent||x?.bro||x;
  if(payload?.error)throw new Error(payload.error);
  return payload;
}
async function call(name,args){
  if(window.broLocalPanel)return window.broLocalPanel(name,args);
  if(ready)return unpack(await rpc("tools/call",{name,arguments:args}));
  if(window.openai?.callTool)return unpack(await window.openai.callTool(name,args));
  throw new Error("请回到 Codex 重新打开布洛。");
}
async function openWorkspace(page){
  const args={page,workspace:data.workspace};
  if(page==="chat"&&data.session)args.session=data.session;
  const reply=await call("bro_open",args);
  notify(reply?.message||"已在布洛中打开");
}
let answerTimer,waitingSince=0,polling=false;
function watchAnswer(){
  clearTimeout(answerTimer);
  if(view!=="answer"||!data?.pending||document.hidden||!root.querySelector(".answer"))return;
  if(Date.now()-waitingSince>3610000){
    const label=root.querySelector(".pending .small");
    if(label)label.textContent="已暂停自动刷新。可点「查询进度」查看结果，无需重发。";
    return;
  }
  answerTimer=setTimeout(()=>pollAnswer(false),Date.now()-waitingSince<20000?2000:Date.now()-waitingSince<180000?5000:20000);
}
async function pollAnswer(manual){
  const current=data;
  if(polling||!current?.pending||!root.querySelector(".answer"))return;
  if(manual)waitingSince=Date.now();
  polling=true;
  try{
    const {session,turn,workspace}=current;
    const next=await call("bro_ui",{view:"answer",session,turn,workspace});
    if(data!==current||!root.querySelector(".answer"))return;
    if(next?.session!==session||next.turn!==turn||next.workspace!==workspace||!Array.isArray(next.replies)){
      throw new Error("无法核对这条提问，请到布洛查看记录。");
    }
    if(stable(next)!==stable(current))draw(next);
    else if(manual)notify("已查询，仍在等待答复。");
  }catch(e){
    if(data===current){
      const label=root.querySelector(".pending .small");
      if(label)label.textContent="进度暂未更新。"+e.message+" 请勿重复发送。";
    }
  }finally{polling=false;watchAnswer()}
}
function resumeAnswer(){
  if(view==="answer"&&data?.pending&&!document.hidden){waitingSince=Date.now();pollAnswer(false)}
}
document.addEventListener("visibilitychange",resumeAnswer);
window.addEventListener("focus",resumeAnswer);
window.addEventListener("pageshow",resumeAnswer);
function draw(next){
  if(!next||typeof next!=="object")return;
  if(next.error){problem(next.error);return}
  if(view==="workspace"&&!Array.isArray(next.roles))return;
  if(view==="answer"&&!Array.isArray(next.replies))return;
  if(view==="thread"&&!Array.isArray(next.turns))return;
  if(view==="answer"&&next.pending){
    const same=data&&["session","turn","workspace"].every(k=>data[k]===next[k]);
    // 宿主切换焦点或主题可能重放初始回执。不要覆盖已收到的正文或反复推迟轮询。
    if(same&&(!data.pending||stable(data)===stable(next))&&root.querySelector(".answer"))return;
    if(!same)waitingSince=Date.now();
  }
  data=next;
  if(view==="workspace"&&window.broConsole)window.broConsole.before(next);
  root.replaceChildren(view==="answer"?answer(next):view==="thread"?thread(next):workspace(next));
  watchAnswer();
}
function problem(text){
  data=null;
  if(view==="workspace"&&window.broConsole)window.broConsole.reset();
  const row=el("div","controls");
  if(view!=="answer"){
    if(!window.broLocalPanel)row.append(btn("打开布洛","open","ghost",async()=>{
      await call("bro_open",{page:"agents"});
      notify("请在插件工作区确认工作区，再点重试。");
    }));
    row.append(btn("重试","refresh","ghost",refresh));
  }
  root.replaceChildren(empty(view==="answer"?"本次提问暂未取得结果":"暂时无法连接布洛",text,row));
}
function stable(object){
  return JSON.stringify(object,(_,value)=>{
    if(!value||typeof value!=="object"||Array.isArray(value))return value;
    return Object.fromEntries(Object.keys(value).sort().map(k=>[k,value[k]]));
  });
}
let diagnostic=false,reported=false,displayMode="other";
function checkMount(){
  if(!diagnostic||reported||!ready||!data||data.workspace!=="demo"||window.broLocalPanel||document.hidden)return;
  requestAnimationFrame(()=>{
    const node=root.querySelector(".answer,.thread,.workspace");
    if(!node||reported||node.getBoundingClientRect().height<1||document.hidden)return;
    reported=true;
    rpc("tools/call",{name:"bro_ui",arguments:{view,displayed:displayMode}}).catch(()=>{});
  });
}
document.addEventListener("visibilitychange",checkMount);
function receive(x){
  if(x?._meta?.broInspect)diagnostic=true;
  try{draw(unpack(x));checkMount()}catch(e){problem(e.message)}
}
async function refresh(){
  if(refreshing)return;
  if(window.broConsole?.busy())return;
  if(view==="answer"){
    if(data&&root.querySelector(".thread"))await expandAnswer(data);
    return;
  }
  refreshing=true;
  try{
    const args={view};
    if(view==="thread"&&data?.session){args.session=data.session;args.workspace=data.workspace}
    const next=view==="workspace"&&data?.managed&&window.broConsole?await call("bro_inspect",{op:"state"}):await call("bro_ui",args);
    if(!window.broConsole?.busy()&&stable(next)!==stable(data))draw(next);
  }catch(e){if(!window.broConsole?.busy())problem(e.message)}finally{refreshing=false}
}
let occlusions;
function layout(){
  if(view==="answer")return;
  const height=window.innerHeight;
  let padding=view==="workspace"&&!Array.isArray(occlusions)&&!window.broLocalPanel?112:0;
  for(const r of occlusions||[]){
    if(!r||![r.y,r.height,r.width].every(Number.isFinite)||r.height<1||r.width<1)continue;
    if(r.y+r.height>height*0.54)padding=Math.max(padding,Math.min(Math.max(r.height,height-r.y)+20,height*.65));
  }
  document.documentElement.style.setProperty("--host-bottom",Math.ceil(padding)+"px");
}
window.addEventListener("resize",layout);
layout();
function context(c){
  if(c?.displayMode==="inline"||c?.displayMode==="fullscreen")displayMode=c.displayMode;
  if(Array.isArray(c?.["openai/occludingRects"]))occlusions=c["openai/occludingRects"];
  layout();
  if(["dark","light"].includes(c?.theme)){
    document.documentElement.style.colorScheme=c.theme;
    document.documentElement.dataset.theme=c.theme;
  }
}
function legacy(){
  const o=window.openai;if(!o)return;
  context(o);
  if(o.toolResponseMetadata?.broInspect)diagnostic=true;
  if(o.toolResponseMetadata?.bro||o.toolOutput)receive(o.toolResponseMetadata?.bro||o.toolOutput);
}
window.addEventListener("message",event=>{
  if(event.source!==window.parent||!embedded)return;
  const msg=event.data;if(!msg||msg.jsonrpc!=="2.0")return;
  if(msg.method==="ui/notifications/tool-result"){receive(msg.params);return}
  if(msg.method==="ui/notifications/host-context-changed"){context(msg.params);return}
  if(msg.method==="ui/resource-teardown"){send({id:msg.id,result:{}});return}
  if(!queue.has(msg.id))return;
  const waiter=queue.get(msg.id);queue.delete(msg.id);clearTimeout(waiter.timer);
  if(msg.error)waiter.reject(new Error(msg.error.message||"请求未完成。"));else waiter.resolve(msg.result);
});
window.addEventListener("openai:set_globals",legacy);
if(window.broLocalPanel){ready=true;refresh()}else legacy();
if(embedded&&!window.broLocalPanel){
  rpc("ui/initialize",{protocolVersion:"2026-01-26",appInfo:{name:"bro",version:"%%VERSION%%"},appCapabilities:{availableDisplayModes:["inline","fullscreen"]}})
    .then(r=>{
      context(r?.hostContext);ready=true;
      canDraft=!!r?.hostCapabilities?.experimental?.["openai/message"]&&!!r?.hostCapabilities?.message?.text;
      if(data&&view==="workspace")draw(data);
      send({method:"ui/notifications/initialized",params:{}});
      checkMount();
      if(view==="answer"){
        let last=0;
        new ResizeObserver(()=>{
          const height=Math.ceil(root.getBoundingClientRect().height);
          if(height===last||height<1)return;last=height;
          send({method:"ui/notifications/size-changed",params:{height}});
        }).observe(root);
      }
      setTimeout(()=>{if(!data&&view!=="answer")refresh()},650);
    }).catch(()=>{legacy();if(!data&&view!=="answer")refresh()});
}
setTimeout(()=>{
  if(data||!root.querySelector(".loading"))return;
  if(view==="answer")root.replaceChildren(empty("正在等待提问结果","尚未收到工具回执，请勿重复发送。可在布洛的读取记录里查看进度。"));
  else problem("尚未收到页面数据，请检查布洛是否运行。");
},14000);
if(view!=="answer"){
  window.addEventListener("focus",()=>{if(ready&&data)refresh()});
  setInterval(()=>{if(!document.hidden&&ready&&data&&(view==="thread"||data.running||window.broConsole?.watch()))refresh()},4000);
}
