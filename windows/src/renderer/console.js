'use strict';

let preferences='alerts';
const expanded=new Set();
const quick=window.location?.search==='?panel=1';
function button(text,cmd,args={},cls='') {
  return `<button type="button" class="ctl ${cls}" data-cmd="${cmd}" data-p="${esc(JSON.stringify(args))}">${esc(text)}</button>`;
}
function options(items,selected) {
  return items.map(x=>`<option value="${esc(x.id)}" ${x.id===selected?'selected':''}>${esc(x.name)}</option>`).join('');
}
function box(title,end,content) {
  return `<section class="box"><header>${esc(title)}<span class="push">${end||''}</span></header><div class="pad">${content}</div></section>`;
}
function bar(n,total) {
  return `<span class="meter"><i style="width:${Math.min(100,100*(n||0)/(total||1))}%"></i></span><b class="green">${n??'—'}/${total??'—'}</b>`;
}
function targetPicker() {
  if (!state.instances.length) return '';
  return `<label class="pick"><b class="green">◎</b><select data-action="select-target" aria-label="切换监控目标">
    ${state.targetLost?'<option value="" selected disabled>重新选择目标</option>':''}
    ${options(state.instances,state.selectedInstanceId)}</select></label>`;
}
function controls(i) {
  if (state.busyInstanceIds.includes(i.id)) return '处理中…';
  const id=i.id;
  if (i.state==='stopped') return button('无卡','power',{id,mode:'cpu'},'blue')+button('▶ 开机','power',{id,mode:'gpu'},'go');
  if (i.state!=='running') return esc(i.stateLabel);
  return (i.jupyterDomain?button('Jupyter','jupyter',{url:jupyterUrl(i.jupyterDomain)}):'')+
    button('■ 关机','power',{id,mode:'off'},'red');
}
function localInstances(pro) {
  const g=state.market.active;
  return state.instances.filter(i=>i.isPro===pro && (pro && g.center?g.center===i.dataCenter:g.signs.includes(i.regionSign)));
}
function instanceRows(pro) {
  return localInstances(pro).map(i=>{
    const selected=i.id===state.selectedInstanceId, stock=selected?state.stock:null;
    const n=stock?.idleGPUs??i.homeIdle, total=stock?.totalGPUs??i.homeTotal;
    const status=i.isNoCardMode?'无卡运行':i.state==='running'?'运行中':n>=i.gpuCount?'本机有 '+n+' 张空卡 · 可直接开机':i.stateLabel;
    return `<div class="line machine ${selected?'chosen':''}">
      <button class="machineName" data-cmd="select" data-p="${esc(JSON.stringify({id:i.id}))}" title="选为监控目标">
      <span class="green">${selected?'◎':'○'}</span><span>${esc(i.name)}<small>${esc(i.gpuName)} ×${i.gpuCount} ${i.isNoCardMode?' · 无卡':''}</small></span></button>
      ${!pro && total?bar(n,total):''}<span class="${i.isNoCardMode?'sky':n>=i.gpuCount?'green':''}">${esc(status)}</span>
      <div class="line push">${pro && i.state==='stopped'?button('克隆 Pro…','cloneNow',{source:i.id}):''}${controls(i)}</div></div>`;
  }).join('');
}
function rules(pro) {
  const m=state.market,g=m.active;
  const rows=pro?m.proTypes:m.rows;
  const rules=m.rules.filter(r=>r.pro===pro && g.signs.includes(r.region));
  const sources=localInstances(pro).filter(i=>i.state==='stopped');
  const source=sources.find(i=>i.id===m.sources[g.id+pro])||sources[0];
  const head=pro?'Pro 资源池通知 / 自动克隆 / 自动创建':'普通资源池通知 · '+g.name;
  const chips=rules.map(r=>{
    const row=rows?.find(x=>x.name===r.name);
    return `<div class="line rule"><b class="${r.ready?'green':''}">${r.ready?'●':'○'} ${esc(r.name)}</b>
      <select aria-label="最低空闲卡数" data-min="${r.id}" ${r.task?'disabled':''}>${options([1,2,4,8].map(id=>({id,name:'≥'+id+' 卡'})),r.min)}</select>
      ${r.task?esc(r.task)+button('停止任务','cancel',{id:r.id},'red'):
        (source?button('克隆','configure',{id:r.id,source:source.id}):'')+button('创建','configure',{id:r.id})+
        `<small class="${r.ready?'green':''}">${!row?'待同步':row.idle?'现有 '+row.idle+' 张':'暂无'}</small>`+button('×','remove',{id:r.id})}</div>`;
  }).join('');
  const content=`<div class="line">${pro?'<b>'+head+'</b>':''}
    ${source?`克隆源 <select class="source" data-source="${pro}">${options(sources.map(i=>({id:i.id,name:i.name+' · '+i.gpuName+' · '+i.shortID})),source.id)}</select><small>多个型号互为候选，只克隆一台</small>`:''}</div>
    <div class="line">${chips || '选择型号后，出现符合条件的空卡时提醒一次。'}</div>
    <div class="line"><select aria-label="添加型号" data-add="${pro}"><option value="">＋ 添加${pro?' Pro':''} 型号</option>
    ${options((rows||[]).map(x=>({id:x.name,name:x.name+' · '+x.idle+' 张'})))}</select>
    ${pro?button('刷新型号','refresh'):`<input id="custom-model" placeholder="输入型号名后回车添加" maxlength="100"><small>也可在下方点铃铛添加</small>`}</div>`;
  return pro?content:box(head,rules.length+' 条规则',content);
}
function inventory() {
  const m=state.market,g=m.active,rows=m.rows||[];
  const source=localInstances(false).filter(i=>i.state==='stopped');
  const cards=(source.find(i=>i.id===m.sources[g.id+false])||source[0])?.gpuCount||1;
  const stats=rows.reduce((n,r)=>n+r.idle,0)+' 张 · '+rows.filter(r=>r.idle).length+' 可用型号';
  return box('本区空闲显卡 · 普通资源池 · '+g.name, stats+(m.time?' · 更新于 '+new Date(m.time).toLocaleTimeString('zh-CN',{hour12:false}):''),
    (m.error?`<p class="gold">${esc(m.error)}</p>`:'')+(rows.length?`<table><thead><tr><th>型号</th><th>空闲卡</th><th>台数</th><th>单机最多</th><th>最低价</th><th>克隆 ≥${cards} 卡</th><th>通知</th></tr></thead><tbody>
    ${rows.map(r=>{
      const on=m.rules.some(x=>g.signs.includes(x.region)&&!x.pro&&x.name===r.name);
      const open=expanded.has(r.name);
      const label=(r.idle?(open?'▾  ':'▸  '):'    ')+r.name;
      return `<tr><td>${button(label,'expand',{name:r.name},'bare')}</td><td class="${r.idle?'green':''}">${r.idle}</td><td>${r.hosts}</td>
        <td>${r.maxIdle}</td><td>${r.price?'¥'+r.price.toFixed(2)+'/h':'—'}</td>
        <td class="${r.maxIdle>=cards?'green':''}">${r.maxIdle>=cards?'✓ 可克隆':r.idle?'单机不足':'暂无空卡'}</td>
        <td>${button(on?'🔔':'通知','rule',{name:r.name,toggle:true},'bare bell '+(on?'on':'')).replace('>通知<','>'+icon('bell')+'<').replace('<button','<button aria-label="'+(on?'取消订阅':'订阅')+'"')}</td></tr>
        ${open?(m.hosts||[]).filter(h=>h.name===r.name).map(h=>`<tr class="host"><td>↳ ${esc(h.alias)}</td><td>${h.idle}/${h.total||'—'}</td><td colspan="2">CUDA ${h.cuda||'—'}</td><td colspan="3">${h.price?'¥'+h.price+'/h':'—'}</td></tr>`).join(''):''}`;
    }).join('')}</tbody></table>`:m.loading?'正在扫描这个区域的空闲显卡…':'暂无库存数据'));
}
function regionCard() {
  const m=state.market,g=m?.active;
  if (!g) return '<p>正在同步区域列表…</p>';
  const normal=localInstances(false),pro=localInstances(true);
  const pinned=m.groups.filter(r=>state.instances.some(i=>r.signs.includes(i.regionSign) || (i.isPro && i.dataCenter===r.center)) ||
    r.id===g.id || m.rules.some(x=>r.signs.includes(x.region)));
  return `<div class="line">当前浏览 · ${esc(g.name)} · 普通实例资源池　 监控目标 · ${esc(state.selectedInstance?.displayRegion||'—')} · ${esc(state.selectedInstance?.name||'—')}
    ${m.home!==g.id?button('回到监控目标所在区','region',{id:m.home}):''}</div>
    <div class="line tabs">区域 ${pinned.map(r=>{
      const items=state.instances.filter(i=>r.signs.includes(i.regionSign)|| (i.isPro&&r.center===i.dataCenter));
      return button(r.name+'  '+(items.filter(x=>x.state==='stopped').length?'◆'+items.filter(x=>x.state==='stopped').length:'')+
        (items.some(x=>x.state==='running')?' ▸'+items.filter(x=>x.state==='running').length:''),'region',{id:r.id},g.id===r.id?'current':'');
    }).join('')}<select data-region><option value="">＋ 其他区</option>${options(m.groups)}</select></div>
    ${box('本区我的普通实例',normal.length+' 台',instanceRows(false)||'你在这个区没有普通实例。添加型号通知后，可以设置有卡时自动创建。')}
    ${g.center && (pro.length || m.proTypes?.length || ['westDC3','beijingDC2'].includes(g.center))?
      box(pro.length?'本区我的 Pro 实例 · 独立资源池':'Pro 资源池 · 自动抢卡',pro.length?pro.length+' 台':'数据中心 '+esc(g.center),
        '<p>Pro 库存按数据中心查询，与下方普通资源池独立。选择型号后可设置提醒、自动创建或克隆。</p>'+instanceRows(true)+rules(true)):''}
    ${rules(false)}${inventory()}
    ${m.ledger?.length?box('订单记录','请先到 AutoDL 核对',m.ledger.map(l=>`<div class="line">${esc(l.description)} · ${esc(l.status)} ${button('已核对','ack',{id:l.id})}</div>`).join('')):''}
    ${m.rules.some(r=>r.task && !g.signs.includes(r.region))?box('其他区域正在守候的任务','',m.rules.filter(r=>r.task && !g.signs.includes(r.region)).map(r=>esc(r.task)+button('停止任务','cancel',{id:r.id})).join('<br>')):''}`;
}
function dashboardView() {
  const i=state.selectedInstance,s=state.stock,b=state.balance;
  return `<div class="desk">
    <div class="line"><h1>监控台</h1>${targetPicker()}<div class="line push"><span class="balance">余额　<b>${b?.formattedAvailable||'—'}</b></span>
    <button class="ctl" data-action="toggle-monitoring">${state.monitoringPaused?'▶ 恢复监控':'Ⅱ 暂停监控'}</button>${button('↻','refresh')}</div></div>
    <div class="sub">$ watch --interval ${state.pollInterval}s　 # 同步于 ${esc(state.lastUpdatedLabel)}</div>
    ${state.lastError?'<p class="gold">'+esc(state.lastError)+'</p>':''}
    ${state.proStale?'<p class="gold">Pro 实例状态已过期，自动开机暂停，等待恢复同步</p>':''}
    ${box('监控目标',i?'● '+esc(i.stateLabel):'',i?`<div class="line hero">
      <div class="metric"><strong class="${s?.idleGPUs?'green':''}">${s?.idleGPUs??'—'}</strong><br>/ ${s?.totalGPUs??'—'} 卡空闲</div>
      <div><h2 class="${s?.idleGPUs?'green':''}">${esc(state.availabilityHeadline)}</h2>
      ${esc([i.name,i.gpuName+' ×'+i.gpuCount,i.displayRegion,(i.isPro?'数据中心 ':'主机 ')+i.machineLabel].join(' · '))}
      <div class="line">${bar(s?.idleGPUs,s?.totalGPUs)}</div><small>${esc(state.availabilityCaption)}</small>
      <div>内存 ${esc(i.memoryFreeLabel)} · 存储 ${esc(i.storageFreeLabel)} 剩余</div></div></div>`:
      (state.targetLost?'监控目标已消失，请重新选择。':'暂无实例，可在下方选择区域与型号。'))}
    ${regionCard()}
    <div class="line bottom">轮询 <b class="sky">${state.pollInterval}s</b>　余额 <b class="green">${b?.formattedAvailable||'—'}</b>　通知 ${state.notificationsSupported?'可用':'待授权'}　凭证 本机
    <button data-action="nav" data-section="settings" class="push">设置 →</button></div>
    ${box('实时动态',state.activityCount+' 条',state.activity.map(x=>`<div class="log">${esc(x.time)}　<span class="green">›</span> <b>${esc(x.title)}</b>　${esc(x.detail)}</div>`).join('')||'暂无动态')}
  </div>`;
}

function monitoringCard() {
  const b=state.balance;
  return `<div class="columns"><div>${box('检查频率','',`<div class="line equal">${state.pollIntervals.map(n=>
    `<button class="ctl ${state.pollInterval===n?'go':''}" data-action="set-poll-interval" data-seconds="${n}" aria-pressed="${state.pollInterval===n}">${n} 秒</button>`).join('')}</div>`)}
    ${box('通知权限',state.notificationsSupported?'可用':'待授权',`<h3>空闲卡与自动开机提醒</h3>
    <p>关闭自动开机时，目标主机出现空闲卡就会提醒。自动开机成功和余额不足时也会通知。请保持「AutoDL监控器」运行。</p>
    <button class="ctl" data-action="test-notification">发送测试</button>`)}</div>
    <div>${box('账户余额',state.isLowBalance?'余额不足':'',`<h1>${b?.formattedAvailable||'—'}</h1>
    <p>现金余额　${b?.formattedCash||'—'}<br>代金券　　${b?.formattedVoucher||'—'}<br>冻结金额　${b?.formattedBlocked||'—'}</p>
    <b>余额不足提醒阈值</b><div class="line equal">${[10,20,50,100].map(n=>button('¥'+n,'low',{n},state.lowBalanceThreshold===n?'warn':'')).join('')}</div>
    <div class="line"><input type="number" min="1" max="10000" id="low-balance-input" value="${state.lowBalanceThreshold}"><button data-action="save-low-balance" class="ctl">保存</button>
    ${button('刷新余额','refresh')}</div><p>余额低于阈值时提醒一次。余额恢复后，下次低于阈值会再次提醒。</p>`)}</div></div>`;
}
function accountCard() {
  return box('账号 ('+state.accounts.length+')','',state.accounts.map(a=>`<div class="line profile">
    ${button(a.name+' ✎','edit',{id:a.id,name:a.name},'bare')} ${a.sub?'子账号':''} · ${a.count} 台实例 · 余额 ${a.balance||'—'}
    <div class="push">${a.id===state.account?'<b class="green">当前查看</b>':button(a.phase==='signedIn'?'切换':'重新登录','switch',{id:a.id},'blue')}　
    ${button('删除','remove-account',{id:a.id},'red')}</div></div>`).join('')+
    `<div class="line">${button('＋ 添加账号','add',{},'go')}${button('Token 登录','token')}<small class="push">凭证仅保存在本机</small></div>`);
}
function settingsView() {
  return `<div class="desk"><div class="line"><h1>设置</h1><span class="green">● 本地运行</span></div><p>调整检查节奏、通知方式与账户连接。</p>
    <div class="prefs"><div class="box side">${[['accounts','账号','登录 · 多账号'],['alerts','提醒','轮询 · 余额 · 通知'],['appearance','外观','字号']].map(([id,n,sub])=>
      `<button data-pref="${id}" class="${preferences===id?'chosen':''}">${n}<small>${sub}</small></button>`).join('')}</div>
    <div>${preferences==='alerts'?monitoringCard():preferences==='accounts'?accountCard():
      box('界面字号','',`<div class="line">全局字号 ${[85,90,95,100,105,110,115,120,125,130].map(value=>button(value+'%','scale',{value},state.scale===value?'go':'')).join('')}</div>`)}</div></div></div>`;
}
function panelView() {
  const i=state.selectedInstance, m=state.market, s=state.stock;
  return `<div class="desk"><div class="line"><b>AutoDL监控器</b><span class="push">${button('↻','refresh')} ${button('打开监控台 ↗','open')}</span></div>
  ${box(state.runningCount+' / '+state.instances.length+' 台运行中',state.balance?.formattedAvailable||'—',i?
    `<b>${esc(i.name)} · ${esc(i.stateLabel)}</b><p>${esc(i.gpuName)} ×${i.gpuCount} · ${esc(i.displayRegion)}</p><div class="line">${bar(s?.idleGPUs,s?.totalGPUs)}</div>
    <b class="green">${esc(state.availabilityHeadline)}</b>`:'请选择监控目标')}
  ${box('本区 · '+(m.homeName||'—'),(m.homeRows||[]).reduce((a,r)=>a+r.idle,0)+' 张空闲',
    m.rules.map(r=>'🔔 '+esc(m.groups.find(g=>g.signs.includes(r.region))?.name||'')+' '+esc(r.name)+' · '+(r.ready?'有卡':'等待中')).join('<br>')||'暂无提醒规则')}
  切换监控目标 <div class="line">${targetPicker()}</div>
  <div class="line">自动开机 ${button(state.autoStartEnabled?'已开启':'已关闭','auto',{value:!state.autoStartEnabled},state.autoStartEnabled?'go':'')}</div>
  <div class="line">${i?controls(i):''}<button class="ctl" data-action="open-console">控制台</button></div>
  <div class="line">${button('退出','quit')} v${esc(state.version)}</div></div>`;
}
function accountPicker() {
  const el=document.getElementById('profile');
  if (!el || !state.accounts || el.contains(document.activeElement)) return;
  el.innerHTML=`<div><select data-switch>${options(state.accounts,state.account)}</select><small>● 余额 ${state.balance?.formattedAvailable||'—'}</small></div><button data-pref="accounts">⚙</button>`;
}
async function send(cmd,p={}) {
  const result=await window.hunao.command(state.account,cmd,p);
  if (result?.error) {
    showToast({kind:'error',title:'操作未完成',message:result.error});
    return null;
  }
  return result;
}
function modal(title,html,submit) {
  const el=document.createElement('dialog');
  el.innerHTML=`<form class="desk"><h2>${esc(title)}</h2>${html}<div class="line"><button type="button" class="ctl" id="back">取消</button><button type="submit" class="ctl go">继续</button></div></form>`;
  document.body.append(el);
  el.querySelector('#back').onclick=()=>el.close();
  el.onclose=()=>el.remove();
  el.querySelector('form').onsubmit=ev=>{
    ev.preventDefault();
    const values=Object.fromEntries(new FormData(ev.target));
    el.close();
    submit(values);
  };
  el.showModal();
}
async function configure(p) {
  const account=state.account;
  const d=await send('options',p);
  if (!d || state.account!==account) return;
  modal(p.source?'确认克隆配置':'确认创建配置',
    (d.specs.length?`<label>GPU 规格<select name="spec">${options(d.specs)}</select></label>`:'')+
    (p.source?`<p>沿用源实例的 ${d.cards} 张卡，${d.specs.length?'系统盘':'数据盘扩容'} ${d.disk} GB。</p>`:
    `<label>镜像<select name="image">${options(d.images)}</select></label>
    <label>GPU 卡数<input name="cards" type="number" value="1" min="1" max="8" required></label>
    <label>${d.specs.length?'系统盘':'数据盘'}扩容（GB）<input name="extra" type="number" value="0" min="0" max="500" required></label>`)+
    '<p class="gold">会创建按量计费的新实例。下一步将再次确认费用及配置。</p>',
    f=>send('arm',{draft:d.draft,image:f.image,cards:+f.cards,extra:+f.extra,spec:+f.spec}));
}
function desktopClick(event) {
  const el=event.target.closest('[data-cmd],[data-pref]');
  if (!el) return;
  if (el.dataset.pref) { preferences=el.dataset.pref; navigate('settings'); return; }
  const cmd=el.dataset.cmd,p=JSON.parse(el.dataset.p||'{}');
  if (cmd==='refresh') return window.hunao.refresh();
  if (cmd==='jupyter') return openJupyter(p.url);
  if (cmd==='low') return window.hunao.setLowBalanceThreshold(p.n);
  if (cmd==='expand') {
    if (expanded.has(p.name)) expanded.delete(p.name); else expanded.add(p.name);
    return renderView();
  }
  if (cmd==='configure') return configure(p);
  if (cmd==='cloneNow') return modal('选择 Pro 型号',`<select required name="name">${options((state.market.proTypes||[]).map(x=>({id:x.name,name:x.name+' · '+x.idle+' 张空闲'})))}</select>`,f=>configure({...p,manual:true,name:f.name}));
  if (cmd==='edit') return modal('账号名称',`<input name="name" required maxlength="24" value="${esc(p.name)}">`,f=>send('rename',{id:p.id,name:f.name}));
  if (cmd==='token') return modal('添加账号','<input type="password" autocomplete="off" name="token" required placeholder="AutoDL Token">',f=>send('token-add',f));
  return send(cmd,p);
}
function desktopChange({target:t}) {
  const d=t.dataset;
  if (d.switch!=null) send('switch',{id:t.value});
  if (d.region!=null && t.value) send('region',{id:t.value});
  if (d.min) send('min',{id:d.min,min:+t.value});
  if (d.source!=null) send('source',{id:t.value,pro:d.source==='true'});
  if (d.add!=null && t.value) send('rule',{name:t.value,pro:d.add==='true'});
  if (t.tagName==='SELECT') t.blur();
}
document.addEventListener('click',desktopClick);
document.addEventListener('change',desktopChange);
document.addEventListener('keydown',ev=>{
  if (ev.key==='Enter' && ev.target.id==='custom-model' && ev.target.value.trim()) {
    send('rule',{name:ev.target.value});
    ev.target.value='';
    ev.target.blur();
  }
});
