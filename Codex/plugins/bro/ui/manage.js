"use strict";
// 只嵌入 Codex 左栏的管理页。会话卡片和浏览器备用分栏不含写操作。
window.broConsole=(()=>{
  Object.assign(paths,{
    projects:"M3 7a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Zm0 3h18",
    settings:"M4 6h4m4 0h8M4 12h9m4 0h3M4 18h3m4 0h9M8 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0m5 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0M7 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0",
    plus:"M12 5v14M5 12h14",close:"M6 6l12 12M6 18 18 6",copy:"M8 8h12v13H8zM4 16V3h12",
    inbox:"M3 14 6 5h12l3 9v5H3zM3 14h5l1 2h6l1-2h5",
    edit:"M14 5l5 5M4 20l5-1L21 7l-4-4L5 15z",back:"m15 5-7 7 7 7"
  });
  const labels={agents:"我的布洛",team:"联系人",projects:"我的项目",knowledge:"知识库",grants:"共享授权",audit:"读取记录",settings:"设置"};
  let pageKey="team",filter="",group="all",project="",dialog=null,saving=false,connecting=false,activeContext="",timer,sequence=0;
  const text=(s,c="subtle")=>el("p",c,s);
  const muted=s=>text(s,"muted");
  const row=(...xs)=>el("div","row",...xs);
  const stack=(...xs)=>el("div","stack",...xs);
  const spread=(...xs)=>el("div","spread",...xs);
  const lead=(t,s)=>el("div","grow",el("h3","",t),s?text(s):null);
  const badge=(s,cls="")=>el("span","status "+cls,s);
  const action=(title,fn,which=null,style="ghost")=>btn(title,which,style,fn);
  const strong=(title,fn,which=null)=>action(title,fn,which,"primary");
  const danger=(title,fn)=>action(title,fn,null,"danger");
  const asDate=t=>t?new Date(t*1000).toLocaleString("zh-CN",{month:"numeric",day:"numeric",hour:"2-digit",minute:"2-digit"}):"";
  const current=name=>data?.projects?.find(p=>p.name===name);
  const scopeOf=p=>({project:p.name,revision:p.revision});
  const pickProject=()=>project||data.projects[0]?.name||"";
  const field=(label,input,help)=>el("label","field",el("span","",label),input,help?muted(help):null);
  const entry=(placeholder="",value="",max=128)=>{
    const n=el("input","editor");n.type="text";n.placeholder=placeholder;n.value=value;n.maxLength=max;n.autocomplete="off";return n;
  };
  function area(placeholder,value="",rows=5,max=2000){
    const n=el("textarea","editor");n.placeholder=placeholder;n.rows=rows;n.maxLength=max;n.value=value;return n;
  }
  function select(rows,initial){
    const n=el("select","editor");
    for(const [key,t] of rows){const o=el("option","",t);o.value=key;n.append(o)}
    if(initial!=null&&rows.some(r=>r[0]===initial))n.value=initial;
    return n;
  }
  function check(label,value){
    const n=el("input");n.type="checkbox";n.checked=value;
    return [el("label","checkline",n,label),n];
  }
  function toggle(title,detail,on,fn){
    const b=action(title,()=>fn(!on),null,"switch");
    b.replaceChildren(el("i"));b.setAttribute("role","switch");b.setAttribute("aria-checked",String(on));
    return el("div","item",lead(title,detail),b);
  }
  function timeLeft(expiry){
    const diff=Math.max(0,Math.ceil(expiry-Date.now()/1000));
    return diff?Math.floor(diff/60)+" 分 "+String(diff%60).padStart(2,"0")+" 秒":"已过期";
  }
  function close(){
    clearInterval(editing);editing=null;
    clearInterval(timer);timer=null;
    if(dialog){const prev=dialog;dialog=null;prev.close();prev.remove()}
  }
  let editing=null;
  function keepEditing(){
    if(!dialog||!activeContext)return;
    call("bro_manage",{op:"update",workspace:"personal",context:activeContext,fields:{kind:"editing"}}).catch(()=>{});
  }
  function modal(title,body,buttons=[],cancel="取消"){
    close();
    const error=el("div","form-error");error.hidden=true;error.setAttribute("role","alert");
    const d=el("dialog","sheet");
    d.setAttribute("aria-label",title);
    const head=el("header","spread",el("h2","",title),action("关闭",close,"close","icon"));
    const foot=el("footer","spread",error,row(...(cancel?[action(cancel,close,null,"plain")]:[]),...buttons));
    d.append(head,el("div","sheet-content stack",body),foot);
    d.addEventListener("cancel",e=>{e.preventDefault();if(!saving)close()});
    dialog=d;document.body.append(d);d.showModal();
    if(d.querySelector("input:not([readonly]),textarea:not([readonly]),select")){
      keepEditing();editing=setInterval(keepEditing,45000);
    }
    const focus=d.querySelector("input:not([type=checkbox]), textarea, select");
    if(focus)focus.focus({preventScroll:true});
    return d;
  }
  const confirmation=(title,summary,label,fn,risky=false)=>modal(title,text(summary),[risky?danger(label,fn):strong(label,fn)]);
  function error(msg){
    if(!dialog)return notify(msg);
    const n=dialog.querySelector(".form-error");n.textContent=msg;n.hidden=false;
  }
  function reset(){
    close();sequence++;activeContext="";pageKey="team";filter="";group="all";project="";connecting=false;
  }
  function before(d){
    if(activeContext&&activeContext!==d.context)reset();
    activeContext=d.context||"";
    if(project&&!d.projects?.some(p=>p.name===project))project="";
    if(d.profile&&!d.profile.ready&&!data?.profile?.ready&&pageKey==="team")pageKey="agents";
  }
  async function get(kind,id){
    const current=activeContext;
    const response=await call("bro_inspect",{op:"detail",context:current,workspace:"personal",fields:{kind,id:String(id)}});
    if(current!==activeContext)throw new Error("工作区已变化，请重新打开。");
    return response;
  }
  async function change(op,fields={},notice="",after){
    if(saving)return;
    saving=true;
    const n=++sequence;
    try{
      const values=Object.fromEntries(Object.entries(fields).map(([k,v])=>[k,String(v??"")]));
      const result=await call("bro_manage",{op,fields:values,workspace:"personal",context:activeContext});
      if(n!==sequence)return;
      close();draw(result);if(notice)notify(notice);
      if(after)await after(result);
    }catch(e){error(e.message||"未完成操作，请刷新后重试。")}
    finally{saving=false}
  }
  async function connect(){
    if(connecting)return;
    connecting=true;
    try{
      const r=await call("bro_manage",{op:"connect",workspace:data?.workspace||"personal"});
      if(!r.managed)notify("请在这台 Mac 的布洛窗口确认一次。");
      for(let i=0;i<60;i++){
        if(!connecting)return;
        const next=await call("bro_inspect",{op:"state"});
        if(next.managed){draw(next);return}
        if(!next.pending)break;
        await new Promise(resolve=>setTimeout(resolve,1200));
      }
    }finally{connecting=false}
    await refresh();
  }
  function choose(key,nextGroup="all",p=""){
    pageKey=key;filter="";group=nextGroup;project=p;draw(data);
    window.scrollTo({top:0});
    root.querySelector('nav [aria-current]')?.scrollIntoView({block:"nearest",inline:"nearest"});
  }
  function sharePlugin(){
    const line="请阅读 https://raw.githubusercontent.com/lsm1103/Bro/main/install.md ，识别我的操作系统，按对应步骤为当前应用安装或升级布洛，保留现有数据并验证安装结果。授权、绑定和邀请由我确认。";
    const box=area("",line,5);
    box.readOnly=true;
    const sheet=modal("分享布洛插件",stack(
      text("把这句话发给同事，让对方粘贴到 Codex、Claude Code 或 Antigravity 的对话里。"),
      field("安装说明",box,"只包含公开安装说明，不含你的身份、项目或邀请码。"),
      muted("安装后可以从「附近的人」添加并核对号码。找不到人时，私下发八位邀请码，对方输入后你点同意即可。")
    ),[strong("复制安装说明",async()=>{
      try{
        await navigator.clipboard.writeText(line);
        if(dialog===sheet){close();notify("已复制安装说明，可以发给同事了。")}
      }catch{
        if(dialog===sheet){box.focus();box.select();error("已选中安装说明，请按 ⌘C 复制。")}
      }
    },"copy")],"关闭");
  }
  function page(d){
    if(!d.managed){
      const block=empty(d.standalone?"启用这台电脑的布洛":"连接这台 Mac 上的布洛","添加联系人、加入项目和管理知识。个人资料默认不共享。",
        strong("连接我的工作区",connect,"open"));
      block.append(muted(d.standalone?"允许当前插件管理本机工作区，可随时关闭。":"只需在布洛客户端确认一次。随时可在设置里关闭。"),action("分享插件",sharePlugin,"copy"));
      return el("div","workspace console",block);
    }
    if(d.consoleVersion!==8||!d.profile)return empty("请更新布洛客户端","请打开布洛，更新到 0.8.1 或更新版本。",action("刷新",refresh,"refresh"));
    const t=d.profile, waiting=d.invitations.filter(i=>i.incoming).length;
    const counts={team:d.contacts.length,projects:d.projects.length,knowledge:d.knowledge.length,
                  grants:d.grants.filter(g=>g.active).length+d.personalFields.filter(f=>f.audience!=="none").length,audit:d.auditTotal};
    const brand=el("img");brand.src=document.querySelector("link[rel=icon]").href;brand.alt="";
    const header=el("div","toolbar",
      el("div","brand",brand,"布洛",t.name?el("span","team-label",t.name):null),
      row(t.ready?badge(!t.running?"未连接":t.paused?"已暂停回答":"局域网在线",t.running&&!t.paused?"on":""):badge("本机工作区"),
        d.waiting?strong(d.waiting+" 待回复",()=>choose("audit","pending"),"inbox"):null,
        action("分享插件",sharePlugin,"copy"),action("刷新",refresh,"refresh","icon"),d.standalone?null:action("打开布洛客户端",()=>openNative(pageKey==="settings"?"agents":pageKey),"open","icon")));
    const nav=el("nav");nav.setAttribute("aria-label","工作区导航");
    for(const [k,title] of Object.entries(labels)){
      if(k==="knowledge"||k==="settings")nav.append(el("div","divider"));
      const b=action(title,()=>choose(k),k,k===pageKey?"active":"");
      if(k===pageKey)b.setAttribute("aria-current","page");
      const pending=k==="audit"?d.waiting:k==="team"?d.requests.length:k==="projects"?waiting:0;
      if(pending)b.append(badge(pending,"on"));
      else if(k in counts)b.append(el("span","total",counts[k]));
      nav.append(b);
    }
    const compact=select(Object.entries(labels),pageKey);
    compact.classList.add("compact-nav");compact.setAttribute("aria-label","切换工作区页面");
    compact.onchange=()=>choose(compact.value);
    const main=el("section","grow pane");
    if(t.issue)main.append(el("div","warning",t.issue));
    if(!t.ready&&pageKey!=="agents")main.append(el("div","nudge",lead("还没有设置名字","保存后可以在局域网添加联系人。"),action("去设置",()=>choose("agents"))));
    if(d.requests.length&&pageKey!=="team")main.append(el("div","nudge",lead("有联系人申请","查看申请人和处理进度。"),action("查看",()=>choose("team"))));
    if(waiting&&pageKey!=="projects")main.append(el("div","nudge",lead("你收到了项目邀请","确认后才会加入项目。"),action("查看",()=>choose("projects"))));
    const fns={team:contactsPage,projects:projectPage,agents:profilePage,knowledge:notePage,grants:grantPage,audit:auditPage,settings:settingsPage};
    fns[pageKey](main);
    return el("div","workspace console",header,compact,el("div","grid",nav,main));
  }
  function heading(n,description,...buttons){
    n.append(el("div","heading spread",el("div","grow",el("h1","",labels[pageKey]),text(description)),row(...buttons)));
  }
  function listing(n,items,drawItem,description,options={}){
    const input=entry("搜索"+labels[pageKey],filter);input.type="search";input.setAttribute("aria-label",input.placeholder);
    const holder=el("div","list");
    const bar=el("div","list-head",el("label","filter",icon("search"),input));
    if(options.projects){
      const picker=select([["","全部项目"],...data.projects.map(p=>[p.name,p.name])],project);
      picker.setAttribute("aria-label","项目筛选");picker.onchange=()=>{project=picker.value;render()};bar.append(picker);
    }
    function render(){
      const q=filter.trim().toLocaleLowerCase();
      const visible=items.filter(x=> (!options.projects||!project||x.project===project) &&
        (!q||[x.title,x.role,x.name,x.broName,x.person,x.question,x.recipient,x.trigger,x.summary,x.project,x.source,x.method,x.status,
          ...(x.roles||[]).map(r=>r.role+" "+r.summary)].join(" ").toLocaleLowerCase().includes(q)));
      holder.replaceChildren(...visible.map(drawItem));
      if(!visible.length)holder.append(empty(q?"没找到匹配项":description,q?"试试同事的名字或项目名。":"",options.emptyAction));
    }
    input.oninput=()=>{filter=input.value;render()};
    render();n.append(bar,holder);
  }
  function tabs(n,items){
    const bar=el("div","tabs");
    for(const [k,title] of items)bar.append(action(title,()=>choose(pageKey,k,project),null,k===group?"current":"plain"));
    n.append(bar);
  }
  function info(title,value){
    return el("div","fact",el("div","muted",title),el("div","pre",value||"无"));
  }


  function profileForm(){
    const t=data.profile;
    const name=entry("同事怎么称呼你",t.name,24);
    const alias=entry("例如，小布",t.broName,24);
    const [label,visible]=check("允许附近的人发现我",t.ready&&t.visible);
    const save=()=>change("profile",{name:name.value,broName:alias.value||name.value.trim().slice(0,20)+"的布洛",visible:visible.checked},
      "已保存我的布洛",!t.ready?()=>choose("team"):null);
    modal(t.ready?"修改名片":"设置我的布洛",stack(field("你的名字",name),field("布洛名字",alias,"可留空，默认用你的名字生成。"),
      label,muted("开启后，同一局域网能看到两个名字。个人资料需要单独授权。你也可以保持隐身，主动添加附近的人。")),
      [strong(t.ready?"保存":"保存并查看联系人",save)]);
  }
  function profilePage(n){
    const t=data.profile;
    if(!t.ready){
      heading(n,"一人一个布洛，联系人和项目都通过这张名片找到你。");
      n.append(el("div","intro",el("div","big-icon",icon("agents")),el("h2","","先给布洛起个名字"),
        text("默认隐身。个人介绍、设备和知识都由你决定是否开放。"),row(strong("设置我的布洛",profileForm,"plus"))));
      return;
    }
    heading(n,"这张名片会显示在你的联系人列表和共同项目里。",action("修改名片",profileForm,"edit"));
    n.append(el("section","policy",
      row(avatar(t.name,t.id),lead(t.name,t.broName+" · "+t.provider),badge(t.visible?"附近可见":"附近隐身")),
      visibilitySwitch(),receiveSwitch()));
    n.append(spread(lead("个人问答","仅向已绑定的联系人开放。单独加入一个项目，不会获得这些权限。"),
      action("共享授权",()=>choose("grants","personal"),"grants")));
    personalRows(n);
  }
  function visibilitySwitch(){
    const t=data.profile;
    return toggle("允许附近的人发现我","开启后附近的人能看到两个名字。关闭后仍可联系已绑定的人和项目成员。",t.visible,
      v=>change("profile",{name:t.name,broName:t.broName,visible:v}));
  }
  function receiveSwitch(){
    return toggle("接收提问",data.profile.paused?"已暂停。原有项目和授权都保留。":"按你的个人授权和项目规则回答。",!data.profile.paused,v=>
      v?change("pause",{enabled:false}):confirmation("暂停接收提问？","正在等待回复的问题会停止，已有授权仍然保留。","暂停接收",()=>change("pause",{enabled:true})));
  }
  function personalRows(n){
    const list=el("div","list");
    for(const item of data.personalFields){
      const on=item.audience!=="none";
      const scope=item.audience==="selected"?"指定 "+item.members.length+" 人":on?"全部联系人":"未开放";
      list.append(el("article","item",el("div","grow",row(el("h3","",item.title),badge(scope,on?"on":"")),text(item.detail)),
        action("设置",()=>personalForm(item))));
    }
    n.append(list);
  }
  function personalForm(item){
    const scope=select([["none","不开放"],["selected","指定联系人"],["all","全部联系人"]],item.audience);
    const value=item.live?null:area("只填写你愿意提供的内容",item.value,4,item.id==="knowledge"?4000:1000);
    const map=new Map(), list=stack(), hint=muted("");
    for(const person of data.contacts.filter(x=>x.bound)){
      const [line,b]=check(person.name+" · "+person.broName,item.members.includes(person.id));
      map.set(person.id,b);list.append(line);
    }
    if(!map.size)list.append(muted("需要先绑定至少一位联系人。"));
    const body=stack(text(item.detail),value?field("允许提供的内容",value):null,field("谁可以问",scope),hint,list);
    const update=()=>{
      list.hidden=scope.value!=="selected";
      hint.textContent=scope.value==="all"?"包括以后新绑定的联系人。":scope.value==="none"?"保留你填写的内容，停止向所有人提供。":"仅所选联系人可以问。";
    };
    scope.onchange=update;update();
    const save=()=>{
      const members=[...map].filter(([,b])=>b.checked).map(([id])=>id);
      if(scope.value==="selected"&&!members.length)return error("请选择一位或多位联系人。");
      return change("personal",{kind:item.id,value:value?.value||"",audience:scope.value,members:members.join(",")},"个人权限已更新");
    };
    modal(item.title,body,[strong("保存",save)]);
  }
  function mention(m,name=""){
    const r={name:m.name,role:m.broName,remote:true,project:name};
    if(canDraft)return draft(r);
    const line=(name?"在「"+name+"」项目里":"")+"用布洛问"+m.name+"（"+m.broName+"），";
    const box=area("",line,2);box.readOnly=true;
    modal("在 "+(data.hostName||"Codex")+" 里问 "+m.name,stack(text("复制到任意会话，补充问题后发送。"),box),[
      strong("复制点名",async()=>{
        try{await navigator.clipboard.writeText(line);close();notify("已复制，粘贴到会话后补充问题。")}
        catch{box.focus();box.select();error("已选中，请按 ⌘C 复制。")}
      },"copy")],"完成");
  }
  function contactDetail(m){
    const projects=data.projects.filter(p=>p.memberIDs.includes(m.id));
    const shared=projects.map(p=>{
      const peer=p.members.find(x=>x.id===m.id);
      return spread(lead(p.name,p.mine?"我创建的项目":"共同参与的项目"),
        peer?.online?action("问项目",()=>{close();return mention(peer,p.name)},"chat"):badge("离线"));
    });
    const unbind=()=>confirmation("解除与 "+m.name+" 的绑定？","私人提问和给此人的定向个人授权将停止。共同项目和项目内的授权继续保留。","解除绑定",
      ()=>change("unbind",{id:m.id},"已解除联系人绑定"),true);
    modal(m.name,stack(row(avatar(m.name,m.id),lead(m.broName,m.online?"在线":"离线")),
       el("h3","","共同项目"),...(shared.length?shared:[muted("还没有共同项目。")]),
       !m.bound?text("等待旧版联系人升级并重新连接。"):null),
       [...(m.bound?[danger("解除绑定",unbind)]:[]),action("个人授权",()=>{close();choose("grants","personal")})],"关闭");
  }
  function codeForm(){
    const input=entry("8 位数字","",12);
    input.inputMode="numeric";
    const submit=()=>{
      const code=input.value.replace(/[ -]/g,"");
      if(!/^[0-9]{8}$/.test(code))return error("请输入八位数字邀请码。");
      change("useCode",{code});
    };
    input.addEventListener("keydown",e=>{if(e.key==="Enter")submit()});
    modal("输入邀请码",field("对方发来的邀请码",input,"同一局域网内使用。发送你的名字和布洛名，等对方同意后添加为联系人。"),[strong("申请添加",submit)]);
  }
  function invitePanel(invite){
    const cancel=danger(invite.searching?"取消申请":"作废",()=>change("cancelCode"));
    if(invite.searching)return spread(lead("正在查找邀请…","请保持双方的布洛在线。"),cancel);
    if(invite.digits){
      const code=invite.digits;
      const copy=async()=>{
        try{await navigator.clipboard.writeText(code);notify("已复制邀请码")}
        catch{const box=entry("",code);box.readOnly=true;modal("按 ⌘C 复制邀请码",box,[],"关闭");box.select()}
      };
      return stack(spread(el("span","digits",code.slice(0,4)+" "+code.slice(4)),row(action("复制邀请码",copy,"copy"),cancel)),
        text("仅发给对方，"+asDate(invite.expires)+" 前有效，限一次。收到申请后点同意即可添加联系人，不会自动加入项目。"));
    }
    return spread(lead("附近找不到人？","同一局域网内可以用八位邀请码添加联系人，隐身时也能用。"),
      row(action("生成邀请码",()=>change("makeCode"),"plus"),action("输入邀请码",codeForm)));
  }
  function contactsPage(n){
    const t=data.profile;
    heading(n,"添加联系人后可以直接提问。项目成员之间也可以通过共同项目提问。",
      t.ready?action(t.visible?"附近可见":"附近隐身",profileForm,"settings"):null);
    if(!t.ready)return;
    if(!t.running)n.append(el("div","nudge",lead("当前未连接","项目和个人授权都保留在本机。"),strong("开始连接",()=>change("network",{enabled:true}))));
    if(t.migrating)n.append(el("div","hint","旧版配对已保留。请让原来的联系人也升级到 0.8.1 或更新版本，在同一局域网打开布洛以完成连接。"));
    for(const q of data.requests){
      if(q.viaCode){
        n.append(el("section","policy",spread(lead(q.person.name+" · "+q.person.broName,
          q.incoming?"对方使用了你的邀请码。确认是你邀请的人后，同意添加为联系人。":"已发送申请，等待对方同意。"),
          row(danger(q.incoming?"拒绝":"取消申请",()=>change("refuse",{id:q.id})),
            q.incoming&&!q.confirmed?strong("同意",()=>change("approveCode",{id:q.id})):null))));
        continue;
      }
      const code=el("span","digits",q.code);
      n.append(el("section","policy",spread(lead(q.person.name+" · "+q.person.broName,
        q.confirmed?"已确认，等待对方确认。":"首次绑定请核对六位码，一致后确认。以后邀请加入项目无需再核对。"),code),
        row(danger(q.incoming?"拒绝":"取消申请",()=>change("refuse",{id:q.id})),
          q.confirmed?null:strong("号码一致，确认绑定",()=>change("confirm",{id:q.id,code:q.code},"已确认号码")))));
    }
    if(t.running){
      const people=data.nearby.filter(m=>!data.contacts.some(p=>p.id===m.id)&&!data.requests.some(q=>q.person.id===m.id)&&!m.mine);
      const nearby=el("section","nearby",spread(el("h2","","附近的人"),action("刷新附近的人",refresh,"refresh","icon")));
      for(const m of people)nearby.append(el("article","item",avatar(m.name,m.id),lead(m.name,m.broName),
        action("添加联系人",()=>change("bind",{id:m.id},"已申请，请和对方核对号码。"),"plus")));
      if(!people.length)nearby.append(text("请让对方在同一局域网开启「允许附近的人发现我」。你可以保持隐身。"));
      n.append(nearby);
      if(data.shortInvite&&!data.requests.some(q=>q.viaCode))n.append(el("section","policy",invitePanel(data.shortInvite)));
    }
    n.append(el("h2","list-heading","已绑定的联系人"));
    listing(n,data.contacts,m=>el("article","item",avatar(m.name,m.id),
        el("div","grow",row(el("h3","",m.name),badge(m.online?"在线":!m.bound?"等待升级":"离线",m.online?"on":"")),
          text([m.broName,...m.projects].join(" · "))),
        row(action("详情",()=>contactDetail(m)),m.online?strong("提问",()=>mention(m),"chat"):null)),
      "还没有联系人");
  }
  function addProject(){
    const title=entry("项目名称","",48);
    const save=()=>{
      if(data.projects.some(p=>p.name===title.value.trim()))return error("已存在同名项目。请换个名字。");
      return change("project",{project:title.value},"已创建本机项目",()=>choose("projects","all",title.value.trim()));
    };
    title.onkeydown=e=>{if(e.key==="Enter"&&!e.isComposing)save()};
    modal("新建项目",field("项目名称",title,"新项目只有你自己。邀请联系人并得到确认后，对方才会加入。"),[strong("创建",save)]);
  }
  function inviteForm(p){
    const pending=data.invitations.filter(i=>!i.incoming&&i.projectID===p.id);
    const available=data.contacts.filter(m=>m.bound&&!p.memberIDs.includes(m.id)&&!pending.some(i=>i.person.id===m.id));
    const list=stack(text("邀请加入「"+p.name+"」。对方接受后可向项目成员提问，并使用已向全项目开放的知识。"));
    for(const m of available){
      list.append(spread(row(avatar(m.name,m.id),lead(m.name,m.broName+" · "+(m.online?"在线":"离线，上线后送达"))),
        action("邀请",()=>change("invite",{...scopeOf(p),id:m.id},"已发出项目邀请，等待对方确认。"),"plus")));
    }
    if(!available.length)list.append(muted("没有其他可邀请的联系人。新同事可以先安装布洛，再添加为联系人。"));
    list.append(spread(lead("同事还没安装布洛？","复制一句安装说明发给对方。"),action("分享插件",sharePlugin,"copy")));
    modal("邀请联系人",list,[action("添加联系人",()=>{close();choose("team")},"team")],"关闭");
  }
  function invitations(n){
    for(const q of data.invitations.filter(x=>x.incoming)){
      const approve=()=>change("accept",{id:q.id},"已接受邀请，首次加入会在连上创建者后完成。");
      n.append(el("section","policy",spread(lead(q.project,q.person.name+" · "+q.person.broName+" 邀请你加入项目"),badge("待确认","on")),
        text("加入后，成员可直接问你项目问题。默认由 AI 回答，可能产生模型用量。个人资料与本机文件不会自动共享。"),
        row(action("拒绝",()=>change("decline",{id:q.id},"已拒绝邀请")),strong("接受邀请",approve))));
    }
  }
  function projectPage(n){
    const p=current(project);
    if(p)return projectDetail(n,p);
    heading(n,"你创建或接受邀请加入的项目。每个项目单独管理成员和知识。",strong("新建项目",addProject,"plus"));
    invitations(n);
    listing(n,data.projects,p=>{
      const invited=data.invitations.filter(i=>!i.incoming&&p.id===i.projectID).length;
      const details=[p.shared?(p.mine?"我创建":"我加入"):"仅本机",p.members.length+" 人",p.notes+" 份知识",invited?"待确认 "+invited+" 人":""];
      const view=()=>choose("projects","all",p.name);
      return el("article","item",el("div","idIcon",icon("projects")),
        el("div","grow",action(p.name,view,null,"nameLink"),text(details.filter(Boolean).join(" · "))),
        row(data.profile.ready&&p.mine&&(p.shared||!p.protected)?action("邀请",()=>inviteForm(p),"plus"):null,
          action("查看项目",view,"arrow","icon")));
    },"还没有项目",{emptyAction:action("新建项目",addProject,"plus")});
  }
  function projectDetail(n,p){
    const canInvite=p.mine&&data.profile.ready&&(p.shared||!p.protected);
    n.append(action("我的项目",()=>choose("projects"),"back","plain"),
      el("div","heading spread",el("div","grow",el("h1","",p.name),text(p.shared?(p.mine?"我创建的项目":"我加入的项目"):"本机项目")),
        canInvite?strong("邀请联系人",()=>inviteForm(p),"plus"):null));
    if(!p.shared&&p.protected)n.append(el("div","hint",data.profile.migrating?"旧版项目首次升级，正在等待与原创建者核对身份。核对完成后，成员之间可以直接问答。":"暂时无法读取原项目设置。原有成员和授权已保留，请检查客户端状态。"));
    n.append(row(action("知识库 · "+p.notes,()=>choose("knowledge","all",p.name),"knowledge"),
      action("共享授权",()=>choose("grants","all",p.name),"grants")));
    if(p.shared)n.append(el("section","policy scope-settings",
      spread(lead("别人问我",workNames[p.policy.work]+(p.policy.purpose?" · "+p.policy.purpose:"")),action("回答范围",()=>policyForm(p),"settings")),
      toggle("允许我的 AI 自动咨询","仅向本项目成员发出必要的子问题。关闭后需要明确点名。",p.autoConsult,
        v=>change("auto",{...scopeOf(p),enabled:v}))));
    n.append(el("h2","list-heading","项目成员 · "+p.members.length));
    if(p.shared)n.append(text(data.update?.current==="0.8.0"?"双方均需升级到 0.8.1 或更新版本，才能在创建者离线时直接互问。":"双方在线就能直接问项目问题，无需互加联系人。创建者离线时，其他成员仍可互问。"));
    const list=el("div","list");
    for(const m of p.members){
      const remove=()=>confirmation("移出 "+m.name+"？","本机立即生效，其他成员收到变更后生效。离线期间可能仍使用旧名单。其他项目与私人联系保留。","移出项目",
        ()=>change("removeMember",{...scopeOf(p),id:m.id},"已移出项目"),true);
      const tags=row(el("h3","",m.name||"我"),m.mine?badge("我"):null,p.ownerID===m.id?badge("创建者"):null,
        !m.mine?badge(m.online?"在线":"离线",m.online?"on":""):null);
      list.append(el("article","item",avatar(m.name||"我",m.id),
        el("div","grow",tags,text([m.broName,m.mine?"":m.bound?"已绑定":"仅项目联系"].filter(Boolean).join(" · "))),
        row(p.mine&&!m.mine?danger("移出",remove):null,!m.mine&&m.online?strong("提问",()=>mention(m,p.name),"chat"):null)));
    }
    for(const q of data.invitations.filter(x=>!x.incoming&&x.projectID===p.id)){
      list.append(el("article","item",avatar(q.person.name,q.person.id),lead(q.person.name,"等待对方确认"),
        action("撤回邀请",()=>change("withdraw",{id:q.id},"已撤回项目邀请"))));
    }
    n.append(list);
    if(p.shared){
      const label=p.mine?"停止项目协作":"退出项目";
      const note=p.mine?"其他成员收到通知后停止协作。只想临时离线时，关闭本机连接即可。本机项目、知识、历史会话和联系人保留。":"你将退出本项目，撤销相关共享。其他成员可以继续协作。本机资料、历史会话和联系人保留。";
      n.append(el("div","foot",danger(label,()=>confirmation(label+"？",note,label,
        ()=>change(p.mine?"stopProject":"leaveProject",scopeOf(p),p.mine?"已停止本项目的协作":"已退出项目，其他成员可以继续协作",()=>choose("projects")),true))));
    }
  }
  function notePage(n){
    heading(n,"文档先保存在这台电脑。只有我选中的版本才可用于项目问答。",strong("写知识",()=>noteForm(),"plus"));
    listing(n,data.knowledge,a=>{
      const shared=data.grants.filter(g=>g.type==="share"&&g.active&&g.document===a.id);
      return el("article","item",el("div","idIcon",icon("note")),
        el("div","grow",row(el("h3","",a.title),shared.length?badge(shared.map(g=>g.recipient).join("、"),"on"):badge("仅自己")),
        text((a.project||"未分组")+" · "+asDate(a.updated)+" · "+a.length+" 字")),
        row(action("查看",()=>openNote(a.id)),a.shareable?strong(shared.length?"管理共享":"共享",()=>manageNoteShares(a.id)):null));
    },"这个项目还没有知识",{projects:true,emptyAction:action("写第一份知识",()=>noteForm())});
    n.append(el("div","foot",icon("refresh"),action("重新索引本机 Markdown 文档",()=>change("index",{},"已更新知识索引"),null,"plain")));
  }
  async function openNote(id){
    const doc=await get("note",id);
    const buttons=[];
    if(!doc.truncated&&doc.body.length<=12000)buttons.push(action("编辑",()=>noteForm(doc),"edit"));
    if(doc.shareable)buttons.push(strong(data.grants.some(g=>g.active&&g.document===id)?"管理共享":"共享给项目",()=>manageNoteShares(id),"grants"));
    modal(doc.title,stack(row(badge(doc.project||"未分组"),doc.shareable?null:badge("仅本机")),
      text(doc.body,"pre"),doc.truncated?text("这里只显示前 48,000 字，完整内容请在布洛中查看。"):null),buttons,"关闭");
  }
  function noteForm(doc){
    const title=entry("给这份知识起个名字",doc?.title),body=area("粘贴一段工作说明或写下刚刚确认的结论",doc?.body,10,12000);
    const p=select([["","未分组 · 仅本机"],...data.projects.map(x=>[x.name,x.name])],doc?.project??pickProject());p.disabled=!!doc;
    const save=()=>change("saveNote",{id:doc?.id,version:doc?.version,project:p.value,title:title.value,body:body.value},"已保存到个人知识库");
    const remove=()=>confirmation("删除这份本机文档？","依赖这份文档的授权会失效。已送达的答复仍保留。","确认删除",
      ()=>change("deleteNote",{id:doc.id,version:doc.version,confirmed:true},"已删除"),true);
    modal(doc?"编辑知识":"写知识",stack(field("所属项目",p),field("标题",title),
       field("正文",body,"最多 12,000 字。"+(doc?"修改后旧共享会自动失效。":"保存后只有你可见。"))),
       [...(doc?[danger("删除",remove)]:[]),strong("保存",save)]);
  }
  function manageNoteShares(id){
    const shared=data.grants.filter(g=>g.active&&g.type==="share"&&g.document===id);
    if(!shared.length)return shareForm(id);
    if(shared.length===1&&shared[0].member==="all")return shareForm(id,shared[0]);
    modal("管理共享",stack(...shared.map(g=>spread(lead(g.recipient,g.title),
      row(action("调整",()=>shareForm(id,g)),danger("撤销",()=>revoke(g)))))),
      [strong("再选一位同事",()=>shareForm(id))],"关闭");
  }
  async function shareForm(id,previous){
    const doc=await get("note",id);
    if(!doc.shareable)throw new Error("只能共享本人在协作项目中的知识。");
    const enabled=data.grants.filter(g=>g.id!==previous?.id&&g.active&&g.type==="share"&&g.document===id);
    const access=current(doc.project);
    const options=(access?.members||[]).filter(m=>!m.mine).filter(m=>(!access?.memberIDs||access.memberIDs.includes(m.id))&&!enabled.some(g=>g.member===m.id)).map(m=>[m.id,"只给 "+m.name]);
    if(!enabled.length)options.unshift(["all","项目全员 · "+doc.project]);
    if(!options.length)throw new Error("所有当前成员都已获得单独共享。");
    if(previous&&!options.some(([v])=>v===previous.member))throw new Error("成员已变化，请刷新。");
    const p=select(options,previous?.member||"all");
    const old=previous?await get("share",previous.id):null;
    const excerpt=area("在这里保留想共享的原文段落",old?.answer??(doc.body.length<=12000?doc.body:""),7,12000);
    const help=muted("包括今后接受邀请加入这个项目的成员。");
    p.onchange=()=>{help.textContent=p.value==="all"?"包括今后接受邀请加入这个项目的成员。":"只有选中的这位同事提问时，AI 才能使用这段知识。"};
    p.onchange();
    const confirmShare=async()=>{
      if(enabled.some(g=>g.member==="all"))return error("这份资料已向全体成员共享。请先撤销原共享，再调整范围。");
      if(enabled.length&&(p.value==="all"||enabled.some(g=>g.member===p.value)))return error("这份资料已经向所选同事共享，请先撤销原共享。");
      await change("share",{...scopeOf(access),id,version:doc.version,member:p.value,excerpt:excerpt.value,previous:previous?.id},
        previous?"已更新共享范围。":"已共享选中的知识。");
    };
    modal("共享「"+doc.title+"」",stack(field("谁可以问",p),help,
      field("允许用来回答的原文",excerpt,"可删除首尾不想共享的内容，保留一段连续原文。"),
      doc.body.length>12000?el("details","source",el("summary","","查看原文并选取"),text(doc.body,"pre")):null,
      el("div","hint","由回答端 AI 判断是否需要这段知识，可能交给所选模型处理。仅限本次版本，修改后自动失效。")),
      [...(previous?[danger("撤销共享",()=>revoke(previous))]:[]),strong(previous?"保存共享":"确认共享",confirmShare,"grants")]);
  }
  const workNames={automatic:"AI 直接答",review:"我确认后发",manual:"我来回复"};
  function policyForm(p){
    const policy=p.policy;
    const work=select(Object.entries(workNames),policy.work);
    const limits=[["deny","不回答"],["ask","只转给我"]];
    const other=select(limits,policy.other),files=select(limits,policy.files),personal=select(limits,policy.personal);
    const scope=area("例如，负责练习系统的作答、提交与错题回顾。",policy.purpose,3,600);
    modal(p.name+" · 回答范围",stack(
      field("本项目的工作问题",work,"直接答可使用你主动共享的项目资料，不自动读取历史聊天。"),
      field("项目职责 · 可不填",scope,"用一句话说明项目负责什么，帮助 AI 判断提问范围。"),
      el("div","boundary",field("其他项目的事务",other),field("未共享的文件或文件夹",files),field("私人问题",personal)),
      text("「只转给我」仅让你手动决定是否回复，不会授权 AI 打开其他项目、文件或私人资料。"),
      muted("模型会先判断问题和已授权的目录，可能产生用量。判断不清时交给你，索取凭据或越权的请求不自动答。")),
      [strong("保存范围",()=>change("policy",{...scopeOf(p),work:work.value,purpose:scope.value,other:other.value,files:files.value,
        personal:personal.value},"已更新项目范围"))]);
  }
  function grantPage(n){
    heading(n,"查看已开放的个人信息与项目资料。撤销后，新的提问将无法使用它们。");
    tabs(n,[["all","项目共享"],["personal","个人问答"],["local","本机授权"],["old","已失效"]]);
    if(group==="personal"){
      if(data.profile.ready)personalRows(n);
      return;
    }
    if(group==="all"){
      for(const p of data.projects.filter(p=>p.shared&&(!project||p.name===project))){
        n.append(el("div","scope-line",lead(p.name,workNames[p.policy.work]+(p.autoConsult?" · 允许自动咨询":" · 仅点名咨询")),
          action("回答范围",()=>policyForm(p),"settings")));
      }
      n.append(spread(el("h2","list-heading","共享资料"),action("选择知识",()=>choose("knowledge","all",project),"knowledge")));
    }
    const rows=data.grants.filter(g=>group==="old"?!g.active:g.active&&(group==="local"?g.type==="local":g.type!=="local"));
    listing(n,rows,g=>el("article","item",el("div","idIcon",icon("grants")),el("div","grow",
       row(el("h3","",g.title),badge(g.type==="share"?"知识":g.type==="rule"?"旧版授权":"本机")),
       text(g.project+" · "+g.recipient+" · "+(g.active?g.level:g.reason||"已失效"))),
       row(action("详情",()=>grantDetail(g)),g.active?danger("撤销",()=>revoke(g)):null)),
       group==="all"?"目前没有共享知识":group==="local"?"没有本机授权":"暂无失效记录",{projects:true});
  }
  function revoke(g){
    const op={local:"revokeLocal",rule:"revokeRule",share:"revokeShare"}[g.type];
    confirmation("撤销「"+g.title+"」？","将阻止 "+g.recipient+" 后续通过此授权使用资料，已经送达的答复无法收回。","确认撤销",()=>change(op,{id:g.id},"已撤销"),true);
  }
  async function grantDetail(g){
    const v=await get(g.type,g.id);
    modal(g.title,stack(info("接收范围",g.recipient+" · "+g.project),info("方式",g.level),info("授权时间",asDate(g.date)),
      g.expiry?info("有效期与用量",asDate(g.expiry)+" · 已用 "+g.used+" / "+g.quota):null,
      g.trigger?info("旧规则条件",g.trigger):null,v.material?info("来源",v.material):null,
      v.answer?info(g.type==="share"?"允许使用的正文":"允许的答复",v.answer):null,
      !g.active?info("失效原因",g.reason||"已失效"):null),g.active?[danger("撤销授权",()=>revoke(g)),
      ...(g.type==="share"?[strong("调整共享",()=>shareForm(g.document,g))]:[])]:[],"关闭");
  }


  function auditPage(n){
    heading(n,"谁问了我、用了什么资料、最后发出了什么，都可以逐条核对。");
    tabs(n,[["all","全部"],["in","别人问我"],["out","我问别人"],["pending","待我回复"+(data.waiting?" · "+data.waiting:"")]]);
    const rows=data.audit.filter(a=>group==="all"||(group==="pending"?a.pending:a.direction===group));
    listing(n,rows,a=>{
      const incoming=a.direction==="in";
      const top=row(el("h3","",a.person),badge(incoming?"问我":"我问的",incoming?"on":""),el("span","muted",asDate(a.date)));
      const line=[a.project||"联系人直问",a.status,incoming?(a.read?"用过资料 · "+a.source:"未用正文"):a.method].filter(Boolean).join(" · ");
      return el("article","item",avatar(a.person,a.id),el("div","grow",top,text(a.question,"log-title"),muted(line)),
        a.pending?strong("回复",()=>openRecord(a)):action("详情",()=>openRecord(a)));
    },group==="pending"?"暂时没有待回复的问题":"暂无读取记录",{projects:true});
    if(data.audit.length<data.auditTotal)n.append(action("加载更早的记录",async()=>{
      const reply=await get("logPage",data.audit.length);
      data.audit.push(...reply.items);data.auditTotal=reply.total;draw(data);
    }));
  }
  async function openRecord(a){
    const v=await get(a.direction,a.id),incoming=a.direction==="in";
    const body=stack(row(badge(v.project||"联系人直问"),badge(v.status),muted(asDate(a.date))),info(incoming?"收到的问题":"发出的问题",v.question));
    if(incoming){
      if(v.scope)body.append(info("范围判断",v.scope));
      if(v.catalog?.length)body.append(el("details","source",el("summary","",icon("arrow"),"模型可见的目录标题 · "+v.catalog.length),text(v.catalog.join("\n"),"pre")));
      body.append(v.material?el("details","source",el("summary","",icon("arrow"),"本次使用的正文 · "+v.source),text(v.material,"pre")):
        v.source?info("本次使用的资料",v.source):text("本次未使用知识正文。"));
      if(!v.usedModel)body.append(muted("未向模型发送问题。"));
    }else if(v.remote){
      body.append(text("同事的具体阅读范围由他在自己的设备上查看。"));
    }else if(v.sources?.length)body.append(info("使用的资料",v.sources.join("、")));
    if(v.note)body.append(text(v.note));
    if(v.draft&&!v.pending)body.append(el("details","source",el("summary","",icon("arrow"),"原始草稿 · 只在本机"),text(v.draft,"pre")));
    if(v.answer)body.append(info(incoming?"已发出的回复":"收到的回复",v.answer));
    if(v.pending){
      const reply=area("写下你愿意发给对方的答复",v.draft,5),clock=muted("");
      body.append(field("给 "+v.person+" 的答复",reply,"只有你确认的文字会交给对方。"),clock);
      const send=strong("确认发送",()=>change("reply",{id:a.id,answer:reply.value},"答复已提交"));
      const refuse=danger("拒绝",()=>change("reject",{id:a.id},"已拒绝"));
      modal("回复 "+v.person,body,[refuse,send],"稍后");
      const tick=()=>{
        clock.textContent="剩余时间 · "+timeLeft(v.expiry);
        if(v.expiry<=Date.now()/1000){send.disabled=refuse.disabled=true;clearInterval(timer)}
      };
      tick();timer=setInterval(tick,1000);
    }else modal((incoming?"来自 ":"发给 ")+v.person,body,[],"关闭");
  }
  function settingsPage(n){
    const t=data.profile, u=data.update;
    heading(n,"管理本机连接和版本更新。");
    if(t.ready)n.append(el("section","policy",
      spread(lead(t.name,t.broName+" · "+t.provider),action("修改名片",profileForm,"edit")),
      toggle("局域网连接","断开会停止咨询。已有联系人和项目继续保留在本机。",t.running,
        v=>v?change("network",{enabled:true}):confirmation("断开局域网连接？","本机参与的咨询会中断。其他在线成员仍可互问。","断开",()=>change("network",{enabled:false}),true)),
      visibilitySwitch(),receiveSwitch()));
    if(t.providerID){
      const provider=select([["codex","Codex"],["claude","Claude Code"],["antigravity","Antigravity"]],t.providerID);
      n.append(el("section","policy",lead("模型连接","接收同事问题时使用。请先安装对应适配器并完成宿主登录。"),field("回答问题的模型",provider),row(
        strong("保存连接",()=>change("provider",{provider:provider.value},"已保存模型连接")),
        action("测试连接",()=>change("provider",{provider:provider.value,kind:"test"},"ACP 协议连接成功；实际回答仍取决于登录和额度。")))));
      if(data.standalone)n.append(text("独立后台随插件启动。关闭聊天或管理页后仍可接收提问，电脑关机或休眠时离线。"));
    }
    if(u){
      const auto=toggle("自动检查并安装",data.standalone?"空闲时每 6 小时检查一次，验证签名后更新当前宿主的插件。":"布洛运行时每 6 小时检查一次。签名和安装包校验通过后，空闲时一并更新客户端及已安装的 Codex 插件。",u.automatic,
        on=>change("update",{kind:"automatic",enabled:on},on?"已开启自动更新":"已关闭自动更新"));
      const checkNow=action("检查更新",()=>change("update",{kind:"check"}),"refresh");
      const install=strong("安装更新",()=>change("update",{kind:"install"}));
      checkNow.disabled=install.disabled=!u.supported||u.busy;
      auto.querySelector("button").disabled=!u.supported;
      n.append(el("section","policy",spread(lead("版本更新","布洛 "+u.current+(u.latest?" · 最新 "+u.latest:"")),row(checkNow,u.ready?install:null)),
        text(u.status),u.checked?muted("上次检查 · "+asDate(u.checked)):null,auto));
    }
    n.append(el("div","item",lead("允许当前宿主连接","关闭后会停止插件咨询。下次连接需重新确认。"),
      action("关闭连接",()=>confirmation("关闭当前宿主连接？","已有的项目、联系人和资料都会保留。","关闭连接",()=>change("disconnect")))));
  }
  const isBusy=()=>!!dialog||saving||connecting||!!document.activeElement?.matches("input,select,textarea");
  return {page,connect,before,reset,busy:isBusy,watch:()=>data?.managed&&!isBusy()&&
       (pageKey!=="audit"||data.audit.length<=80)};
})();
if(data)draw(data);
