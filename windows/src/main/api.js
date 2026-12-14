'use strict';

const {
  parseInstance,
  parseBill,
  parseMachineStock,
  jsonString,
  jsonInt,
  jsonNumber,
  chinaDayStart,
  addDays,
  chinaParts,
} = require('./models');

const BASE_URL = 'https://www.autodl.com/api/v1';
const SUCCESS_CODES = new Set(['Success', 'success', '0']);
const REQUEST_TIMEOUT_MS = 20000;
const STOCK_PAGE_SIZE = 100;
const STOCK_MAX_PAGES = 10;

class AutoDLError extends Error {
  constructor(kind, message, extra = {}) {
    super(message);
    this.name = 'AutoDLError';
    this.kind = kind;
    this.status = extra.status;
    this.code = extra.code;
  }

  get isAuthFailure() {
    if (this.kind === 'unauthorized') return true;
    if (this.kind === 'api') {
      const code = String(this.code || '');
      const message = String(this.message || '');
      return (
        code === 'AuthorizeFailed' ||
        code === 'Unauthorized' ||
        message.includes('登录超时') ||
        message.includes('重新登录')
      );
    }
    return false;
  }
}

function userMessage(error) {
  if (error instanceof AutoDLError) {
    switch (error.kind) {
      case 'unauthorized':
        return '登录状态已失效，请重新登录 AutoDL';
      case 'http':
        return `AutoDL 服务返回 HTTP ${error.status}`;
      case 'invalidResponse':
        return '无法解析 AutoDL 返回的数据';
      case 'network':
        return `网络请求失败：${error.message}`;
      case 'api':
        return error.message || 'AutoDL 接口请求失败';
      default:
        return error.message || 'AutoDL 请求失败';
    }
  }
  return error && error.message ? error.message : 'AutoDL 请求失败';
}

class AutoDLAPI {
  constructor(token, sub = false) {
    this.sub = sub;
    this.token = token;
  }

  async request(method, path, body) {
    if (this.sub && !path.startsWith('/machine_pro/') && path !== '/common') path = '/sub_user' + path;
    // The timer covers the whole exchange, response body included: a server that sends headers and then stalls
    // must not hold the caller past the advertised timeout.
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
    let status;
    let ok;
    let text = '';
    try {
      const response = await fetch(`${BASE_URL}${path}`, {
        method,
        headers: {
          ...(path === '/common' ? {} : { Authorization: this.token }),
          Accept: 'application/json, text/plain, */*',
          'User-Agent': 'AutoDL-Monitor/1.5.1 (Windows)',
          ...(body ? { 'Content-Type': 'application/json;charset=UTF-8' } : {}),
        },
        body: body ? JSON.stringify(body) : undefined,
        signal: controller.signal,
      });
      status = response.status;
      ok = response.ok;
      if (status !== 401 && status !== 403 && ok) {
        text = await response.text();
      }
    } catch (error) {
      if (error && error.name === 'AbortError') {
        throw new AutoDLError('network', '请求超时，请检查网络或代理');
      }
      throw new AutoDLError('network', error && error.message ? error.message : '无法连接 AutoDL');
    } finally {
      clearTimeout(timer);
    }

    if (status === 401 || status === 403) {
      throw new AutoDLError('unauthorized', '登录已失效');
    }
    if (!ok) {
      throw new AutoDLError('http', `HTTP ${status}`, { status });
    }

    let json;
    try {
      json = JSON.parse(text);
    } catch {
      throw new AutoDLError('invalidResponse', '响应不是有效 JSON');
    }
    if (!json || typeof json !== 'object') {
      throw new AutoDLError('invalidResponse', '响应不是有效 JSON');
    }

    if (path==='/common' && Array.isArray(json.data?.region_list)) return json;
    const code = jsonString(json.code) || '';
    const message = jsonString(json.msg) || jsonString(json.message) || '';
    if (!SUCCESS_CODES.has(code)) {
      throw new AutoDLError('api', message, { code });
    }
    return json;
  }

  async proRows() {
    const {data} = await this.request('POST', '/instance/pro', {
      date_from: '', date_to: '', page_index: 1, page_size: 100, status: [], charge_type: [],
    });
    const list = Array.isArray(data) ? data : data?.list;
    if (!Array.isArray(list) || list.some(row => !row?.uuid)) throw new AutoDLError('invalidResponse', 'Pro 列表格式不正确');
    return list;
  }

  async proTypes(center) {
    if (!center) throw new Error('缺少数据中心');
    const {data} = await this.request('POST', '/machine_pro/gpu_type', {data_center_list: [center]});
    if (data===null) return [];
    if (!Array.isArray(data)) throw new AutoDLError('invalidResponse', 'Pro 库存格式不正确');
    return data.filter(row => row.gpu_type || row.user_define_name).map(row => ({
      name: row.gpu_type || row.user_define_name, alias: row.user_define_name,
      idle: Math.max(jsonInt(row.gpu_idle_num) || 0, 0), total: jsonInt(row.gpu_total_number),
    }));
  }

  async fetchInstances() {
    const json = await this.request('POST', '/instance', {
      date_from: '',
      date_to: '',
      page_index: 1,
      page_size: 100,
      status: [],
      charge_type: [],
    });

    const data = json.data;
    let list = null;
    if (data && typeof data === 'object' && !Array.isArray(data) && Array.isArray(data.list)) {
      list = data.list;
    } else if (Array.isArray(data)) {
      list = data;
    }
    if (!list) throw new AutoDLError('invalidResponse', '实例列表格式不正确');
    return list.map(parseInstance).filter(Boolean);
  }

  async fetchRegionStock(instance, signs = [instance.regionSign], hosts = null) {
    const region = instance.regionSign;
    if (!region) throw new AutoDLError('invalidResponse', '实例缺少区域信息');
    const pool = { region_sign_list: signs };
    const catalog = await this.request('POST', '/machine/region/gpu_type', pool);
    if (!Array.isArray(catalog.data)) throw new AutoDLError('invalidResponse', '型号列表格式不正确');

    const rows = new Map();
    function model(name) {
      const label = String(name || '').trim();
      const key = label.toLowerCase().replace(/^nvidia\s+/, '').replace(/\s+/g, ' ');
      if (!key || key.startsWith('cpu')) return null;
      if (!rows.has(key)) rows.set(key, { name: label, idle: 0, hosts: 0, maxIdle: 0, price: null });
      return rows.get(key);
    }
    for (const entry of catalog.data) {
      for (const name of Object.keys(entry || {})) model(name);
    }

    const seen = new Set();
    let fetched = 0;
    for (let page = 1; page <= 5; page++) {
      const { data } = await this.request('POST', '/user/machine/list', {
        ...pool, default_order: true, gpu_idle_num: 1, page_index: page, page_size: 2000,
        ...(instance.chargeType ? { charge_type: instance.chargeType } : {}),
      });
      if (!Array.isArray(data?.list)) throw new AutoDLError('invalidResponse', '机器列表格式不正确');
      for (const host of data.list) {
        if (!host?.machine_id || seen.has(host.machine_id) || (host.region_sign && !signs.includes(host.region_sign))) continue;
        seen.add(host.machine_id);
        const row = model(host.gpu_name || host.gpu_type_name);
        const count = Number(host.gpu_idle_num);
        if (!row || !Number.isInteger(count) || count <= 0 || Number(host.on_line ?? 2) !== 2) continue;
        if (host.max_instance_num > 0 && Number(host.binding_instance_num) >= Number(host.max_instance_num)) continue;
        if (hosts) hosts.push({id: host.machine_id, alias: host.machine_alias || host.machine_id, name: row.name,
          idle: count, total: jsonInt(host.gpu_number ?? host.gpu_num), price: jsonNumber(host.payg_price) / 1000 || null,
          expand: jsonNumber(host.max_data_disk_expand_size), cuda: jsonNumber(host.highest_cuda_version)});
        row.idle += count;
        row.hosts++;
        row.maxIdle = Math.max(row.maxIdle, count);
        const price = Number(host.payg_price) / 1000;
        if (price > 0 && Number.isFinite(price)) row.price = Math.min(row.price ?? price, price);
      }
      fetched += data.list.length;
      if (data.result_total == null ? data.list.length < 2000 : fetched >= Number(data.result_total)) {
        return [...rows.values()].sort((a, b) => b.idle - a.idle || a.name.localeCompare(b.name));
      }
      if (!data.list.length) break;
    }
    throw new AutoDLError('api', '库存列表不完整，请刷新重试');
  }

  async fetchGPUStock(instance) {
    const base = {
      instanceId: instance.id,
      machineID: instance.machineID,
      gpuName: instance.gpuName,
      requiredGPUs: instance.gpuCount,
      checkedAt: new Date(),
    };
    if (instance.isPro && instance.dataCenter) {
      const norm = name => String(name || '').trim().toLowerCase().replace(/^nvidia\s+/, '').replace(/\s+/g, ' ');
      const row = (await this.proTypes(instance.dataCenter)).find(r =>
        [r.name,r.alias].some(n => n && norm(n) === norm(instance.gpuName)));
      return { ...base, idleGPUs: row?.idle || 0, totalGPUs: row?.total ?? null, machineFound: !!row, incomplete: false };
    }
    if (!instance.machineID) {
      return { ...base, idleGPUs: 0, totalGPUs: null, machineFound: false, incomplete: false };
    }

    // The target host can sit past the first page of a large region/model result, so keep paging until it is found,
    // the result set is exhausted, or the page cap is hit. A capped miss is reported as incomplete, not as "no card".
    let seen = 0;
    let exhausted = false;
    for (let page = 1; page <= STOCK_MAX_PAGES; page += 1) {
      const body = {
        default_order: true,
        gpu_idle_num: Math.max(instance.gpuCount, 1),
        page_index: page,
        page_size: STOCK_PAGE_SIZE,
      };
      if (instance.gpuName) body.gpu_type_name = [instance.gpuName];
      if (instance.regionSign) body.region_sign_list = [instance.regionSign];
      if (instance.chargeType) body.charge_type = instance.chargeType;

      const json = await this.request('POST', '/user/machine/list', body);
      const result = parseMachineStock(json, instance.machineID);
      if (result.machineFound) {
        return {
          ...base,
          idleGPUs: result.idleGPUs,
          totalGPUs: result.totalGPUs,
          machineFound: true,
          incomplete: false,
        };
      }
      seen += result.pageSize;
      const total = result.resultTotal;
      if (result.pageSize === 0 || (total != null && seen >= total) || (total == null && result.pageSize < STOCK_PAGE_SIZE)) {
        exhausted = true;
        break;
      }
    }
    return { ...base, idleGPUs: 0, totalGPUs: null, machineFound: false, incomplete: !exhausted };
  }

  async powerOn(instanceUUID, noCard = false, pro = false) {
    await this.request('POST', pro ? '/instance/pro/power_on' : '/instance/power_on', {
      instance_uuid: instanceUUID,
      payload: noCard ? 'non_gpu' : (pro ? '' : 'gpu'),
    });
  }

  async powerOff(instanceUUID, pro = false) {
    await this.request('POST', pro ? '/instance/pro/power_off' : '/instance/power_off', {
      instance_uuid: instanceUUID,
    });
  }

  async fetchBalance() {
    const json = await this.request('GET', '/wallet');
    const data = json.data;
    if (!data || typeof data !== 'object') {
      throw new AutoDLError('invalidResponse', '钱包数据格式不正确');
    }
    const cash = (jsonNumber(data.assets) ?? jsonNumber(data.balance) ?? 0) / 1000;
    const blocked = (jsonNumber(data.blocked_asset) ?? jsonNumber(data.blocked_assets) ?? 0) / 1000;
    const voucher = (jsonNumber(data.voucher_balance) ?? jsonNumber(data.voucher) ?? 0) / 1000;
    return {
      cash,
      blocked,
      voucher,
      paymentMethod: jsonString(data.payment_method),
      fetchedAt: new Date(),
    };
  }

  async fetchBills(from, to) {
    const dateFrom = formatDateArg(from);
    const dateTo = formatDateArg(to);
    const records = [];
    const seen = new Set();
    let page = 1;

    while (page <= 6) {
      const json = await this.request('POST', '/bill/list', {
        order_uuid: '',
        sub_name: '',
        date_from: dateFrom,
        date_to: dateTo,
        page_index: page,
        page_size: 500,
        bill_type: '',
      });
      const data = json.data;
      if (!data || typeof data !== 'object' || !Array.isArray(data.list)) {
        throw new AutoDLError('invalidResponse', '账单数据格式不正确');
      }
      for (const item of data.list) {
        const record = parseBill(item);
        if (record && !seen.has(record.id)) {
          seen.add(record.id);
          records.push(record);
        }
      }
      const total = jsonInt(data.result_total) ?? records.length;
      if (data.list.length === 0 || records.length >= total) break;
      page += 1;
    }
    return records;
  }
}

function formatDateArg(date) {
  const parts = chinaParts(date);
  return `${parts.year}-${String(parts.month).padStart(2, '0')}-${String(parts.day).padStart(2, '0')}`;
}

function defaultBillingRange() {
  const end = new Date();
  const start = addDays(chinaDayStart(end), -35);
  return { start, end };
}

module.exports = {
  AutoDLAPI,
  AutoDLError,
  userMessage,
  defaultBillingRange,
};
