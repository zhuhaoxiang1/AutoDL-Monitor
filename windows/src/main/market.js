'use strict';

const { randomUUID } = require('crypto');
const { AutoDLAPI, userMessage } = require('./api');
const { GIB, instanceState } = require('./models');
const { prepare, findHost, check, specs, images, sourceFor, matches, centers } = require('./orders');
const label = name => String(name).trim().replace(/^nvidia\s+/i,'').toLowerCase();
function regions(raw, instances) {
  const list = [];
  function add(sign,name,center) {
    if (!sign || list.some(r=>r.signs.includes(sign))) return;
    const group = list.find(r=>name && r.name===name);
    if (group) { group.signs.push(sign); group.center ||= center; }
    else list.push({id:sign,name:name||sign,signs:[sign],center});
  }
  for (const r of raw) if (r.visible!==false) add(r.region_sign,r.region_name,r.data_center);
  for (const i of instances) {
    if (i.isPro && list.some(r=>r.center && i.dataCenter===r.center)) continue;
    add(i.regionSign || i.dataCenter,i.regionName,i.dataCenter);
  }
  return list;
}

class Market {
  constructor(e) {
    this.e = e;
    this.catalog = [];
    this.cache = new Map();
    this.seen = new Set();
    this.running = new Set();
    this.data = e.demoMode ? {} : e.store.data;
    this.data.rules ||= [];
    this.data.ledger ||= [];
    this.data.sources ||= {};
    if (e.demoMode) this.demo();
  }
  get groups() { return regions(this.catalog,this.e.instances); }
  get home() {
    const i = this.e.selectedInstance;
    return this.groups.find(r=>r.signs.includes(i?.regionSign) || (i?.isPro && r.center===i.dataCenter)) || this.groups[0];
  }
  get active() { return this.groups.find(r=>r.id===this.tab) || this.home; }
  api() { return new AutoDLAPI(this.e.token,this.e.sub); }
  save() { return this.e.demoMode || this.e.store.save(); }
  reset() {
    this.cache.clear();
    this.seen.clear();
    this.draft = this.tab = null;
    clearTimeout(this.timer);
  }
  view() {
    const g = this.active;
    return {groups:this.groups, active:g, home:this.home?.id, homeName:this.home?.name, homeRows:this.cache.get(this.home?.id)?.rows, sources:this.data.sources,
      ...this.cache.get(g?.id), loading:this.running.has(g?.id),
      rules:this.data.rules.map(({job,...r})=>({...r,task:job?.description,source:job?.source,ready:this.seen.has(r.id)})),
      ledger:this.data.ledger, sending:this.sending};
  }
  sync(force=false) {
    const e=this.e, sid=e.sessionId;
    if (!e.isCurrent(sid) || e.demoMode || (!force && e.monitoringPaused)) return;
    if (!this.fetching && !this.catalog.length && (force || Date.now()>(this.retry||0))) {
      this.fetching = true;
      this.api().request('GET','/common').then(({data})=>{
        if (e.isCurrent(sid) && Array.isArray(data?.region_list)) this.catalog=data.region_list;
      }).catch(()=>{}).finally(()=>{
        this.fetching=false;
        this.retry=Date.now()+60000;
        if (e.isCurrent(sid)) { e.emitState(); this.sync(); }
      });
    }
    for (const group of this.groups) {
      const rules = this.data.rules.filter(r=>group.signs.includes(r.region));
      const armed = rules.some(r=>r.job);
      if (!rules.length && group.id!==this.active?.id && group.id!==this.home?.id) continue;
      if (!force && Date.now()-(this.cache.get(group.id)?.time||0)<(armed?1000:25000)) continue;
      if (!this.running.has(group.id)) void this.scan(group,sid);
    }
    clearTimeout(this.timer);
    if (!e.monitoringPaused && this.data.rules.some(r=>r.job)) this.timer=setTimeout(()=>this.sync(),1100);
  }
  async scan(group,sid) {
    const e=this.e, api=this.api(), hosts=[], id=group.id;
    this.running.add(id);
    const needsPro = group.center && (centers.includes(group.center) || e.instances.some(i=>i.isPro && i.dataCenter===group.center));
    try {
      const [normal,pro] = await Promise.allSettled([
        api.fetchRegionStock({regionSign:id,chargeType:'payg'},group.signs,hosts),
        needsPro ? api.proTypes(group.center) : [],
      ]);
      if (!e.isCurrent(sid)) return;
      const rows=normal.value || [], proTypes=pro.value || [];
      this.cache.set(id,{time:Date.now(),rows,hosts:normal.value?hosts:[],proTypes,
        error:[normal,pro].filter(x=>x.reason).map(x=>userMessage(x.reason)).join(' · ')});
      if (e.monitoringPaused) return;
      for (const rule of this.data.rules.filter(r=>group.signs.includes(r.region))) {
        if (!(rule.pro ? pro.value : normal.value)) continue;
        const row=(rule.pro?proTypes:rows).find(i=>label(i.name)===label(rule.name));
        if (!row || (rule.pro?row.idle:row.maxIdle)<rule.min) { this.seen.delete(rule.id); continue; }
        if (!this.seen.has(rule.id)) {
          this.seen.add(rule.id);
          this.report('发现空闲显卡',`${group.name} · ${rule.pro?'Pro ':''}${row.name} 空闲 ${row.idle} 张`);
        }
        const job=rule.job;
        if (!job || (job.pro && job.center!==group.center) || (rule.pro && row.idle<job.cards)) continue;
        const host=rule.pro?null:findHost(hosts,job);
        if (rule.pro || host) void this.order(rule,host);
      }
    } finally {
      this.running.delete(id);
      if (e.isCurrent(sid)) e.emitState();
    }
  }
  report(title,body,kind='info') {
    this.e.addActivity(kind,title,body);
    this.e.emitToast(kind,title,body);
    this.e.notifyHook({title,body,tag:'market-'+Date.now()});
  }
  async order(rule,host) {
    const e=this.e, sid=e.sessionId, job=rule.job, src=job.source;
    const allowed=()=>e.isCurrent(sid) && !e.monitoringPaused && rule.job===job && this.data.rules.includes(rule)
      && (!src || (instanceState(e.instances.find(i=>i.id===src)?.rawStatus)==='stopped' && (!job.pro || !e.proStale)));
    if (this.sending || e.demoMode || !allowed() || Date.now()-(this.data.lastOrder||0)<60000 ||
      (src && (this.data.ledger.some(l=>l.source===src) || !e.claimInstance(sid,src)))) return;
    this.sending=true;
    const api=this.api();
    let record;
    try {
      const {path,body}=await prepare(api,job,host);
      if (!allowed()) return;
      // Consume consent before POST, including every competing model for this clone source.
      for (const r of this.data.rules) if (r===rule || (src && r.job?.source===src)) delete r.job;
      this.data.lastOrder=Date.now();
      record={id:randomUUID(),source:src,description:job.description,status:'结果待核对'};
      this.data.ledger.push(record);
      if (job.manual) this.data.rules=this.data.rules.filter(r=>r!==rule);
      if (!this.save()) {
        this.data.ledger.pop();
        record=null;
        throw new Error('无法保存任务状态，未下单');
      }
      const {data}=await api.request('POST',path,body);
      const uuid=typeof data==='string'?data:data?.uuid;
      check(uuid && (!job.pro || !src || /^pro-/i.test(uuid)));
      record.status='已提交 · '+uuid;
      this.save();
      if (e.isCurrent(sid)) {
        this.report('已提交订单',job.description+' · '+uuid,'success');
        e.refreshNow();
      }
    } catch(err) {
      if (!e.isCurrent(sid)) return;
      const definite=record && err.kind==='api' && ['MachineGpuNumUpdateFailed','TORecharge','TORealName'].includes(err.code);
      if (definite) {
        this.data.ledger=this.data.ledger.filter(r=>r!==record);
        if (err.code==='MachineGpuNumUpdateFailed' && !job.manual && job.retries<3 && this.data.rules.includes(rule)
            && !rule.job && !e.monitoringPaused) {
          this.data.lastOrder=0;
          rule.job={...job,retries:job.retries+1};
        }
      } else if (rule.job===job) delete rule.job;
      this.save();
      this.report('下单未完成',record && !definite ? '结果未知，请先核对 AutoDL 订单，不会自动重试' :
        userMessage(err)+(rule.job?' · 库存被抢，已重新守候':''),'error');
    } finally {
      this.sending=false;
      if (src) e.releaseInstance(sid,src);
      e.emitState();
    }
  }
  async command(action,p,confirm) {
    const g=this.active, e=this.e, sid=e.sessionId, data=this.data;
    const current=()=>e.isCurrent(sid) && this.active?.id===g?.id;
    const rule=data.rules.find(r=>r.id===p.id);
    const pro=!!p.pro;
    const local=r=>g?.signs.includes(r.region);
    if (action==='region') {
      this.tab=p.id;
      this.sync(true);
    } else if (action==='ack') {
      const item=data.ledger.find(l=>l.id===p.id);
      check(item && !this.sending);
      if (await confirm('已核对 AutoDL 订单？',item.description+' · 清除这条记录后可再次下单。') && current()) {
        data.ledger=data.ledger.filter(l=>l!==item);
      }
    } else if (action==='source') {
      check(g);
      data.sources[g.id+pro]=p.id;
    } else if (action==='rule') {
      const name=String(p.name||'').trim();
      check(g && name && name.length<=100 && (!pro || g.center));
      const existing=data.rules.find(r=>local(r) && r.pro===pro && label(r.name)===label(name));
      if (existing && p.toggle) {
        check(!existing.job && !this.sending,'请先停止任务');
        data.rules=data.rules.filter(r=>r!==existing);
      } else if (!existing) data.rules.push({region:g.id,id:randomUUID(),pro,name,min:1});
      this.sync(true);
    } else if (action==='options') {
      check(!e.demoMode && g && (p.manual || (rule && local(rule) && !rule.job)),'请在真实账号中配置任务');
      const api=this.api(), isPro=p.manual || rule.pro;
      const src=p.source ? await sourceFor(api,p.source,isPro) : null;
      check(!src || (isPro ? src.s.dataCenter===g.center : g.signs.includes(src.s.regionSign)),'请使用本区源实例');
      check(!src || !data.ledger.some(l=>l.source===p.source),'请先核对上次克隆订单');
      const name=p.manual?p.name:rule.name;
      if (isPro) check(this.cache.get(g.id)?.proTypes?.some(t=>t.name===name),'请刷新 Pro 型号');
      if (p.manual) check(src,'请选择已关机的 Pro 实例');
      const list=isPro?(await specs(api,name)).filter(x=>matches(x,src)):[];
      check(!isPro || list.length,'没有符合内存条件的 Pro 规格');
      const imgs=src?[]:await images(api);
      check(current());
      this.draft={id:randomUUID(),rule,src,list,imgs,name,group:g.id,pro:isPro,manual:!!p.manual};
      return {draft:this.draft.id,images:imgs,specs:list,cards:src?.s.gpuCount,disk:src?.disk/GIB};
    } else if (action==='arm') {
      const d=this.draft;
      this.draft=null;
      check(d && d.id===p.draft && d.group===g.id && !e.monitoringPaused && !this.sending,'请恢复监控，等待当前任务完成并重新确认');
      const {name,src,manual}=d;
      const r=d.manual ? {id:randomUUID(),region:g.id,pro:true,name,min:1} : d.rule;
      const image=d.imgs.find(i=>i.id===p.image), spec=d.list.find(i=>i.id===p.spec);
      const cards=src?.s.gpuCount || p.cards;
      const disk=src?.disk ?? ((d.pro?30:0)+p.extra)*GIB;
      check((src || (image && Number.isInteger(p.extra) && p.extra>=0 && p.extra<=500)) &&
        Number.isInteger(cards) && cards>=1 && cards<=8 && (!d.pro || spec));
      const description=`${g.name} · ${d.pro?'Pro ':''}${name} ×${cards} · ${src?'克隆 '+src.s.name:image.name} · ${d.pro?'系统盘':'扩容数据盘'} ${disk/GIB} GB ${spec?.name||''}`;
      if (!await confirm(manual?'立即付费克隆？':'有卡时自动付费下单？',description+'。按量计费，价格以平台为准。成功后停止，其他相同源实例的克隆也将停止。')) return;
      check(current() && !this.sending && !e.monitoringPaused && (manual || (data.rules.includes(r) && !r.job)));
      if (manual) {
        check(src && Date.now()-(data.lastOrder||0)>=60000 && !e.busy.has(src.s.id),'请等待上一条指令完成，订单间隔至少 60 秒');
        data.rules.push(r);
      }
      r.job={description,source:src?.s.id,config:src?.config,manual,name,pro:d.pro,center:g.center,min:r.min,
        spec:spec?.id,image,cards,disk,retries:0};
      if (manual) {
        try { await this.order(r,null); } finally { data.rules=data.rules.filter(x=>x!==r); }
      } else if (!this.save()) { delete r.job; throw new Error('保存失败'); }
      else this.sync(true);
    } else {
      check(rule && (!this.sending || (action==='cancel' && rule.job)),'订单正在处理，请先核对');
      if (action==='cancel') delete rule.job;
      else if (action==='remove') data.rules=data.rules.filter(r=>r!==rule);
      else if (action==='min' && !rule.job && [1,2,4,8].includes(p.min)) {
        rule.min=p.min;
        this.seen.delete(rule.id);
      }
    }
    this.save();
    e.emitState();
  }
  demo() {
    const e=this.e;
    Object.assign(e.instances[0],{homeIdle:2,homeTotal:8,dataCenter:'beijingDC2'});
    e.instances.push({...e.instances[1],id:'demo-nocard',name:'dev-nocard',startMode:'non_gpu',regionSign:'beijing-b',
      regionName:'北京B区',gpuName:'RTX 4090',homeIdle:1,homeTotal:8},
      {...e.instances[2],id:'pro-demo',name:'pro6000-api',isPro:true,dataCenter:'westDC3',regionName:'西北B区',regionSign:'west-b',gpuName:'RTX PRO 6000'});
    const names=['RTX 4090','RTX 3080 Ti','RTX 5090','vGPU-48GB','A800-80GB-NVLink','H800','RTX PRO 6000'];
    const rows=names.map((name,i)=>({name,idle:[4,6,4,4][i]||0,hosts:[3,1,1,1][i]||0,maxIdle:[2,6,4,4][i]||0,price:[2.28,.98,4.52,2.88][i]}));
    this.cache.set('beijing-b',{time:Date.now(),rows,hosts:[],proTypes:[{name:'RTX PRO 6000',idle:0}]});
    this.cache.set('west-b',{time:Date.now(),rows:rows.slice(3),hosts:[],proTypes:[{name:'RTX PRO 6000',idle:2}]});
    this.data.rules=[0,2,5].map((i,n)=>({id:String(i),region:'beijing-b',name:names[i],pro:false,min:[1,4,1][n]}));
    this.seen.add('0');
  }
}
module.exports={Market,regions};
