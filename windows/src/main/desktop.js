'use strict';

const { randomUUID } = require('crypto');
const { Store } = require('./store');
const { Engine } = require('./engine');
const { Market } = require('./market');
const { check } = require('./orders');

class Desktop {
  constructor({demoMode,notify,changed,toast,appVersion,confirm}) {
    Object.assign(this,{demoMode,notify,changed,toast,appVersion,confirm});
    this.index=new Store('profiles.json');
    this.prefs=demoMode?{}:this.index.data;
    const entries=this.prefs.accounts?.filter(a=>/^(default|[0-9a-f-]{36})$/.test(a.id))||[];
    this.entries=(entries.length?entries:[{id:'default',name:demoMode?'实验室':'账号 1'}]).map(a=>this.create(a));
    this.active=this.entries.find(a=>a.id===this.prefs.active)||this.entries[0];
  }
  create({id,name}) {
    const store=new Store(id==='default'?'config.json':id+'.json');
    const a={id,name};
    const engine=a.engine=new Engine({store,demoMode:this.demoMode,appVersion:this.appVersion,
      notify:n=>this.notify({...n,title:a.name+' · '+n.title})});
    engine.market=new Market(engine);
    engine.on('toast',n=>this.toast({...n,title:a.name+' · '+n.title}));
    engine.on('state',()=>{if (this.entries?.includes(a)) this.update();});
    return a;
  }
  save() {
    this.prefs.accounts=this.entries.map(({id,name})=>({id,name}));
    this.prefs.active=this.active.id;
    check(this.demoMode || this.index.save(),'无法保存账号列表');
  }
  update() {
    this.changed();
  }
  view() {
    const e=this.active.engine;
    return {...e.buildState(),account:this.active.id,scale:this.prefs.scale||100,
      accounts:this.entries.map(({id,name,engine:x})=>({id,name,count:x.instances.length,phase:x.phase,
        sub:x.sub,auto:x.autoStartEnabled,balance:x.buildState().balance?.formattedAvailable})),
      market:e.phase==='signedIn'?e.market.view():null};
  }
  all(fn,value) { for (const a of this.entries) a.engine[fn](value); }
  async login(token,add=false,target=this.active) {
    if (this.demoMode || !this.entries.includes(target)) return {ok:false};
    const same=this.entries.find(a=>a.engine.token===token.trim());
    if (same) {
      this.active=same;
      this.save();
      this.update();
      return {ok:true};
    }
    if (!add && target.engine.phase==='signedIn') return {ok:false};
    const a=add?this.create({id:randomUUID(),name:'账号 '+(this.entries.length+1)}):target;
    if (add) {
      a.engine.setPollInterval(target.engine.pollInterval);
      a.engine.setLowBalanceThreshold(target.engine.lowBalanceThreshold);
      a.engine.setMonitoringPaused(target.engine.monitoringPaused);
    }
    const result=await a.engine.signIn(token);
    if (!result.ok) {
      if (add) a.engine.destroy();
      this.toast({kind:'error',title:'登录失败',message:result.error});
      return result;
    }
    if (add) this.entries.push(a);
    this.active=a;
    this.save();
    this.update();
    return result;
  }
  async command(account,action,p={}) {
    const a=this.active, e=a.engine, sid=e.sessionId;
    check(account===a.id,'账号已切换，请重试');
    const other=this.entries.find(x=>x.id===p.id);
    const confirm=async (title,msg)=>await this.confirm(title,a.name+' · '+msg) && a===this.active && sid===e.sessionId;
    if (action==='switch') {
      check(other);
      this.active=other;
    } else if (action==='remove-account') {
      check(other && !other.engine.market.sending,'请等待下单完成');
      if (!await confirm('删除本机账号？',other.name+' 的凭证、提醒和自动任务会移除，云端实例不受影响。')) return;
      if (this.demoMode) return;
      check(!other.engine.market.sending);
      other.engine.logout();
      check(!other.engine.store.getToken(),'凭证删除失败');
      other.engine.destroy();
      this.entries=this.entries.filter(x=>x!==other);
      if (!this.entries.length) this.entries.push(this.create({id:randomUUID(),name:'账号 1'}));
      if (other===a) this.active=this.entries[0];
    } else if (action==='rename') {
      check(other && p.name?.trim());
      other.name=p.name.trim().slice(0,24);
    } else if (action==='scale') {
      check([85,90,95,100,105,110,115,120,125,130].includes(p.value));
      this.prefs.scale=p.value;
    } else {
      check(e.isCurrent(sid));
      const i=e.instances.find(x=>x.id===p.id);
      if (action==='power') {
        check(i);
        const start=p.mode!=='off';
        if (!await confirm(start?(p.mode==='cpu'?'无卡开机？':'立即开机？'):'确认关机？',i.name+(start?' · 开机将按平台规则计费':' · 运行中的任务会中断，请先保存'))) return;
        const fresh=e.instances.find(x=>x.id===i.id);
        check(fresh && fresh.rawStatus===i.rawStatus,'实例状态已变化');
        await e.performPowerAction(fresh,start,p.mode==='cpu');
      } else if (action==='auto') {
        const target=e.selectedInstance;
        if (p.value && (!target || !await confirm('开启自动开机？',target.name+' 遇到空卡会自动开机并产生费用。切换目标后对新目标生效。'))) return;
        check(!p.value || e.selectedInstance?.id===target.id);
        e.setAutoStart(!!p.value);
      } else if (action==='select') e.selectInstance(p.id);
      else return e.market.command(action,p,confirm);
    }
    this.save();
    this.update();
  }
  destroy() { for (const a of this.entries) a.engine.destroy(); }
}
module.exports={Desktop};
