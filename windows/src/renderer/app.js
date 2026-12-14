'use strict';

const INSTANCE_CONSOLE_URL = 'https://www.autodl.com/console/instance/list';
const BILLING_CONSOLE_URL = 'https://www.autodl.com/console/bill';

const PALETTE = ['#60dc94', '#61a6ed', '#9b85ff', '#ffc257', '#ff7588'];
const ACTIVITY_ICONS = { success: 'check', warning: 'alert', error: 'error', info: 'info' };
const TOAST_ICONS = { success: 'check', warning: 'alert', error: 'error', info: 'info' };
const SECTIONS = ['dashboard', 'billing', 'settings'];

const currencyFormatter = new Intl.NumberFormat('zh-CN', {
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});

const dateTimeFormatter = new Intl.DateTimeFormat('zh-CN', {
  timeZone: 'Asia/Shanghai',
  month: 'numeric',
  day: 'numeric',
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
});

const els = {
  viewRoot: document.getElementById('view-root'),
  mainScroll: document.getElementById('main-scroll'),
  nav: document.getElementById('nav'),
  navCount: document.getElementById('nav-instance-count'),
  toastRoot: document.getElementById('toast-root'),
  titlebarStatus: document.getElementById('titlebar-status'),
  titlebarDemo: document.getElementById('titlebar-demo'),
};

let state = null;
let section = 'dashboard';
let billingRange = 14;
let lastEngineSignature = '';
let pendingRender = false;
let hasRendered = false;

init();

function init() {
  bindEvents();
  window.hunao.onState(handleIncomingState);
  window.hunao.onToast(showToast);
  window.hunao.onNavigate(navigate);
  window.hunao
    .getState()
    .then(handleIncomingState)
    .catch((error) => {
      console.error('[ui] failed to load state:', error);
      els.viewRoot.innerHTML = `<div class="card billing-error"><h3>界面初始化失败</h3><p>${esc(
        error && error.message ? error.message : '无法连接主进程'
      )}</p></div>`;
    });
}

// ------------------------------------------------------------------ events

function bindEvents() {
  document.addEventListener('click', handleClick);
  document.addEventListener('change', handleChange);
  document.addEventListener('keydown', handleKeydown);

  els.viewRoot.addEventListener('focusout', () => {
    window.setTimeout(() => {
      if (pendingRender && !shouldDeferRender()) {
        pendingRender = false;
        renderView();
      }
    }, 160);
  });
}

function handleClick(event) {
  const trigger = event.target.closest('[data-action]');
  if (!trigger) return;
  const action = trigger.dataset.action;

  switch (action) {
    case 'nav':
      navigate(trigger.dataset.section);
      break;
    case 'refresh':
      window.hunao.refresh();
      break;
    case 'billing-refresh':
      window.hunao.refreshBilling(true);
      break;
    case 'browser-login':
      window.hunao.startBrowserLogin();
      break;
    case 'manual-login':
      submitManualToken();
      break;
    case 'logout':
      confirmLogout();
      break;
    case 'select-target':
      if (trigger.tagName === 'BUTTON') window.hunao.selectInstance(trigger.dataset.id || '');
      break;
    case 'power-on':
      window.hunao.powerOn(trigger.dataset.id || '');
      break;
    case 'power-off':
      confirmPowerOff(trigger.dataset.id || '');
      break;
    case 'toggle-monitoring':
      window.hunao.setMonitoringPaused(!(state && state.monitoringPaused));
      break;
    case 'set-poll-interval':
      window.hunao.setPollInterval(Number(trigger.dataset.seconds));
      break;
    case 'save-low-balance':
      saveLowBalance();
      break;
    case 'test-notification':
      window.hunao.testNotification();
      break;
    case 'set-range':
      setBillingRange(Number(trigger.dataset.range));
      break;
    case 'open-console':
    case 'open-instance-console':
      window.hunao.openExternal(INSTANCE_CONSOLE_URL);
      break;
    case 'open-billing-console':
      window.hunao.openExternal(BILLING_CONSOLE_URL);
      break;
    case 'copy-jupyter':
      copyValue(trigger.dataset.value, '访问地址已复制');
      break;
    case 'open-jupyter':
      openJupyter(trigger.dataset.url);
      break;
    case 'dismiss-toast': {
      const toast = trigger.closest('.toast');
      if (toast) dismissToast(toast);
      break;
    }
    default:
      break;
  }
}

function handleChange(event) {
  const target = event.target;
  if (target.matches('[data-action="select-target"]')) {
    send('select',{id:target.value});
  }
}


function handleKeydown(event) {
  const target = event.target;
  if (target.id === 'token-input' && event.key === 'Enter') {
    event.preventDefault();
    submitManualToken();
    return;
  }
  if (target.id === 'low-balance-input' && event.key === 'Enter') {
    event.preventDefault();
    saveLowBalance();
  }
}

// ------------------------------------------------------------------- state

function engineSignature(value) {
  const clone = { ...value };
  delete clone.createdAt;
  delete clone.platform;
  return JSON.stringify(clone);
}

function handleIncomingState(next) {
  if (!next) return;
  const previous = state;
  if (previous && (previous.account!==next.account || previous.phase!==next.phase)) {
    document.querySelectorAll('dialog').forEach(el=>el.close());
    document.activeElement?.blur();
    expanded.clear();
  }
  state = next;
  document.body.classList.toggle('quick',quick);
  els.viewRoot.style.zoom=quick?1:(state.scale||100)/100;
  accountPicker();

  const nextEngineSignature = engineSignature(next);
  const engineChanged = !previous || nextEngineSignature !== lastEngineSignature;
  lastEngineSignature = nextEngineSignature;

  document.body.classList.toggle('auth-mode', next.phase !== 'signedIn');
  updateChrome();

  if (engineChanged) {
    if (previous && previous.phase !== next.phase) hasRendered = false;
    if (previous && shouldDeferRender()) {
      pendingRender = true;
    } else {
      pendingRender = false;
      renderView();
    }
    if (previous && previous.phase !== 'signedIn' && next.phase === 'signedIn' && section === 'billing') {
      window.hunao.refreshBilling(false);
    }
  }
}

function shouldDeferRender() {
  const active = document.activeElement;
  if (!active || !els.viewRoot.contains(active)) return false;
  return active.matches('input, select, textarea');
}

function updateChrome() {
  if (!state) return;

  document.querySelectorAll('.nav-item').forEach((item) => {
    item.classList.toggle('active', item.dataset.section === section);
  });

  const instanceCount = Array.isArray(state.instances) ? state.instances.length : 0;
  if (els.navCount) els.navCount.textContent = String(instanceCount);
  if (els.titlebarDemo) els.titlebarDemo.hidden = !state.isDemo;

  const status = els.titlebarStatus;
  if (!status) return;
  status.classList.remove('is-busy', 'is-offline');
  let text = '未连接 AutoDL';
  if (state.phase === 'checking') {
    text = '正在连接 AutoDL…';
    status.classList.add('is-busy');
  } else if (state.phase === 'signedIn') {
    if (state.isDemo) {
      text = '演示模式 · 本地数据';
    } else if (state.monitoringPaused) {
      text = '监控已暂停';
      status.classList.add('is-offline');
    } else if (state.isRefreshing) {
      text = '正在同步…';
      status.classList.add('is-busy');
    } else if (state.selectedInstance) {
      text = `${state.selectedInstance.name} · ${state.pollInterval}s 刷新`;
    } else {
      text = `实时监控 · ${state.pollInterval}s`;
    }
  } else {
    status.classList.add('is-offline');
  }
  status.innerHTML = `<i class="status-dot"></i><span>${esc(text)}</span>`;
}

function navigate(target) {
  if (!SECTIONS.includes(target)) return;
  const changed = target !== section;
  section = target;
  if (changed) {
    hasRendered = false;
    els.mainScroll.scrollTop = 0;
  }
  if (state) {
    updateChrome();
    if (state.phase === 'signedIn') {
      renderView();
      if (target === 'billing') window.hunao.refreshBilling(false);
    }
  }
}

function renderView() {
  if (!state) return;
  const animate = !hasRendered;
  hasRendered = true;
  els.viewRoot.classList.toggle('no-enter', !animate);

  if (state.phase !== 'signedIn') {
    els.viewRoot.innerHTML = authView()+(state.accounts?.length>1?'<select data-switch>'+options(state.accounts,state.account)+'</select>':'');
    return;
  }

  if (quick) { els.viewRoot.innerHTML=panelView(); return; }
  let html = '';
  switch (section) {
    case 'billing':
      html = billingView();
      break;
    case 'settings':
      html = settingsView();
      break;
    default:
      html = dashboardView();
      break;
  }
  els.viewRoot.innerHTML = html;
  afterRender();
}

function afterRender() {
  if (section === 'billing') attachChartHover();
}

// -------------------------------------------------------------- primitives

function esc(value) {
  return String(value == null ? '' : value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function icon(name, className = 'icon') {
  return `<svg class="${className}" aria-hidden="true"><use href="#icon-${name}"></use></svg>`;
}

function pill(label, tint, withDot = true) {
  return `<span class="pill tint-${tint}${withDot ? '' : ' no-dot'}">${esc(label)}</span>`;
}

function currency(value) {
  return `¥${currencyFormatter.format(Number(value) || 0)}`;
}

function clamp01(value) {
  return Math.min(Math.max(Number(value) || 0, 0), 1);
}

function rgba(hex, alpha) {
  const value = hex.replace('#', '');
  const full = value.length === 3 ? value.split('').map((c) => c + c).join('') : value;
  const int = parseInt(full, 16);
  return `rgba(${(int >> 16) & 255}, ${(int >> 8) & 255}, ${int & 255}, ${alpha})`;
}

function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return '—';
  const mb = bytes / (1024 * 1024);
  return mb >= 1 ? `${mb.toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

function formatSpeed(bytes) {
  if (!bytes || bytes <= 0) return '0 KB/s';
  const mb = bytes / (1024 * 1024);
  return mb >= 1 ? `${mb.toFixed(1)} MB/s` : `${Math.max(1, Math.round(bytes / 1024))} KB/s`;
}

function formatStorage(bytes) {
  if (bytes == null || !Number.isFinite(Number(bytes))) return '—';
  const gib = Math.max(0, Number(bytes)) / 1073741824;
  if (gib >= 1024) return `${(gib / 1024).toFixed(2)} TB`;
  if (gib >= 100) return `${gib.toFixed(0)} GB`;
  return `${gib.toFixed(1)} GB`;
}

function formatDateTime(iso) {
  if (!iso) return '—';
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '—';
  return dateTimeFormatter.format(date);
}

function releaseSoon(countdown) {
  if (!countdown) return false;
  if (countdown === '已到期' || countdown === '今天') return true;
  const match = countdown.match(/^(\d+)\s*天后$/);
  return match ? Number(match[1]) <= 3 : false;
}

function emptyState(iconName, title, message, action = '') {
  return `<div class="empty">
    <div class="empty-icon">${icon(iconName)}</div>
    <h3>${esc(title)}</h3>
    <p>${esc(message)}</p>
    ${action}
  </div>`;
}

function pageHeader({ eyebrow, tint = '', date = '', title, badge = '', subtitle, actions = '' }) {
  const dateLine = date
    ? `<span class="hairline"></span><span class="date-label">${esc(date)}</span>`
    : '';
  return `<header class="page-header">
    <div>
      <div class="eyebrow-line"><span class="eyebrow ${tint ? `tint-${tint}` : ''}">${esc(eyebrow)}</span>${dateLine}</div>
      <div class="page-title-line"><h1 class="page-title">${esc(title)}</h1>${badge}</div>
      <p class="page-subtitle">${esc(subtitle)}</p>
    </div>
    <div class="header-actions">${actions}</div>
  </header>`;
}

function balanceChip() {
  const balance = state.balance;
  const low = Boolean(state.isLowBalance);
  const title = balance
    ? `现金 ${balance.formattedCash} · 代金券 ${balance.formattedVoucher} · 冻结 ${balance.formattedBlocked}`
    : '正在同步 AutoDL 账户余额';
  return `<div class="chip ${low ? 'is-warning' : ''}" title="${esc(title)}">
    ${icon(low ? 'alert' : 'wallet')}
    <div class="chip-copy">
      <span class="chip-label">可用余额</span>
      <span class="chip-value">${balance ? esc(balance.formattedAvailable) : '同步中'}</span>
    </div>
  </div>`;
}

function syncChip(busy, label) {
  const text = busy ? '同步中' : label || `${state.pollInterval}s 刷新`;
  return `<span class="status-chip ${busy ? 'is-busy' : ''}"><i class="dot"></i>${esc(text)}</span>`;
}

function iconButton(action, symbol, busy, title) {
  return `<button class="icon-btn ${busy ? 'is-busy' : ''}" type="button" data-action="${action}" title="${esc(
    title
  )}" aria-label="${esc(title)}">${icon(symbol)}</button>`;
}

// -------------------------------------------------------------------- auth

function authView() {
  const busy = Boolean(state.isLoggingIn) || state.phase === 'checking';
  const error = state.loginError;
  const loginWindowOpen = Boolean(state.loginWindowOpen);

  return `<div class="auth-view">
    <div class="auth-hero">
      <div class="auth-logo"><img src="../../assets/brand.png" alt="AutoDL监控器" draggable="false" /></div>
      <div class="auth-kicker">AutoDL监控器</div>
      <h1 class="auth-title">登录 AutoDL</h1>
      <p class="auth-lead">登录 AutoDL 后，AutoDL监控器会替你盯住实例状态与目标主机的空闲显卡。有卡就提醒，或者直接帮你开机抢下。</p>
      <ul class="auth-points">
        <li class="auth-point"><span class="point-icon">${icon('key')}</span><span>应用内完成 AutoDL 登录，自动读取登录凭证</span></li>
        <li class="auth-point"><span class="point-icon">${icon('scope')}</span><span>锁定目标主机，盯住空闲 GPU 与实例资源</span></li>
        <li class="auth-point"><span class="point-icon">${icon('bolt')}</span><span>有卡自动开机，或者只发送桌面通知</span></li>
      </ul>
    </div>

    <div class="auth-card">
      <span class="card-eyebrow tint-aqua">Connect Account</span>
      <h2>连接你的 AutoDL</h2>
      <p class="auth-desc">使用 AutoDL 账号登录。Token 只会保存在这台电脑上，不经由任何第三方服务器。</p>

      <button class="btn primary block" type="button" data-action="browser-login" ${busy ? 'disabled' : ''}>
        ${busy ? '<span class="spinner"></span>' : icon('google')}
        ${busy ? '正在验证账号…' : '浏览器授权（推荐）'}
      </button>
      <p class="auth-hint">会打开应用内登录窗口；登录成功后自动完成连接，无需复制粘贴 Token。</p>

      ${
        loginWindowOpen
          ? `<div class="update-checking"><span class="spinner"></span><span>登录窗口已打开，完成登录后会自动同步。</span></div>`
          : ''
      }

      <div class="divider">或使用 Token</div>

      <details class="token-details" ${error ? 'open' : ''}>
        <summary>手动填写 AutoDL Token</summary>
        <div class="token-body">
          <div class="field">
            ${icon('key')}
            <input id="token-input" type="password" placeholder="粘贴 AutoDL Token" autocomplete="off" spellcheck="false" ${busy ? 'disabled' : ''} />
          </div>
          <button class="btn block" type="button" data-action="manual-login" ${busy ? 'disabled' : ''}>连接 AutoDL</button>
          <p class="auth-hint">在 AutoDL 控制台「设置 → 开发者 Token」中获取。</p>
        </div>
      </details>

      ${error ? `<div class="auth-error">${esc(error)}</div>` : ''}

      <div class="auth-note">
        ${icon('shield')}
        <span>Token 仅保存在本机，Windows 上使用系统 DPAPI 加密；AutoDL监控器 只通过 AutoDL 官方接口读取数据。</span>
      </div>
    </div>
  </div>`;
}

async function submitManualToken() {
  const input = document.getElementById('token-input');
  const value = input ? input.value.trim() : '';
  if (!value) {
    showToast({ kind: 'warning', title: '请填写 Token', message: '在 AutoDL 控制台获取 Token 后再连接。' });
    if (input) input.focus();
    return;
  }
  if (input) input.blur();
  try {
    const result = await window.hunao.signIn(value);
    if (result && !result.ok && result.error) {
      showToast({ kind: 'error', title: '连接失败', message: result.error });
    }
  } catch (error) {
    showToast({ kind: 'error', title: '连接失败', message: String(error && error.message ? error.message : error) });
  }
}

async function confirmLogout() {
  const confirmed = await window.hunao.confirm({
    title: '退出 AutoDL 登录',
    message: '确定要退出当前 AutoDL 账号吗？',
    detail: '退出后自动监控会暂停，保存在本机的 Token 会被删除。',
    confirmLabel: '退出登录',
    cancelLabel: '取消',
  });
  if (!confirmed) return;
  await window.hunao.logout();
  navigate('dashboard');
}

// --------------------------------------------------------------- dashboard

function jupyterUrl(domain) {
  if (!domain) return '';
  return /^https?:\/\//i.test(domain) ? domain : `https://${domain}`;
}

function copyValue(value, successTitle) {
  if (!value) {
    showToast({ kind: 'warning', title: '暂无可复制内容', message: 'AutoDL 还没有返回这条信息。' });
    return;
  }
  window.hunao.copyText(value);
  showToast({ kind: 'success', title: successTitle, message: value });
}

function openJupyter(url) {
  if (!url) return;
  window.hunao.openExternal(url);
}

async function confirmPowerOff(id) {
  const instance = (state.instances || []).find((item) => item.id === id);
  if (!instance) return;
  if (instance.state !== 'running') {
    window.hunao.powerOff(id);
    return;
  }
  const confirmed = await window.hunao.confirm({
    title: '关闭实例？',
    message: `确定要关闭「${instance.name}」吗？`,
    detail: state.autoStartEnabled
      ? '自动开机已开启，检测到空闲显卡后AutoDL监控器 会再次帮你开机。'
      : '关闭后实例将停止计费，但当前训练任务也会中止。',
    confirmLabel: '关机',
    cancelLabel: '取消',
  });
  if (confirmed) window.hunao.powerOff(id);
}

// ----------------------------------------------------------------- billing

function billingView() {
  const snapshot = state.billing;
  const busy = state.isBillingLoading;
  const actions = `
    ${snapshot ? `<span class="status-chip" title="账单同步时间"><i class="dot"></i>同步于 ${esc(snapshot.fetchedLabel)}</span>` : ''}
    <button class="btn ghost sm" type="button" data-action="open-billing-console">${icon('external')}完整账单</button>
    ${iconButton('billing-refresh', 'refresh', busy, '刷新账单')}
  `;

  let body = '';
  if (snapshot) {
    body = `${billingSummary(snapshot)}
      ${
        snapshot.recordCount === 0
          ? `<section class="card">${emptyState('billing', '暂无账单流水', '实例产生消费后，这里会显示每日消费与 GPU 构成。')}</section>`
          : `${chartCard(snapshot)}
            <div class="billing-bottom">
              ${compositionCard(snapshot)}
              ${billsCard(snapshot)}
            </div>`
      }`;
  } else if (state.billingError) {
    body = `<section class="card billing-error">
      ${icon('alert')}
      <h3>账单同步失败</h3>
      <p>${esc(state.billingError)}</p>
      <button class="btn" type="button" data-action="billing-refresh">${icon('refresh')}重新同步</button>
    </section>`;
  } else {
    body = `<section class="card loading-card"><span class="spinner"></span><span>正在同步 AutoDL 账单…</span></section>`;
  }

  return `<div class="page">
    ${pageHeader({
      eyebrow: 'Billing Ledger',
      tint: 'amber',
      title: '账单',
      badge: pill(snapshot ? `近 ${billingRange} 天` : '同步中', snapshot ? 'amber' : 'muted'),
      subtitle: '每一度电、每一张卡，都算得明明白白。',
      actions,
    })}
    ${state.billingError && snapshot ? `<div class="banner">${icon('alert')}<span>${esc(state.billingError)}</span><button class="btn ghost sm" type="button" data-action="billing-refresh">重试</button></div>` : ''}
    ${body}
  </div>`;
}

function billingSummary(snapshot) {
  const summary = snapshot.summary || {};
  const days = snapshot.series30.slice(-billingRange);
  const total = days.reduce((sum, day) => sum + day.amount, 0);
  const average = days.length ? total / days.length : 0;
  const daysRemaining = summary.daysRemaining;
  const totalClass = total > 0 ? 'grad-text' : '';

  return `<div class="billing-summary">
    <section class="card spend-card glow-mint">
      <div class="spend-head">
        <div class="card-heading">
          <span class="card-eyebrow tint-mint">Spending Pulse</span>
          <h2 class="card-title">近 ${billingRange} 天消费</h2>
        </div>
        <span class="spend-average">${icon('billing')}日均 ${currency(average)}</span>
      </div>
      <div class="spend-total ${totalClass}">${currency(total)}</div>
      <div class="spend-stats">
        ${spendStat('今日', currency(summary.today), 'aqua')}
        ${spendStat('近 7 天', currency(summary.last7), 'mint')}
        ${spendStat('本月', currency(summary.month), 'violet')}
        ${spendStat(
          '余额可撑',
          daysRemaining == null ? '—' : `${daysRemaining} 天`,
          daysRemaining == null ? 'muted' : daysRemaining < 7 ? 'rose' : 'amber',
          '按最近 7 天的日均消费估算'
        )}
      </div>
    </section>
    ${walletCard(snapshot)}
  </div>`;
}

function spendStat(label, value, tint, help = '') {
  return `<div class="spend-stat" title="${esc(help)}"><span>${esc(label)}</span><strong class="${tint}">${esc(value)}</strong></div>`;
}

function walletCard() {
  const balance = state.balance;
  const cash = Math.max((balance && balance.cash) || 0, 0);
  const voucher = Math.max((balance && balance.voucher) || 0, 0);
  const blocked = Math.max((balance && balance.blocked) || 0, 0);
  const total = cash + voucher + blocked;

  const segment = (value, kind) =>
    total > 0 && value > 0 ? `<i class="${kind}" style="width:${(value / total) * 100}%"></i>` : '';

  return `<section class="card wallet-card glow-aqua">
    <div class="card-head">
      <div class="card-heading">
        <span class="card-eyebrow tint-aqua">Wallet</span>
        <h2 class="card-title">账户余额</h2>
      </div>
      ${icon('wallet')}
    </div>
    <div class="wallet-value">${balance ? esc(balance.formattedAvailable) : '同步中'}</div>
    <div class="wallet-label">${balance ? '现金 + 代金券可用' : '正在同步钱包'}</div>
    <div class="wallet-bar">
      ${segment(cash, 'cash')}${segment(voucher, 'voucher')}${segment(blocked, 'blocked')}
    </div>
    <div class="wallet-legend">
      <span><i class="legend-dot" style="background:var(--mint)"></i>现金<strong>${balance ? esc(balance.formattedCash) : '—'}</strong></span>
      <span><i class="legend-dot" style="background:var(--aqua)"></i>代金券<strong>${balance ? esc(balance.formattedVoucher) : '—'}</strong></span>
      <span><i class="legend-dot" style="background:rgba(255,194,87,0.7)"></i>冻结<strong>${balance ? esc(balance.formattedBlocked) : '—'}</strong></span>
    </div>
  </section>`;
}

function chartCard(snapshot) {
  const days = snapshot.series30.slice(-billingRange);
  const total = days.reduce((sum, day) => sum + day.amount, 0);
  const average = days.length ? total / days.length : 0;
  const max = Math.max(...days.map((day) => day.amount), 1);
  const scale = max * 1.12;
  const gap = days.length > 14 ? '3px' : '6px';
  const last = days[days.length - 1] || null;

  const bars = days
    .map(
      (day, index) => `<div class="chart-bar ${day.isToday ? 'today' : ''}" data-index="${index}"
        data-label="${esc(day.label)}" data-amount="${esc(currency(day.amount))}">
        <i style="--bar-height:${((day.amount / scale) * 100).toFixed(2)}%"></i>
      </div>`
    )
    .join('');

  const labels = days
    .map((day, index) => {
      const visible = days.length <= 14 || index % 5 === 0 || index === days.length - 1;
      return `<span class="${day.isToday ? 'today' : ''}">${visible ? esc(day.label) : ''}</span>`;
    })
    .join('');

  const grid = [0, 25, 50, 75]
    .map((top) => `<i style="top:${top}%"></i>`)
    .join('');

  return `<section class="card chart-card glow-aqua">
    <div class="chart-head">
      <div class="card-heading">
        <span class="card-eyebrow tint-aqua">Daily Burn</span>
        <h2 class="card-title">每日消费</h2>
      </div>
      <span class="chart-hover" id="chart-hover">
        <span>${esc(last ? last.label : '—')}</span><strong>${currency(last ? last.amount : 0)}</strong>
      </span>
      <div class="range-toggle">
        <button type="button" class="${billingRange === 14 ? 'active' : ''}" data-action="set-range" data-range="14">14 天</button>
        <button type="button" class="${billingRange === 30 ? 'active' : ''}" data-action="set-range" data-range="30">30 天</button>
      </div>
    </div>
    <div class="chart-area" id="billing-chart">
      <div class="chart-grid">${grid}</div>
      <div class="chart-average" style="bottom:${((average / scale) * 100).toFixed(2)}%">区间日均 ${currency(average)}</div>
      <div class="chart-bars" style="--chart-gap:${gap}">${bars}</div>
    </div>
    <div class="chart-labels" style="--chart-gap:${gap}">${labels}</div>
    <div class="chart-foot">
      <span class="chart-legend"><i class="dot"></i>每日消费<i class="line"></i>区间日均线 ${currency(average)}</span>
      <span>悬停柱形查看当日金额 · 单位：元</span>
    </div>
  </section>`;
}

function compositionCard(snapshot) {
  const slices = (snapshot.gpuSlices || []).slice(0, 5);
  const total = slices.reduce((sum, slice) => sum + slice.amount, 0);

  const bar = slices
    .map((slice, index) => `<i style="width:${Math.max(2, (slice.amount / Math.max(total, 0.01)) * 100)}%;background:${PALETTE[index % PALETTE.length]}"></i>`)
    .join('');

  const rows = slices
    .map(
      (slice, index) => `<div class="slice-row">
        <i class="slice-dot" style="background:${PALETTE[index % PALETTE.length]}"></i>
        <span class="slice-label" title="${esc(slice.label)}">${esc(slice.label)}</span>
        <span class="slice-percent">${slice.percent}%</span>
        <span class="slice-amount">${currency(slice.amount)}</span>
      </div>`
    )
    .join('');

  return `<section class="card composition-card glow-violet">
    <div class="card-head">
      <div class="card-heading">
        <span class="card-eyebrow tint-violet">Where It Goes</span>
        <h2 class="card-title">消费构成</h2>
      </div>
      <span class="composition-tag">近 30 天</span>
    </div>
    ${
      slices.length
        ? `<div class="slice-bar">${bar}</div>
          <div class="slice-rows">${rows}</div>
          <div class="composition-foot">${icon('bolt')}共 ${snapshot.chargeCount} 笔消费流水 · 按 GPU 型号统计</div>`
        : emptyState('billing', '暂无消费构成', '实例产生消费后，这里会按 GPU 型号拆分。')
    }
  </section>`;
}

function billsCard(snapshot) {
  const bills = snapshot.recent || [];
  const rows = bills
    .map(
      (bill) => `<div class="bill-row" title="${esc(bill.detailHelp || bill.subtitle)}">
        <span class="bill-icon tint-${bill.tint}">${icon(bill.symbol || 'bolt')}</span>
        <div class="bill-copy">
          <div class="bill-title-row">
            <strong title="${esc(bill.title)}">${esc(bill.title)}</strong>
            ${bill.discountLabel ? `<span class="bill-saving">${esc(bill.discountLabel)}</span>` : ''}
          </div>
          <div class="bill-sub">${esc(bill.subtitle)}</div>
        </div>
        <span class="bill-amount ${bill.isOutflow ? 'outflow' : 'inflow'}">${esc(bill.signedAmountLabel)}</span>
      </div>`
    )
    .join('');

  return `<section class="card bills-card glow-amber">
    <div class="bills-head">
      <div class="card-heading">
        <span class="card-eyebrow tint-amber">Recent Ledger</span>
        <h2 class="card-title">最近账单</h2>
      </div>
      <button class="btn ghost sm" type="button" data-action="open-billing-console">全部 ${icon('chevron-right')}</button>
    </div>
    ${bills.length ? `<div class="bills-list">${rows}</div>` : emptyState('billing', '暂无账单', '同步完成后这里会显示最近的消费流水。')}
  </section>`;
}

function setBillingRange(value) {
  if (![14, 30].includes(value) || value === billingRange) return;
  billingRange = value;
  renderView();
}

function attachChartHover() {
  const chart = document.getElementById('billing-chart');
  if (!chart) return;
  const bars = chart.querySelectorAll('.chart-bar');
  const last = bars[bars.length - 1];
  chart.addEventListener('mouseover', (event) => {
    const bar = event.target.closest('.chart-bar');
    if (!bar) return;
    updateChartHover(bar.dataset.label, bar.dataset.amount);
  });
  chart.addEventListener('mouseleave', () => {
    if (last) updateChartHover(last.dataset.label, last.dataset.amount);
  });
}

function updateChartHover(label, amount) {
  const hover = document.getElementById('chart-hover');
  if (!hover) return;
  hover.innerHTML = `<span>${esc(label)}</span><strong>${esc(amount)}</strong>`;
}

// ---------------------------------------------------------------- settings

async function saveLowBalance() {
  const input = document.getElementById('low-balance-input');
  if (!input) return;
  const value = Number(input.value);
  if (!Number.isFinite(value) || value < 1 || value > 10000) {
    showToast({ kind: 'warning', title: '阈值无效', message: '请输入 1 到 10000 之间的金额。' });
    input.focus();
    return;
  }
  await window.hunao.setLowBalanceThreshold(value);
  showToast({ kind: 'success', title: '余额提醒已更新', message: `可用余额低于 ${currency(value)} 时提醒你。` });
}

// ------------------------------------------------------------------ toasts

function showToast(toast) {
  if (!toast || !toast.title) return;
  const kind = ['success', 'warning', 'error'].includes(toast.kind) ? toast.kind : 'info';

  while (els.toastRoot.children.length >= 4) {
    els.toastRoot.firstElementChild.remove();
  }

  const element = document.createElement('div');
  element.className = `toast ${kind}`;
  element.innerHTML = `<div class="toast-icon">${icon(TOAST_ICONS[kind] || 'info')}</div>
    <div class="toast-copy">
      <div class="toast-title">${esc(toast.title)}</div>
      ${toast.message ? `<div class="toast-message">${esc(toast.message)}</div>` : ''}
    </div>
    <button class="toast-close" type="button" data-action="dismiss-toast" aria-label="关闭通知">${icon('x')}</button>`;
  els.toastRoot.appendChild(element);

  window.setTimeout(() => dismissToast(element), 5600);
}

function dismissToast(element) {
  if (!element || !element.isConnected || element.classList.contains('is-leaving')) return;
  element.classList.add('is-leaving');
  window.setTimeout(() => element.remove(), 240);
}
