'use strict';

const test=require('node:test');
const assert=require('node:assert/strict');
const {instance,rawInstance,fakeStore,deferred}=require('./helpers');
const {Market,regions}=require('../src/main/market');
const {Desktop}=require('../src/main/desktop');
const {Engine}=require('../src/main/engine');
const {AutoDLAPI,AutoDLError}=require('../src/main/api');
const {parseInstance,GIB,instanceView}=require('../src/main/models');
const {images,findHost,prepare,sourceFor}=require('../src/main/orders');
const center='westDC3';
const proRaw=rawInstance('pro-first',{additional_info:{data_center:center},snapshot_gpu_alias_name:'RTX PRO 6000',
  system_init_disk_size:30*GIB,expand_system_disk_size:31*GIB,gpu_spec_config_id:8,
  image_info:{image_type:'public',image_name:'env'}});
const proSpec={gpu_spec_name:'A',id:8,memory_size_from:1*GIB,memory_size_to:5*GIB};
const host={id:'a',name:'RTX 4090',idle:2,cuda:12.8,expand:10*GIB};
const create={name:host.name,min:1,cards:2,disk:10*GIB,image:{base:true,id:'env',cuda:12.6},retries:0,pro:false};
function setup(){
  const store=fakeStore();
  store.data={};
  store.save=()=>true;
  const notes=[];
  const e=new Engine({store,notify:n=>notes.push(n)});
  e.phase='signedIn';
  e.instances=[instance('one',{expand_data_disk_size:10*GIB,req_gpu_amount:2})];
  e.selectedInstanceId='one';
  e.refreshNow=()=>{};
  const m=e.market=new Market(e);
  const rule={id:'r',region:'region-a',name:host.name,min:1,pro:false,job:{...create}};
  m.data.rules.push(rule);
  return {e,m,notes,rule};
}
test('Pro identities, center and secrets',()=>{
  const i=parseInstance({...proRaw,root_password:'placeholder'},true);
  assert.equal(i.machineID,center);
  assert.equal(i.gpuName,'RTX PRO 6000');
  assert.equal(instanceView(i).rootPassword,undefined);
  assert.equal(instanceView(i).clone,undefined);
});
test('Pro routes and no-card payloads match the two resource pools',async()=>{
  const api=new AutoDLAPI();
  const paths=[];
  api.request=async(method,path,body)=>{paths.push([path,body.payload]);return {data:[]};};
  await api.powerOn('one',true);
  await api.powerOn('two',false,true);
  await api.powerOn('two',true,true);
  await api.powerOff('two',true);
  assert.deepEqual(paths,[['/instance/power_on','non_gpu'],['/instance/pro/power_on',''],
    ['/instance/pro/power_on','non_gpu'],['/instance/pro/power_off',undefined]]);
});
test('sub-account prefixes exclude common and Pro catalog',async t=>{
  const calls=[];
  t.mock.method(globalThis,'fetch',async(url,o)=>{
    calls.push([new URL(url).pathname,'Authorization' in o.headers]);
    return new Response(JSON.stringify({code:'Success',data:[]}));
  });
  const api=new AutoDLAPI('',true);
  await api.proRows(); await api.proTypes(center); await api.request('GET','/common');
  assert.deepEqual(calls,[['/api/v1/sub_user/instance/pro',true],['/api/v1/machine_pro/gpu_type',true],['/api/v1/common',false]]);
});
test('stale Pro list retains target and cannot trigger auto power',async()=>{
  const {e}=setup();
  const old=parseInstance(proRaw,true);
  e.instances=[old];
  const list=await e.withPro({proRows:async()=>{throw Error();}},[]);
  assert.equal(e.proStale,true);
  assert.deepEqual(list,[old]);
  e.selectedInstanceId=old.id;
  e.token='offline';
  e.autoStartEnabled=true;
  await e.attemptAutoPowerOn(old,{instanceId:old.id,machineID:center,requiredGPUs:1,gpuName:old.gpuName,machineFound:true,idleGPUs:4});
  assert.equal(e.lastAutoAttemptAt,null);
});
test('auto-start notification waits for correct running mode',()=>{
  const {e,notes}=setup();
  e.pendingPower.set('one',{mode:'gpu',auto:true,until:Date.now()+60000});
  e.trackPower([instance('one',{status:'starting'})]);
  assert.equal(notes.length,0);
  e.trackPower([instance('one',{status:'running',start_mode:'non_gpu'})]);
  assert.match(notes[0].title,/不符/);
});
test('same-name pools merged and hidden pools omitted',()=>{
  const list=regions(['A','A','B'].map((region_name,i)=>({region_sign:String(i),region_name,visible:i<2})),[]);
  assert.equal(list.length,1);
  assert.deepEqual(list[0].signs,['0','1']);
});
test('one alert per availability event, single-machine threshold, pause',async()=>{
  const {m,e,rule,notes}=setup();
  delete rule.job; rule.min=2;
  let maxIdle=1;
  m.api=()=>({fetchRegionStock:async()=>[{name:host.name,maxIdle,idle:5}]});
  const scan=()=>m.scan(m.active,e.sessionId);
  await scan();
  assert.equal(notes.length,0);
  maxIdle=2;await scan();await scan();
  assert.equal(notes.length,1);
  maxIdle=0;await scan();
  maxIdle=3;e.monitoringPaused=true;await scan();
  assert.equal(notes.length,1);
  e.monitoringPaused=false;await scan();
  assert.equal(notes.length,2);
});
test('base images and private images, skip non-x86',async()=>{
  const api={request:async(_,p)=>({data:p==='/image/all'?[{label:'PyTorch',children:[{label:'2',children:[
    {label:'3.11',children:['arm','x86'].map(cpu_arch=>({label_name:{cpu_arch,uuid:cpu_arch,v:'12.6'}}))}]}]}]:[{image_uuid:'custom'}]})};
  assert.deepEqual((await images(api)).map(i=>i.id),['custom','x86']);
});
test('regular creation filters disk, driver, single-machine capacity',async()=>{
  for(const override of [{expand:null},{cuda:12},{idle:1}]) assert.equal(findHost([{...host,...override}],create),undefined);
  const {body,path}=await prepare({},create,host);
  assert.equal(path,'/order/instance/create/payg');
  assert.equal(body.price_info.expand_data_disk,10*GIB);
  assert.equal(body.instance_info.base_image_uuid,'env');
});
test('Pro create selects supported driver and exact disk size',async()=>{
  const api={request:async()=>({data:[proSpec]})};
  const {body,path}=await prepare(api,{...create,pro:true,spec:8,center,disk:30*GIB});
  assert.equal(path,'/order/instance/pro/create/payg');
  assert.equal(body.instance_info.machine_cuda_v,126);
  assert.equal(body.price_info.expand_system_disk,30*GIB);
});
test('Pro clone rechecks disk and memory before dispatch',async()=>{
  const api={proRows:async()=>[proRaw],request:async()=>({data:[proSpec,{...proSpec,id:9,memory_size_to:10*GIB}]})};
  const src=await sourceFor(api,proRaw.uuid,true);
  const job={...create,center,cards:1,pro:true,source:proRaw.uuid,spec:8,config:src.config,disk:src.disk,image:null};
  const {body,path}=await prepare(api,job);
  assert.equal(path,'/order/instance/pro/clone/payg');
  assert.equal(body.instance_info.copy_data_disk_after_clone,false);
  assert.equal(body.instance_info.expand_system_disk,31*GIB);
  await assert.rejects(prepare(api,{...job,spec:9}),/内存/);
  await assert.rejects(prepare(api,{...job,disk:0}),/变化/);
});
test('ordinary clone consumes every competing candidate before one POST',async()=>{
  const {e,m,rule}=setup();
  let sent=0;
  const api={fetchInstances:async()=>e.instances,request:async(method,path,body)=>{
    if(method==='GET')return {data:{image:{image_type:'public',image_name:'env'}}};
    sent++;
    assert.equal(path,'/order/instance/clone/payg');
    assert.equal(body.instance_info.copy_data_disk_after_clone,true);
    assert.ok(m.data.rules.every(r=>!r.job));
    assert.equal(m.data.ledger.length,1);
    return {data:'new'};
  }};
  m.api=()=>api;
  rule.job={...create,source:'one',config:(await sourceFor(api,'one',false)).config,image:null};
  const other={...rule,id:'b'};
  m.data.rules.push(other);
  await Promise.all([m.order(rule,host),m.order(other,host)]);
  assert.equal(sent,1);
  assert.match(m.data.ledger[0].status,/已提交/);
});
test('unknown response leaves a durable pending record and no armed rule',async()=>{
  const {m,rule}=setup();
  m.api=()=>({request:async()=>{throw Error('timeout');}});
  await m.order(rule,host);
  assert.equal(rule.job,undefined);
  assert.match(m.data.ledger[0].status,/待核对/);
});
test('only explicit inventory rejection may rearm, up to three retries',async()=>{
  const {m,rule}=setup();
  m.api=()=>({request:async()=>{throw new AutoDLError('api','stock',{code:'MachineGpuNumUpdateFailed'});}});
  for (let n=1;n<=3;n++) { await m.order(rule,host);assert.equal(rule.job.retries,n); }
  await m.order(rule,host);
  assert.equal(rule.job,undefined);
  assert.equal(m.data.ledger.length,0);
});
test('cancel, pause, logout and persistence failure all prevent dispatch',async()=>{
  for (const action of ['cancel','pause','logout','write']) {
    const {e,m,rule}=setup();
    let sent=0;
    m.api=()=>({request:async()=>{sent++;}});
    const result=m.order(rule,host);
    if (action==='cancel') delete rule.job;
    if (action==='pause') e.monitoringPaused=true;
    if (action==='logout') e.sessionId++;
    if (action==='write') e.store.save=()=>false;
    await result;
    assert.equal(sent,0);
  }
});
test('account switch keeps each target and rejects stale UI actions',async()=>{
  const d=new Desktop({demoMode:true,changed:()=>{},toast:()=>{}});
  const second=d.create({id:'two',name:'B'});
  d.entries.push(second);
  await d.command('default','switch',{id:'two'});
  await d.command('two','select',{id:'pro-demo'});
  assert.notEqual(d.entries[0].engine.selectedInstanceId,d.active.engine.selectedInstanceId);
  await assert.rejects(d.command('default','select',{id:'demo-nocard'}),/切换/);
  d.destroy();
});
test('instance login details are discarded before storing state',()=>{
  const i=parseInstance({...proRaw,root_password:'placeholder',ssh_command:'placeholder'},true);
  for (const record of [i,instanceView(i)]) {
    assert.equal(record.rootPassword,undefined);
    assert.equal(record.sshCommand,undefined);
    assert.equal(JSON.stringify(record).includes('placeholder'),false);
  }
});
