'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { instance, handlers, deferred, signedInEngine } = require('./helpers');
const { AutoDLAPI } = require('../src/main/api');

test('the region table includes unavailable models and only counts rentable hosts once', async () => {
  const api = new AutoDLAPI();
  const host = { gpu_name: 'RTX 4090', machine_id: 'a', gpu_idle_num: 2, on_line: 2, payg_price: 2300 };
  api.request = async (method, path, body) => {
    assert.equal(method, 'POST');
    assert.deepEqual(body.region_sign_list, ['region-a']);
    if (path === '/machine/region/gpu_type') {
      return { data: [{ 'NVIDIA RTX 4090': {}, 'RTX 5090': {}, CPU: {} }] };
    }
    assert.equal(path, '/user/machine/list');
    assert.equal(body.charge_type, 'payg');
    const list = body.page_index === 1 ? [
      host, { ...host, machine_id: 'b', on_line: 3, payg_price: 10 },
      { ...host, machine_id: 'c', max_instance_num: 1, binding_instance_num: 1 },
    ] : [host, { ...host, machine_id: 'd', gpu_idle_num: 3, payg_price: 2000 }];
    return { data: { list, result_total: 5 } };
  };
  assert.deepEqual(await api.fetchRegionStock(instance('a')), [
    { name: 'NVIDIA RTX 4090', idle: 5, hosts: 2, maxIdle: 3, price: 2 },
    { name: 'RTX 5090', idle: 0, hosts: 0, maxIdle: 0, price: null },
  ]);
});

test('a partial inventory is not presented as zero stock', async () => {
  const api = new AutoDLAPI();
  api.request = async (_, path) => path.endsWith('gpu_type')
    ? { data: [{ A800: {} }] } : { data: { result_total: 10, list: [] } };
  await assert.rejects(api.fetchRegionStock(instance('a')), /不完整/);
});

test('late inventory cannot replace the new target region', async () => {
  const a = instance('a');
  const b = instance('b', { region_sign: 'region-b' });
  const { engine } = await signedInEngine([a, b], { selected: 'a' });
  const slow = deferred();
  handlers.fetchRegionStock = async (target) => target.id === 'a' ? slow.promise : [];
  const previous = engine.refreshRegionStock(a, true);
  engine.selectInstance('b');
  await engine.refreshAll();
  slow.resolve([{ name: 'old' }]);
  await previous;
  assert.equal(engine.regionStock.region, 'region-b');
  assert.deepEqual(engine.regionStock.rows, []);
  engine.destroy();
});

test('dashboard and settings keep polling controls without an auto-start switch', () => {
  const vm = require('node:vm');
  const fs = require('node:fs');
  const { Engine } = require('../src/main/engine');
  const { fakeStore } = require('./helpers');
  const engine = new Engine({ store: fakeStore(), demoMode: true, appVersion: 'test' });
  const {Market}=require('../src/main/market');
  const m=new Market(engine);
  const app = fs.readFileSync(require.resolve('../src/renderer/console.js'),'utf8')+'\n'+fs.readFileSync(require.resolve('../src/renderer/app.js'), 'utf8');
  const document = { getElementById: () => ({ addEventListener() {} }), addEventListener() {} };
  const window = { hunao: { onState() {}, onToast() {}, onNavigate() {}, getState: async () => null } };
  const [dashboard, settings] = vm.runInNewContext(
    app + '\nstate = demoState; [dashboardView(), monitoringCard()]',
    { document, window, demoState: {...engine.buildState(),market:m.view()} }
  );
  assert.match(dashboard, /暂无空卡/);
  assert.match(dashboard, /select-target/);
  assert.doesNotMatch(dashboard, /toggle-auto-start/);
  assert.doesNotMatch(settings, /toggle-auto-start|拉取一次实例状态/);
  assert.deepEqual([...settings.matchAll(/data-seconds="(\d+)"/g)].map((match) => match[1]), ['1', '3', '5']);
  assert.match(settings, /data-seconds="3"\s+aria-pressed="true"/);
  assert.match(settings, /id="low-balance-input"/);
  assert.match(settings, /data-action="test-notification"/);
  engine.destroy();
});
