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
  const labels={team:"团队成员",projects:"我的项目",agents:"我的 Agent",knowledge:"知识库",grants:"共享授权",audit:"读取记录",settings:"设置"};
  let pageKey="team",filter="",group="all",project="",dialog=null,saving=false,connecting=false,activeContext="",timer,sequence=0;
  let discoveryContext="";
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
  const roleName=r=>r.contact?"项目问答":r.role;
  let activeProject="";
  const current=(name=activeProject)=>data?.projects?.find(p=>p.team&&p.name===name);
  function team(){
    const t=data?.team,p=current();
    if(!t||!p?.memberIDs)return t;
    const members=t.members.map(m=>{
      const joined=p.memberIDs.includes(m.id);
      const roles=joined?(m.projectRoles||m.roles).filter(r=>!r.projects||r.projects.includes(p.name))
        .map(r=>({...r,automatic:r.automaticProjects?.includes(p.name)??r.automatic})):[];
      return {...m,roles,joined};
    });
    return {...t,members,policy:p.policy,project:p.name,autoConsult:p.autoConsult};
  }
  const projectScope=()=>({project:team()?.project,revision:current()?.revision});
  function switchProject(n,manage=false){
    const t=team(), rows=data.projects.filter(x=>x.team);
    if(!t.id)return;
    if(!rows.length){
      n.append(el("div","nudge",lead("尚未加入协作项目",t.admin?"在「我的项目」里勾选同事。":"请联系团队管理员。"),
        action("我的项目",()=>choose("projects"))));
      return;
    }
    const picker=select(rows.map(p=>[p.name,p.name]),t.project);
    picker.setAttribute("aria-label","选择协作项目");
    picker.onchange=()=>{activeProject=picker.value;project="";filter="";draw(data)};
    const p=current();
    n.append(el("section","project-switch",row(picker,muted((p?.members||1)+" 位项目成员")),
      manage&&p?.memberIDs?action(t.admin?"管理项目成员":"查看项目成员",()=>membersForm(p),"team"):null));
  }
  const others=()=>team().members.filter(x=>!x.mine);
  const mine=()=>data.roles.filter(r=>r.mine).map(x=>({...x,published:current()?.published?.includes(x.id)??x.published}));
  const pickProject=()=>project||team()?.project||data.projects[0]?.name||"";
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
    clearInterval(timer);timer=null;
    if(dialog){const prev=dialog;dialog=null;prev.close();prev.remove()}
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
    close();sequence++;discoveryContext="";activeContext="";activeProject="";pageKey="team";filter="";group="all";project="";connecting=false;
  }
  function before(d){
    if(activeContext&&activeContext!==d.context)reset();
    activeContext=d.context||"";
    if(!d.projects?.some(p=>p.team&&p.name===activeProject))activeProject=d.team?.project||"";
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
    if(key!=="team"&&team()?.browsing&&!team().id&&!team().busy){
      discoveryContext="";
      change("discover",{enabled:false});
    }
    pageKey=key;filter="";group=nextGroup;project=p;draw(data);
    window.scrollTo({top:0});
    root.querySelector('nav [aria-current]')?.scrollIntoView({block:"nearest",inline:"nearest"});
  }
  function page(d){
    if(!d.managed){
      const block=empty("连接这台 Mac 上的布洛","确认一次后，你可以在 Codex 内加入团队、点名提问和管理知识。个人资料默认不共享。",
        strong("连接我的工作区",connect,"open"));
      block.append(muted("请在布洛客户端窗口中确认。随时可在设置里关闭。"));
      return el("div","workspace console",block);
    }
    const t=d.team;
    const counts={team:t.members.length,projects:d.projects.length,agents:mine().length,
                  knowledge:d.knowledge.length,grants:d.grants.filter(g=>g.active).length,audit:d.auditTotal};
    const brand=el("img");brand.src=document.querySelector("link[rel=icon]").href;brand.alt="";
    const header=el("div","toolbar",
      el("div","brand",brand,"布洛",t.name?el("span","team-label",t.name):null),
      row(t.name?badge(t.connected?"团队在线":t.busy?"连接中":"已断开",t.connected?"on":""):badge("本机工作区"),
        d.waiting?strong(d.waiting+" 待回复",()=>choose("audit","pending"),"inbox"):null,
        action("刷新",refresh,"refresh","icon"),action("打开布洛客户端",()=>openNative("team"),"open","icon")));
    const nav=el("nav");nav.setAttribute("aria-label","工作区导航");
    for(const [k,title] of Object.entries(labels)){
      if(k==="grants"||k==="settings")nav.append(el("div","divider"));
      const b=action(title,()=>choose(k),k,k===pageKey?"active":"");
      if(k===pageKey)b.setAttribute("aria-current","page");
      if(k==="audit"&&d.waiting)b.append(badge(d.waiting,"on"));
      else if(k==="team"&&t.pending.length)b.append(badge(t.pending.length,"on"));
      else if(k in counts)b.append(el("span","total",counts[k]));
      nav.append(b);
    }
    const compact=select(Object.entries(labels),pageKey);
    compact.classList.add("compact-nav");
    compact.setAttribute("aria-label","切换工作区页面");
    compact.onchange=()=>choose(compact.value);
    const main=el("section","grow pane");
    if(t.issue)main.append(el("div","warning",t.issue));
    if(d.waiting&&pageKey!=="audit")main.append(el("div","nudge",icon("inbox"),lead("有 "+d.waiting+" 条问题等你回复","确认前不会发出任何文字。"),action("去回复",()=>choose("audit","pending"))));
    const fns={team:teamPage,projects:projectPage,agents:agentPage,knowledge:notePage,grants:grantPage,audit:auditPage,settings:settingsPage};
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
      if(!visible.length)holder.append(empty(q?"没找到匹配项":description,q?"试试同事名字、角色或项目名。":"",options.emptyAction));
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


  function teamPage(n){
    const t=team();
    if(!t.id){
      if(t.busy){
        discoveryContext="";
        heading(n,t.applyingProject?("正在申请加入「"+t.applyingProject+"」"):"正在用邀请加入团队");
        const panel=stack(el("h2","",t.joinCode?"与管理员核对六位号码":"正在验证团队身份"),
          t.joinCode?el("div","digits",t.joinCode):null,text(t.status),
          t.joinCode&&t.applying&&!t.confirmed?strong("号码一致，确认加入",()=>change("confirmNearby",{id:t.applying,code:t.joinCode})):null,
          action("取消申请",()=>change("cancelJoin")));
        n.append(el("div","intro",panel));return;
      }
      if(discoveryContext!==activeContext&&!document.hidden){
        discoveryContext=activeContext;
        if(!t.browsing)queueMicrotask(()=>{if(!document.hidden&&pageKey==="team"&&team()===t&&!dialog)change("discover",{enabled:true})});
      }
      heading(n,"在附近选一个项目组。双方核对号码后，就能看到成员、点名提问。",
        action("用邀请加入",()=>joinForm(),"copy"),action("创建项目组",createForm,"plus"));
      n.append(spread(el("h2","section-title","附近的项目组"),action(t.browsing?"停止查找":"重新查找",()=>change("discover",{enabled:!t.browsing}))));
      const groups=t.nearbyProjects||(t.nearby||[]).map(name=>({id:name,name,canApply:false}));
      if(!groups.length)n.append(empty(t.browsing?"正在查找附近的布洛项目组…":"暂时没有项目组",
        "请连接同一局域网并允许访问本地网络。隐藏的项目组可用管理员私发的邀请加入。"));
      for(const g of groups)n.append(el("div","item",el("div","idIcon",icon("projects")),
        lead(g.project||g.name,g.canApply?g.name+" · 双方确认后加入":"只显示团队名 · 需要一次性邀请"),
        g.canApply?strong("申请加入",()=>joinForm(g)):action("用邀请加入",()=>joinForm(g))));
      n.append(el("div","foot",icon("team"),text("只查找管理员选择展示的项目。加入前看不到成员名单，加入后也不会自动共享文件或历史对话。","muted")));
      return;
    }
    const online=t.members.filter(m=>m.online).length;
    heading(n,t.name+" · "+t.members.length+" 位团队成员，"+online+" 位在线",
      t.admin&&t.connected&&!t.pending.length?strong("复制邀请",()=>change("copyInvite",{},"已复制一次性邀请，请私下发给一位同事。"),"copy"):null,
      action("团队设置",()=>choose("settings"),"settings"));
    if(!t.connected)n.append(el("div","nudge",lead(t.status||"团队未连接",t.admin?"恢复后同事可以重新接入。":"主机与此设备需在同一局域网。"),
      t.busy?badge("连接中"):strong(t.admin?"启动服务":"重新连接",()=>change("network",{enabled:true}))));
    if(t.inviteExpiry>Date.now()/1000)n.append(el("div","nudge",lead("一次性邀请已生成",asDate(t.inviteExpiry)+" 前有效。收到申请后请核对号码。"),action("作废",()=>change("cancelInvite",{},"邀请已作废"))));
    for(const req of t.pending)n.append(el("div","nudge",lead(req.name+" 申请加入",req.approved?"已核对，等待申请人确认。":"请与申请人核对六位号码。"),
      action("拒绝",()=>change("decide",{id:req.id,enabled:false})),
      req.approved?badge("等待确认"):strong("核对号码",()=>reviewApplication(req,t))));
    if(t.paused)n.append(el("div","nudge",lead("已暂停接收问题","之前的授权会保留。"),action("恢复接收",()=>change("pause",{enabled:false}))));
    switchProject(n,true);
    const people=[...t.members].sort((a,b)=>Number(a.mine)-Number(b.mine)||Number(b.online)-Number(a.online));
    listing(n,people,memberRow,"还没有成员");
    n.append(el("div","foot",icon("chat"),text("在任意 Codex 会话输入「用布洛问同事名，…」。点名只影响这一轮。","muted")));
  }
  function reviewApplication(req,t){
    const projects=data.projects.filter(p=>p.team&&p.groupID);
    const entry=projects.find(p=>p.groupID===t.id);
    const body=stack(text("请核对双方屏幕上的六位号码，一致后再允许加入「"+t.name+"」。"));
    const choice=select([["","仅加入团队"],...projects.map(p=>[p.groupID,p.name])],projects.length===1&&entry?entry.groupID:"");
    if(req.canChooseProject)body.append(field("通过后",choice,"选中项目后，成员可以提问并使用该项目共享给全组的知识。之后仍可调整。"));
    else if(entry)body.append(text("通过后加入「"+entry.name+"」，可以提问并使用该项目共享给全组的知识。"));
    modal("与 "+req.name+" 核对 "+req.code,body,[strong("一致，允许加入",()=>{
      const fields={id:req.id,enabled:true,code:req.code};
      if(req.canChooseProject)fields.groupID=choice.value;
      return change("decide",fields,"已处理申请");
    })]);
  }
  function memberRow(m){
    const active=m.online&&!m.paused;
    const contact=m.roles.find(r=>r.contact);
    const agents=m.roles.filter(r=>!r.contact);
    const state=!m.online?"离线":m.paused?"已暂停":"在线";
    const tags=row(el("h3","",m.name),m.mine?badge("我"):null,m.admin?badge("管理员"):null,badge(state,active?"on":""));
    const line=!team().project||m.joined===false?"未加入当前项目":m.mine?"以「"+m.name+"」参与 "+team().project:!m.online?"等待同事重新连接":m.paused?"对方暂停接收问题":contact?
      (contact.automatic?"可直接讨论项目工作 · AI 可自动回答":"可直接讨论项目工作 · 由对方确认或回复"):agents.length?"可联系已发布的角色":"对方暂无提问入口，请确认两边都已更新布洛。";
    const button=m.mine&&team().project?action("我的共享",()=>choose("grants")):active&&contact?
      strong("提问",()=>mention(m,contact),"chat"):null;
    const card=el("article","person",el("div","item",avatar(m.name,m.id),el("div","grow",tags,text((m.broName?m.broName+" · ":"")+line)),button));
    for(const r of agents){
      card.append(el("div","member-role",icon("agents"),lead(r.role,r.summary),
         active&&!m.mine?action("问助手",()=>mention(m,r),null,"ask"):null));
    }
    return card;
  }
  function mention(m,role){
    const r={name:m.name,role:roleName(role),remote:true,project:team().project};
    if(canDraft)return draft(r);
    const line="在「"+r.project+"」项目用布洛问"+r.name+"（"+r.role+"），";
    const box=area("",line,2);box.readOnly=true;
    modal("在 Codex 里问 "+r.name,stack(text("复制下方点名文字，在任意会话粘贴后补充问题。"),box),[
      strong("复制点名",async()=>{
        try{await navigator.clipboard.writeText(line);close();notify("已复制，粘贴到会话后补充问题。")}
        catch{box.focus();box.select();error("已选中，请按 ⌘C 复制。")}
      },"copy")],"完成");
  }
  const initialWork=work=>field("同事问本项目工作时",work,"其他项目、未共享文件和私人问题默认不答。AI 处理问题可能产生模型用量。");
  const visibilityLabels={listed:"可申请加入",invitation:"只显示团队名",hidden:"隐藏项目组"};
  const visibilityNotes={
    listed:"同一局域网的人可见团队名和项目名，加入前双方都需核对号码。",
    invitation:"附近只能看到团队名，须通过一次性邀请加入。",
    hidden:"附近列表不显示这个项目组。新成员通过邀请加入，已有成员仍可连接。"
  };
  function visibilityField(picker){
    const note=muted(visibilityNotes[picker.value]);
    picker.onchange=()=>{note.textContent=visibilityNotes[picker.value]};
    return stack(field("附近可见",picker),note);
  }
  function createForm(){
    const work=select(Object.entries(workNames),"automatic");
    const name=entry("如 产品研发组","",24),p=entry("输入或使用现有项目",pickProject(),48),me=entry("同事看到的名字","",24);
    const nick=entry("选填，例如 小布","",24),visible=select(Object.entries(visibilityLabels),"listed");
    modal("在这台 Mac 上创建项目组",stack(field("团队名",name),field("工作项目",p),field("我的显示名",me),
      field("布洛名字",nick),visibilityField(visible),initialWork(work),text("这台 Mac 将托管团队，退出布洛或合盖会断开连接。")),
      [strong("创建并启动",()=>change("create",{name:name.value,project:p.value,display:me.value,work:work.value,broName:nick.value,visibility:visible.value}))]);
  }
  function joinForm(g){
    const nearby=g?.canApply, work=select(Object.entries(workNames),"automatic");
    const me=entry("同事看到的名字","",24),nick=entry("选填，例如 小布","",24);
    const hint=nearby?"提交后请与管理员核对双方屏幕上的号码。一致后确认加入。":"先复制管理员私发的整段邀请，再点下方按钮。布洛仅在点击时从本机剪贴板读取邀请。";
    modal(nearby?"申请加入 "+g.project:"用邀请加入",stack(g?lead(g.name,g.project):null,field("我的显示名",me),field("布洛名字",nick),
      initialWork(work),el("div","hint",hint)),
      [strong(nearby?"提交申请":"从剪贴板申请加入",()=>change(nearby?"applyNearby":"join",
        {display:me.value,broName:nick.value,id:g?.id||"",work:work.value}))]);
  }
  function nameForm(t){
    const nick=entry(t.me+"的布洛",t.nickname||"",24);
    const id=t.members.find(m=>m.mine)?.id;
    modal("给布洛起名",field("布洛名字",nick,"同组可见，留空恢复默认名字。你的姓名不会变。"),
      [strong("保存",()=>change("broName",{id,broName:nick.value},"布洛名字已更新"))]);
  }
  function visibilityForm(t){
    const visible=select(Object.entries(visibilityLabels),t.visibility||"invitation");
    modal("谁能在附近看到项目组",stack(visibilityField(visible),
      t.pending.some(r=>r.nearby)?text("关闭申请会取消未完成的附近申请。"):null),
      [strong("保存",()=>change("visibility",{id:t.id,visibility:visible.value},"可见范围已保存"))]);
  }
  function projectPage(n){
    heading(n,"从团队里勾选项目成员。未开通协作的项目只在本机可见。",strong("新建项目",()=>{
      const name=entry("项目名称","",48);
      modal("新建本机项目",field("项目名称",name,"新项目默认仅自己可见。"),[strong("创建",()=>change("project",{project:name.value},"项目已保存"))]);
    },"plus"));
    listing(n,[...data.projects].sort((a,b)=>Number(b.team)-Number(a.team)),p=>
      el("article","item",el("div","idIcon",icon("projects")),el("div","grow",
        row(el("h3","",p.name),badge(p.team?team().name:"仅本机",p.team?"on":"")),
        text((p.team?p.members+" 位成员 · ":"")+p.sessions+" 条会话 · "+p.notes+" 份知识")),
        row(p.team||team()?.admin?action(p.team?"成员":"添加成员",()=>membersForm(p),null,p.team?"ghost":"primary"):null,
          action("知识",()=>choose("knowledge","all",p.name)),action("记录",()=>choose("audit","all",p.name)))),
      "还没有项目");
  }
  function membersForm(p){
    const t=team();
    if(!t.id)return choose("team");
    if(!t.multiProject){
      if(p.team)return choose("team");
      return notify("请先更新团队主机上的布洛。");
    }
    const original=new Set(p.memberIDs||[]);
    const selected=new Set(others().filter(m=>original.has(m.id)).map(m=>m.id));
    const rows=stack();
    const enabled=t.admin&&t.connected;
    for(const m of t.members){
      const inProject=m.mine||original.has(m.id);
      if(!t.admin&&!inProject)continue;
      const [label,input]=check(m.name+(m.mine?"（我）":""),inProject);
      input.disabled=m.mine||!enabled;
      input.onchange=()=>{if(input.checked)selected.add(m.id);else selected.delete(m.id)};
      rows.append(spread(label,badge(m.online?"在线":"离线",m.online?"on":"")));
    }
    const save=()=>{
      if(!p.team&&!selected.size)return error("请先勾选一位同事。");
      return change("projectMembers",{project:p.name,members:[...selected].join(","),
        revision:p.revision||"",confirmed:true},"已更新「"+p.name+"」的项目成员",()=>{activeProject=p.name;draw(data)});
    };
    const buttons=[];
    if(p.team&&enabled)buttons.push(danger("停止项目协作",()=>confirmation("停止「"+p.name+"」的项目协作？",
      "全组将停止使用这个项目的协作和共享。团队身份、其他项目和各自的本机记录保留。","停止项目协作",
      ()=>change("stopProject",{project:p.name,revision:p.revision,confirmed:true},"已停止这个项目的协作"),true)));
    if(enabled&&others().length)buttons.push(strong("保存成员",save));
    if(p.team&&!t.admin&&t.connected)buttons.push(danger("退出项目",()=>confirmation("退出「"+p.name+"」？",
      "退出后停止该项目的共享与问答。你仍在团队中。","退出项目",()=>change("leaveProject",{project:p.name,revision:p.revision,confirmed:true},"已请求退出项目"),true)));
    modal(p.name+" · 项目成员",stack(
      text(!t.connected?"团队未连接。连接后即可管理成员。":!t.admin?"由团队管理员维护成员范围。":
        !others().length?"请先在团队页邀请一位同事。":"勾选团队同事加入这个项目，取消勾选只会把对方从本项目移出。"),
      rows,muted("离线成员在重连后同步。加入后能提问并使用本项目已共享给全组的知识，未授权的历史对话和文件保持私有。")),buttons);
  }
  function agentPage(n){
    heading(n,"你可以保留多个角色。与同事直接对话无需发布角色。",strong("新建 Agent",()=>agentForm(),"plus"));
    switchProject(n);
    listing(n,mine(),a=>el("article","item",el("div","idIcon",icon("agents")),
      el("div","grow",row(el("h3","",a.role),a.primary?badge("主助手"):null,a.published?badge("团队可见","on"):null,
         !a.enabled?badge("停用"):null),text(a.provider+(a.summary?" · "+a.summary:""))),
      row(action("编辑",()=>agentForm(a)),team().project&&a.enabled?action(a.published?"下架":"发布",()=>
         confirmation(a.published?"下架「"+a.role+"」？":"发布「"+a.role+"」？",
           a.published?"已绑定的角色授权会被撤销。仍可直接问你项目问题。":"本项目成员可见角色名称和简介，提问时沿用本项目工作范围。",
           a.published?"下架":"发布",()=>change("publish",{...projectScope(),id:a.id,version:a.version,enabled:!a.published}),a.published)):null)),
      "还没有自己的角色");
  }
  async function agentForm(a){
    const full=a?await get("agent",a.id):{};
    if(a&&a.version!==full.version)throw new Error("角色配置已更新，请先刷新。");
    const title=entry("如 后端研发",a?.role,48),summary=entry("负责的工作",a?.summary,240),
      engine=select([["codex","Codex"],["claude","Claude Code"],["antigravity","Antigravity"]],a?.providerID),
      skills=entry("用顿号隔开",full.skills,600),soul=area("这个角色怎样工作",full.soul,4,5000);
    const [on,enabled]=check("启用",a?.enabled??true),[star,primary]=check("设为主助手",!!a?.primary);
    if(a?.primary)primary.disabled=true;
    modal(a?"编辑我的 Agent":"新建 Agent",stack(field("角色名称",title),field("简介",summary),field("模型入口",engine,"使用本机已安装并登录的适配器。"),
      field("工作原则",soul),field("能力标签",skills),row(on,star),a?muted("修改角色内容会撤销与旧配置绑定的授权，需重新发布。"):null),
      [strong("保存",()=>change("agent",{id:a?.id,version:a?.version,title:title.value,summary:summary.value,provider:engine.value,
         skills:skills.value,soul:soul.value,enabled:enabled.checked,primary:primary.checked},"已保存 Agent"))]);
  }


  function notePage(n){
    heading(n,"文档先保存在我的 Mac。只有我选中的版本才可用于团队回答。",strong("写知识",()=>noteForm(),"plus"));
    listing(n,data.knowledge,a=>{
      const shared=data.grants.filter(g=>g.type==="share"&&g.active&&g.document===a.id);
      return el("article","item",el("div","idIcon",icon("note")),
        el("div","grow",row(el("h3","",a.title),shared.length?badge(shared.map(g=>g.recipient).join("、"),"on"):badge("仅自己")),
        text(a.project+" · "+asDate(a.updated)+" · "+a.length+" 字")),
        row(action("查看",()=>openNote(a.id)),a.shareable?strong(shared.length?"管理共享":"共享",()=>manageNoteShares(a.id)):null));
    },"这个项目还没有知识",{projects:true,emptyAction:action("写第一份知识",()=>noteForm())});
    n.append(el("div","foot",icon("refresh"),action("重新索引本机 Markdown 文档",()=>change("index",{},"已更新知识索引"),null,"plain")));
  }
  async function openNote(id){
    const doc=await get("note",id);
    const buttons=[];
    if(!doc.truncated&&doc.body.length<=12000)buttons.push(action("编辑",()=>noteForm(doc),"edit"));
    if(doc.shareable)buttons.push(strong(data.grants.some(g=>g.active&&g.document===id)?"管理共享":"共享给项目",()=>manageNoteShares(id),"grants"));
    modal(doc.title,stack(row(badge(doc.project),doc.shareable?null:badge("仅本机")),
      text(doc.body,"pre"),doc.truncated?text("这里只显示前 48,000 字，完整内容请在布洛中查看。"):null),buttons,"关闭");
  }
  function noteForm(doc){
    const title=entry("给这份知识起个名字",doc?.title),body=area("粘贴一段工作说明或写下刚刚确认的结论",doc?.body,10,12000);
    const p=select(data.projects.map(x=>[x.name,x.name]),doc?.project||pickProject());p.disabled=!!doc;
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
    if(!doc.shareable)throw new Error("只能共享本人在团队项目中的知识。");
    const enabled=data.grants.filter(g=>g.id!==previous?.id&&g.active&&g.type==="share"&&g.document===id);
    const access=current(doc.project);
    const options=others().filter(m=>(!access?.memberIDs||access.memberIDs.includes(m.id))&&!enabled.some(g=>g.member===m.id)).map(m=>[m.id,"只给 "+m.name]);
    if(!enabled.length)options.unshift(["all","项目全组 · "+doc.project]);
    if(!options.length)throw new Error("所有当前成员都已获得单独共享。");
    if(previous&&!options.some(([v])=>v===previous.member))throw new Error("成员已变化，请刷新。");
    const p=select(options,previous?.member||"all");
    const old=previous?await get("share",previous.id):null;
    const excerpt=area("在这里保留想共享的原文段落",old?.answer??(doc.body.length<=12000?doc.body:""),7,12000);
    const help=muted("全组包含以后经批准加入这个项目的成员。");
    p.onchange=()=>{help.textContent=p.value==="all"?"全组包含以后经批准加入这个项目的成员。":"只有选中的这位同事提问时，AI 才能使用这段知识。"};
    p.onchange();
    const confirmShare=async()=>{
      if(enabled.some(g=>g.member==="all"))return error("这份资料已向全组共享。请先撤销原共享，再调整范围。");
      if(enabled.length&&(p.value==="all"||enabled.some(g=>g.member===p.value)))return error("这份资料已经向所选同事共享，请先撤销原共享。");
      await change("share",{id,version:doc.version,member:p.value,excerpt:excerpt.value,previous:previous?.id},
        previous?"已更新共享范围。":"已共享选中的知识。");
    };
    modal("共享「"+doc.title+"」",stack(field("谁可以问",p),help,
      field("允许用来回答的原文",excerpt,"可删除首尾不想共享的内容，保留一段连续原文。"),
      doc.body.length>12000?el("details","source",el("summary","","查看原文并选取"),text(doc.body,"pre")):null,
      el("div","hint","由回答端 AI 判断是否需要这段知识，可能交给所选模型处理。仅限本次版本，修改后自动失效。")),
      [...(previous?[danger("撤销共享",()=>revoke(previous))]:[]),strong(previous?"保存共享":"确认共享",confirmShare,"grants")]);
  }
  const workNames={automatic:"AI 直接答",review:"我确认后发",manual:"我来回复"};
  function policyForm(){
    const policy=team().policy;
    const work=select(Object.entries(workNames),policy.work);
    const limits=[["deny","不回答"],["ask","只转给我"]];
    const other=select(limits,policy.other),files=select(limits,policy.files),personal=select(limits,policy.personal);
    const scope=area("例如，负责练习系统的作答、提交与错题回顾。",policy.purpose,3,600);
    modal(team().project+" · 回答范围",stack(
      field("本项目的工作问题",work,"直接答可使用你主动共享的项目资料，不自动读取历史聊天。"),
      field("项目职责 · 可不填",scope,"用一句话说明团队负责什么，帮助 AI 判断提问范围。"),
      el("div","boundary",field("其他项目的事务",other),field("未共享的文件或文件夹",files),field("私人问题",personal)),
      text("「只转给我」仅让你手动决定是否回复，不会授权 AI 打开其他项目、文件或私人资料。"),
      muted("模型会先判断问题和已授权的目录，可能产生用量。判断不清时交给你，索取凭据或越权的请求不自动答。")),
      [strong("保存范围",()=>change("policy",{...projectScope(),work:work.value,purpose:scope.value,other:other.value,files:files.value,
        personal:personal.value},"已更新项目范围"))]);
  }
  function grantPage(n){
    const t=team(),p=t.policy;
    heading(n,"当前项目的同事可以讨论工作。由你决定回答方式和可用资料。",
      t.project?strong("选择知识",()=>choose("knowledge","all",t.project),"plus"):null);
    switchProject(n);
    if(t.project){
      const bar=el("section","policy",spread(lead(t.project,t.paused?"暂停接收中":workNames[p.work]+" · "+(mine().find(a=>a.primary)?.role||"主助手")),action("调整范围",policyForm,"settings")));
      const reason=[["其他项目",p.other],["未共享文件",p.files],["个人隐私",p.personal]];
      bar.append(el("div","policies",...reason.map(([x,v])=>spread(text(x),badge(v==="deny"?"不回答":"只转给我")))));
      if(p.purpose)bar.append(text(p.purpose));
      bar.append(toggle("接收团队提问",t.paused?"已暂停，保留有效共享。":"关闭后会停止待处理问题。",!t.paused,v=>
        v?change("pause",{enabled:false}):confirmation("暂停接收提问？","正在进行的咨询会停止。","暂停接收",()=>change("pause",{enabled:true}))));
      n.append(bar);
    }else if(!t.id)n.append(el("div","nudge",lead("尚未加入团队","本机授权不会自动变成团队共享。"),action("前往团队",()=>choose("team"))));
    tabs(n,[["all","团队共享"],["local","本机授权"],["old","已失效"]]);
    const rows=data.grants.filter(g=>group==="old"?!g.active:g.active&&(group==="local"?g.type==="local":g.type!=="local"&&g.project===t.project));
    listing(n,rows,g=>el("article","item",el("div","idIcon",icon("grants")),el("div","grow",
       row(el("h3","",g.title),badge(g.type==="share"?"知识":g.type==="rule"?"旧版授权":"本机")),
       text(g.project+" · "+g.recipient+" · "+(g.active?g.level:g.reason||"已失效"))),
       row(action("详情",()=>grantDetail(g)),g.active?danger("撤销",()=>revoke(g)):null)),
       group==="all"?"目前没有共享知识":group==="local"?"没有本机授权":"暂无失效记录",{projects:group!=="all"});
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
      const line=[a.project,a.status,incoming?(a.read?"用过资料 · "+a.source:"未用正文"):a.method].filter(Boolean).join(" · ");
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
    const body=stack(row(badge(v.project),badge(v.status),muted(asDate(a.date))),info(incoming?"收到的问题":"发出的问题",v.question));
    if(incoming){
      if(v.scope)body.append(info("范围判断",v.scope));
      if(v.catalog?.length)body.append(el("details","source",el("summary","",icon("arrow"),"模型可见的目录标题 · "+v.catalog.length),text(v.catalog.join("\n"),"pre")));
      body.append(v.material?el("details","source",el("summary","",icon("arrow"),"本次使用的正文 · "+v.source),text(v.material,"pre")):
        text("本次未使用知识正文。"));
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
    const t=team();
    heading(n,"本机个人设置和团队连接。");
    switchProject(n);
    if(t.id){
      n.append(el("section","policy",spread(lead(t.me,t.name+" · "+t.project+" · "+(t.admin?"管理员":"成员")),
        badge(t.connected?"在线":"离线",t.connected?"on":"")),t.admin?muted("本机托管 · "+t.endpoint):null,
        spread(lead("我的布洛",t.broName||t.me+"的布洛"),action("改名",()=>nameForm(t),"edit")),
        t.admin?spread(lead("附近可见",visibilityLabels[t.visibility||"invitation"]),action("更改可见范围",()=>visibilityForm(t))):null,
        t.project?toggle("允许我的 AI 主动咨询团队","只发送当前项目的独立问题。关闭后须明确点名。",t.autoConsult,
          v=>v?confirmation("允许自动咨询？","模型可以向这个项目中的可用助手发送独立子问题。你可以在读取记录核对。","允许",()=>change("auto",{...projectScope(),enabled:true})):change("auto",{...projectScope(),enabled:false})):null,
        toggle(t.admin?"托管团队服务":"连接团队",t.admin?"停止服务会让全组断开，保留成员和配对。":"断开后暂停提问与回答。",t.connected||t.busy,
          v=>v?change("network",{enabled:true}):confirmation(t.admin?"停止全组服务？":"断开连接？","未送达的咨询会取消。","确定",()=>change("network",{enabled:false}),true)),
        t.project?spread(lead("我能回答的范围",t.project+" · 项目资料、私人内容和其他项目。"),action("设置范围",policyForm)):null));
      if(t.admin&&others().length){
        n.append(el("h2","section-title","成员管理"));
        for(const m of others())n.append(el("div","item",avatar(m.name,m.id),lead(m.name,m.online?"在线":"离线"),
          danger("从团队移除",()=>confirmation("从团队移除 "+m.name+"？","将移出全部项目。旧配对将失效，再次加入需要新邀请。","从团队移除",()=>change("remove",{id:m.id,confirmed:true}),true))));
      }
    }else n.append(el("div","item",lead("还没有连接团队","加入团队后可以调整项目范围。"),action("前往团队",()=>choose("team"))));
    n.append(el("h2","section-title","这台 Mac"),
      el("div","item",lead("允许 Codex 连接","已记住本机授权。关闭后停止插件咨询，团队连接单独保留。"),
      action("关闭连接",()=>confirmation("关闭 Codex 连接？","再次使用时，需要重新确认。","关闭连接",()=>change("disconnect")))),
      el("div","item",lead("布洛","版本 %%VERSION%% · 本机工作区"),action("打开客户端",()=>openNative("team"),"open")));
    if(t.id){
      const label=t.admin?"解散团队":"退出团队";
      n.append(danger(label,()=>{
        const value=entry("输入完整团队名称");
        modal(label,stack(text((t.admin?"全组成员的配对都会失效。":"将移除本机配对。")+"已发出的内容无法收回。"),
          field("输入「"+t.name+"」确认",value)),[danger("确认"+label,()=>change("leave",{id:t.id,confirmation:value.value},"已处理",()=>choose("team")))]);
      }));
    }
  }
  const isBusy=()=>!!dialog||saving||connecting||!!document.activeElement?.matches("input,select,textarea");
  return {page,connect,before,reset,busy:isBusy,watch:()=>data?.managed&&!isBusy()&&
       (pageKey!=="audit"||data.audit.length<=80)};
})();
if(data)draw(data);
