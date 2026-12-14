'use strict';

const { parseInstance, instanceState, GIB } = require('./models');
const centers = ['westDC3', 'beijingDC2'];
const cuda = [111,113,116,117,118,120,121,122,124,126,128,130];
function check(ok, message = '配置不完整，已停止下单') {
  if (!ok) throw new Error(message);
}
async function images(api) {
  const body = {cpu_arch: [], chip_corp: []};
  const [base, own] = await Promise.allSettled(['/image/all','/image/private/get'].map(path => api.request('POST', path, body)));
  const out = [];
  const label = x => x.label || x.label_name || '';
  for (const root of base.value?.data || []) {
    if (!/^pytorch$/i.test(label(root))) continue;
    for (const v of root.children || []) for (const p of v.children || []) for (const l of p.children || []) {
      const i = l.label_name;
      if (!i?.uuid || (i.chip_corp && i.chip_corp !== 'nvidia') || (i.cpu_arch && i.cpu_arch !== 'x86')) continue;
      out.push({id:i.uuid, base:true, cuda:Number(i.v)||0,
        name:`PyTorch ${label(v)} · Python ${label(p)} · CUDA ${i.v || l.label}${i.is_desktop?' 桌面':''}`});
    }
  }
  for (const i of own.value?.data || []) if (i.image_uuid) out.unshift({
    id:i.image_uuid, name:`私有 · ${i.name} · ${i.storage_oss_sign || ''} CUDA ${i.cuda_v || '—'}`, cuda:Number(i.cuda_v)||0,
  });
  check(out.length, '未找到可用镜像，请检查账号权限后重试');
  return out;
}
function spec(r) {
  const from = Number(r.memory_size_from), to = Number(r.memory_size_to);
  const price = Number(r.gpu_spec_config_sku_info?.find(x=>x.type==='payg')?.current_price)/1000;
  const mem = from && to ? `${from/GIB}–${to/GIB} GB` : '';
  return {id:Number(r.id),from,to,name:`${r.gpu_spec_name} ${r.cpu_num_from || ''}–${r.cpu_num_to || ''} 核 ${mem}${price ? ' ¥'+price+'/h':''}`};
}
async function specs(api,name) {
  const {data} = await api.request('POST','/machine_pro/gpu_spec_config',{gpu_name:name,charge_type:'payg'});
  return data.filter(r=>r.id>0 && r.gpu_spec_name).map(spec);
}
async function sourceFor(api, id, pro) {
  const row = pro && (await api.proRows()).find(r=>r.uuid===id);
  const s = pro ? parseInstance(row,true) : (await api.fetchInstances()).find(i=>i.id===id);
  check(s && !!s.isPro===pro && instanceState(s.rawStatus)==='stopped','请先关闭源实例并刷新');
  let disk = s.expandDataDisk, memory = null;
  if (pro) {
    const initial = Number(row.system_init_disk_size), extra = Number(row.expand_system_disk_size)-initial;
    disk = (30+Math.ceil(extra/GIB))*GIB;
    check(row.req_gpu_amount>=1 && row.req_gpu_amount<=4 && initial>0 && extra>=0 && extra<=500*GIB &&
      disk>=(s.systemDiskUsed||0) && s.dataCenter && row.gpu_spec_config_id>0,'无法确认 Pro 卡数、规格或系统盘容量');
    const sid = Number(row.gpu_spec_config_id);
    memory = (await specs(api,s.gpuName).catch(()=>[])).find(x=>x.id===sid);
    if (!memory?.from || !memory?.to) {
      const path = api.sub?'/instance/pro/get/gpu_spec_config':'/machine_pro/get/gpu_spec_config';
      memory = spec((await api.request('POST',path,{id:sid})).data);
    }
    check(memory.id===sid && memory.from>0 && memory.to>0,'无法确认源实例内存');
  }
  check(Number.isSafeInteger(disk) && disk>=0,'无法确认源实例磁盘容量');
  const config = JSON.stringify([s.id,s.gpuName,s.gpuCount,s.dataCenter,s.regionSign,disk,s.clone,memory?.from,memory?.to]);
  return {s,row,memory,config,disk};
}
function matches(spec,src) {
  return !src || (src.memory.from===spec.from && src.memory.to===spec.to);
}
function findHost(hosts,job) {
  return hosts.filter(h=>h.name.toLowerCase().replace(/^nvidia\s+/,'')===job.name.toLowerCase().replace(/^nvidia\s+/,'') && h.idle>=Math.max(job.cards,job.min) &&
    (!job.disk || h.expand>=job.disk) && (!job.image?.cuda || !h.cuda || h.cuda>=job.image.cuda))
    .sort((a,b)=>(a.price || Infinity)-(b.price || Infinity))[0];
}
async function prepare(api,job,host) {
  const {pro,center,cards,disk,image,source,name} = job;
  check(Number.isInteger(cards) && cards>=1 && cards<=8 && Number.isSafeInteger(disk) && disk>=0);
  const src = source ? await sourceFor(api,source,pro) : null;
  if (src) check(src.config===job.config && src.disk===disk && src.s.gpuCount===cards,'源实例配置发生变化，请重新确认');
  else check(image?.id);
  const info = {charge_type:'payg',req_gpu_amount:cards,instance_name:'',
    base_image_uuid:image?.base ? image.id : '',private_image_uuid:image && !image.base ? image.id : '',
    reproduction_uuid:'',cg_application_uuid:'',reproduction_id:0,
    cg_application_info:{image_name:'',current_version_id:0,current_version:'',image_id:0}};
  const price = {coupon_id_list:[],charge_type:'payg',duration:1,num:cards};
  const body = {instance_info:info,price_info:price};
  if (src) {
    const raw = pro ? src.row : (await api.request('GET','/instance/snapshot?instance_uuid='+encodeURIComponent(source))).data;
    const im = (pro && raw.image_info) || raw.image;
    check(im?.image_type);
    body.instance_uuid = source;
    Object.assign(info,src.s.clone,{copy_data_disk_after_clone:!pro,keep_src_user_service_address_after_clone:false,
      base_image_uuid:im.image_type==='public' ? im.image_name : '',cg_application_info:raw.cg_application_info || {}});
    check(info.base_image_uuid || info.private_image_uuid || info.reproduction_uuid || info.cg_application_uuid,'无法确认克隆镜像');
    if (pro) Object.assign(info,{expand_data_disk:0,reproduction_id:0});
    else info.ft_sparse = true;
  }
  if (pro) {
    check(src ? src.s.dataCenter===center : centers.includes(center));
    const live = (await specs(api,name)).find(x=>x.id===job.spec);
    check(live && matches(live,src),'Pro 规格或内存已变化，请重新选择');
    info.data_center_list = [center];
    info.machine_cuda_v = src ? Number(src.row.additional_info?.machine_cuda_v)||120 :
      image.cuda ? cuda.find(v=>v>=Math.round(image.cuda*10)) || 130 : 120;
    if (!src) Object.assign(info.cg_application_info,{app_name:'',logo:'',author:'',author_avatar:'',start_command:''});
    Object.assign(price,{expand_system_disk:disk,gpu_spec_info:{id:live.id}});
    Object.assign(info,{expand_system_disk:disk,gpu_spec_info:price.gpu_spec_info});
  } else {
    check(host?.id && findHost([host],job),'单机卡数、驱动或磁盘条件不满足');
    Object.assign(price,{machine_id:host.id,expand_data_disk:disk});
    Object.assign(info,{machine_id:host.id,expand_data_disk:disk});
  }
  return {body,path:`/order/instance/${pro?'pro/':''}${src?'clone':'create'}/payg`};
}
module.exports = {prepare,findHost,check,images,specs,sourceFor,matches,centers};
