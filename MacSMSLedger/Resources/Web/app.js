const state = {
  categories: [], budgets: null,
  pending: [], pendingCursor: null,
  transactions: [], transactionCursor: null
};
const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];

const money = (minor) => new Intl.NumberFormat('en-AU', { style: 'currency', currency: 'AUD' }).format(minor / 100);
const ledgerTimeZone = 'Australia/Sydney';
const displayDate = (value) => new Intl.DateTimeFormat('zh-CN', {
  timeZone: ledgerTimeZone, year: 'numeric', month: 'short', day: 'numeric'
}).format(new Date(value));
const inputDate = (value = new Date()) => {
  const date = new Date(value);
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en', {
    timeZone: ledgerTimeZone, year: 'numeric', month: '2-digit', day: '2-digit'
  }).formatToParts(date).filter(part => part.type !== 'literal').map(part => [part.type, part.value]));
  return `${parts.year}-${parts.month}-${parts.day}`;
};
const ledgerDateOffset = (offset) => {
  const [year, month, day] = inputDate().split('-').map(Number);
  const shifted = new Date(Date.UTC(year, month - 1, day + offset));
  return `${shifted.getUTCFullYear()}-${String(shifted.getUTCMonth() + 1).padStart(2, '0')}-${String(shifted.getUTCDate()).padStart(2, '0')}`;
};
function setDefaultTransactionDateRange() {
  $('#filter-from').value = ledgerDateOffset(-7);
  $('#filter-to').value = ledgerDateOffset(0);
}
function setDefaultDashboardMonth() {
  const month = inputDate().slice(0, 7);
  $('#dashboard-month-select').innerHTML = `<option value="${month}">${month}</option>`;
  $('#dashboard-month-select').value = month;
}
const escapeHTML = (value = '') => String(value).replace(/[&<>'"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', "'": '&#39;', '"': '&quot;' }[c]));

async function api(path, options = {}) {
  const response = await fetch(path, {
    credentials: 'same-origin',
    headers: options.body && !(options.body instanceof Blob)
      ? { 'Content-Type': 'application/json', ...(options.headers || {}) }
      : options.headers,
    ...options
  });
  const type = response.headers.get('content-type') || '';
  const payload = type.includes('json') ? await response.json() : await response.text();
  if (response.status === 401 && path !== '/api/login') showLogin();
  if (!response.ok) throw new Error(payload.message || payload || `请求失败 (${response.status})`);
  return payload;
}

function showLogin() {
  $('#app-view').classList.add('hidden');
  $('#login-view').classList.remove('hidden');
  setTimeout(() => $('#pin').focus(), 50);
}

async function showApp() {
  $('#login-view').classList.add('hidden');
  $('#app-view').classList.remove('hidden');
  await refreshAll();
}

function toast(message) {
  const node = $('#toast');
  node.textContent = message;
  node.classList.remove('hidden');
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => node.classList.add('hidden'), 3000);
}

async function refreshAll() {
  try {
    const [dashboard, categories, budgets] = await Promise.all([
      api(dashboardPath()), api('/api/categories'), api('/api/budgets')
    ]);
    state.categories = categories;
    state.budgets = budgets;
    renderDashboard(dashboard);
    populateCategorySelect();
    renderBudgetForm();
    await Promise.all([loadPending(true), loadTransactions(true)]);
  } catch (error) { toast(error.message); }
}

function dashboardPath() {
  const month = $('#dashboard-month-select').value;
  return month ? `/api/dashboard?month=${encodeURIComponent(month)}` : '/api/dashboard';
}

async function loadDashboard() {
  try { renderDashboard(await api(dashboardPath())); }
  catch (error) { toast(error.message); }
}

function renderDashboard(data) {
  const monthSelect = $('#dashboard-month-select');
  monthSelect.innerHTML = (data.availableMonths || [data.month]).map(month =>
    `<option value="${escapeHTML(month)}" ${month === data.month ? 'selected' : ''}>${escapeHTML(month)}</option>`
  ).join('');
  $('#dashboard-month').textContent = data.month;
  $('#dashboard-total').textContent = money(data.confirmedExpenseMinor);
  $('#dashboard-count').textContent = data.transactionCount;
  $('#dashboard-pending').textContent = data.pendingCount;
  const badge = $('#pending-badge');
  badge.textContent = data.pendingCount;
  badge.classList.toggle('hidden', data.pendingCount === 0);

  const overall = $('#overall-budget');
  overall.classList.toggle('hidden', data.totalBudgetMinor == null);
  if (data.totalBudgetMinor != null) {
    const percentage = data.totalBudgetMinor > 0 ? data.confirmedExpenseMinor / data.totalBudgetMinor * 100 : 0;
    $('#budget-summary').textContent = `${money(data.confirmedExpenseMinor)} / ${money(data.totalBudgetMinor)} · 剩余 ${money(data.remainingMinor)}`;
    $('#budget-progress').style.width = `${Math.min(100, percentage)}%`;
    $('#budget-progress').classList.toggle('over', percentage > 100);
  }

  const root = $('#category-breakdown');
  if (!data.byCategory.length) {
    root.className = 'category-list empty-state';
    root.textContent = '暂无已确认支出';
  } else {
    root.className = 'category-list';
    const max = Math.max(1, ...data.byCategory.map(x => x.budgetMinor || x.amountMinor));
    root.innerHTML = data.byCategory.map(item => {
      const denominator = item.budgetMinor || max;
      const percentage = item.amountMinor / denominator * 100;
      const detail = item.budgetMinor == null
        ? money(item.amountMinor)
        : `${money(item.amountMinor)} / ${money(item.budgetMinor)} · 剩余 ${money(item.remainingMinor)}`;
      const merchants = (item.merchants || []).map(merchant => `
        <div class="merchant-total"><span>${escapeHTML(merchant.merchant)} <small>${merchant.transactionCount} 笔</small></span><strong>${money(merchant.amountMinor)}</strong></div>`
      ).join('');
      return `<div class="category-row"><strong>${escapeHTML(item.category)}</strong><span>${detail}</span>
        <div class="progress-track"><div class="progress-fill ${percentage > 100 ? 'over' : ''}" style="width:${Math.min(100, Math.max(3, percentage))}%"></div></div>
        ${merchants ? `<div class="merchant-breakdown">${merchants}</div>` : ''}</div>`;
    }).join('');
  }

  const trend = data.trend || [];
  const maxTrend = Math.max(1, ...trend.map(x => Math.max(x.expenseMinor, x.totalBudgetMinor || 0)));
  $('#monthly-trend').innerHTML = trend.map(item => `
    <div class="trend-column" title="${escapeHTML(item.month)}：${money(item.expenseMinor)}，${item.transactionCount} 笔">
      <div class="trend-bar-wrap">
        ${item.totalBudgetMinor == null ? '' : `<div class="trend-budget-marker" title="月预算 ${money(item.totalBudgetMinor)}" style="bottom:${Math.min(100, item.totalBudgetMinor / maxTrend * 100)}%"></div>`}
        <div class="trend-bar" style="height:${Math.max(3, item.expenseMinor / maxTrend * 100)}%"></div>
      </div>
      <span class="trend-value">${money(item.expenseMinor)}</span><strong>${escapeHTML(item.month.slice(5))}月</strong>
    </div>`).join('');
}

function categoryOptions(selected) {
  return `<option value="">未分类</option>` + state.categories.map(category =>
    `<option value="${category.id}" ${String(selected ?? '') === String(category.id) ? 'selected' : ''}>${escapeHTML(category.name)}</option>`
  ).join('');
}

function queryPath(base, cursor, includeFilters = false) {
  const query = new URLSearchParams({ limit: '50' });
  if (cursor) query.set('cursor', cursor);
  if (includeFilters && $('#filter-from').value) query.set('from', $('#filter-from').value);
  if (includeFilters && $('#filter-to').value) query.set('to', $('#filter-to').value);
  return `${base}?${query}`;
}

async function loadPending(reset = false) {
  const page = await api(queryPath('/api/pending', reset ? null : state.pendingCursor));
  state.pending = reset ? page.items : [...state.pending, ...page.items];
  state.pendingCursor = page.nextCursor;
  renderPending(state.pending);
  $('#pending-more').classList.toggle('hidden', !page.nextCursor);
}

async function loadTransactions(reset = false) {
  const page = await api(queryPath('/api/transactions', reset ? null : state.transactionCursor, true));
  state.transactions = reset ? page.items : [...state.transactions, ...page.items];
  state.transactionCursor = page.nextCursor;
  renderTransactions(state.transactions);
  $('#transaction-more').classList.toggle('hidden', !page.nextCursor);
}

function renderPending(items) {
  const root = $('#pending-list');
  if (!items.length) { root.innerHTML = '<div class="empty-state">没有待确认交易</div>'; return; }
  root.innerHTML = items.map(item => `
    <article class="transaction-card" data-id="${item.id}">
      <div><h3>${escapeHTML(item.merchantRaw)}</h3><div class="transaction-meta">${displayDate(item.purchasedAt)} · 卡尾号 ${escapeHTML(item.cardLast4 || '—')} · ${escapeHTML(item.paymentMethod || '')}</div></div>
      <div class="amount">${money(item.amountMinor)}</div>
      <div class="pending-editor"><label>确认商户</label><input class="pending-merchant" value="${escapeHTML(item.merchantNormalized)}" maxlength="120">
        <div class="raw-merchant">银行原文：${escapeHTML(item.merchantRaw)}</div></div>
      <div class="transaction-actions"><select class="pending-category" aria-label="交易分类">${categoryOptions(item.categoryID)}</select>
        <button class="ghost ignore-button">忽略</button><button class="primary confirm-button" style="margin-top:0;width:auto">确认</button></div>
      <label style="grid-column:1/-1;margin:0"><input class="create-rule" type="checkbox" style="width:auto"> 以后同名商户自动选择此分类</label>
      <label style="grid-column:1/-1;margin:0"><input class="remember-merchant" type="checkbox" checked style="width:auto"> 记住店名，后续同一银行商户自动使用</label>
    </article>`).join('');
}

function renderTransactions(items) {
  const root = $('#transaction-list');
  if (!items.length) { root.innerHTML = '<div class="empty-state">当前范围没有已确认交易</div>'; return; }
  root.innerHTML = items.map(item => `
    <article class="transaction-card" data-id="${item.id}">
      <div><h3>${escapeHTML(item.merchantNormalized)}</h3><div class="transaction-meta">${displayDate(item.purchasedAt)} · ${escapeHTML(item.categoryName || '未分类')} · ${item.sourceGUID ? '短信' : '手动'}</div></div>
      <div class="amount">${money(item.amountMinor)}</div>
      ${item.note ? `<div class="transaction-meta">${escapeHTML(item.note)}</div>` : '<div></div>'}
      <div class="transaction-actions"><button class="ghost edit-button">编辑</button><button class="ghost danger delete-button">删除</button></div>
    </article>`).join('');
}

function populateCategorySelect() { $('#category').innerHTML = categoryOptions($('#category').value); }

function renderBudgetForm() {
  $('#monthly-budget').value = state.budgets?.monthlyTotalMinor == null ? '' : (state.budgets.monthlyTotalMinor / 100).toFixed(2);
  const limits = new Map((state.budgets?.categories || []).map(x => [String(x.categoryID), x.monthlyLimitMinor]));
  $('#category-budget-fields').innerHTML = state.categories.map(category => `
    <label>分类：${escapeHTML(category.name)}
      <input class="category-budget" data-category-id="${category.id}" type="number" min="0.01" step="0.01" inputmode="decimal"
        value="${limits.has(String(category.id)) ? (limits.get(String(category.id)) / 100).toFixed(2) : ''}" placeholder="不设置">
    </label>`).join('');
}

async function saveBudgets(event) {
  event.preventDefault();
  const totalValue = $('#monthly-budget').value.trim();
  const monthlyTotalMinor = totalValue ? Math.round(Number(totalValue) * 100) : null;
  const categories = $$('.category-budget').filter(input => input.value.trim()).map(input => ({
    categoryID: Number(input.dataset.categoryId), monthlyLimitMinor: Math.round(Number(input.value) * 100)
  }));
  if ((monthlyTotalMinor != null && (!Number.isSafeInteger(monthlyTotalMinor) || monthlyTotalMinor <= 0)) ||
      categories.some(x => !Number.isSafeInteger(x.monthlyLimitMinor) || x.monthlyLimitMinor <= 0)) {
    $('#budget-error').textContent = '预算必须是大于零的有效金额'; return;
  }
  try {
    state.budgets = await api('/api/budgets', { method: 'PUT', body: JSON.stringify({ monthlyTotalMinor, categories }) });
    $('#budget-error').textContent = '';
    toast('预算已保存');
    await refreshAll();
  } catch (error) { $('#budget-error').textContent = error.message; }
}

async function confirmPending(card) {
  const category = card.querySelector('.pending-category').value;
  const merchant = card.querySelector('.pending-merchant').value.trim();
  if (!merchant) { toast('商户不能为空'); return; }
  try {
    await api(`/api/transactions/${card.dataset.id}/confirm`, { method: 'POST', body: JSON.stringify({
      categoryID: category ? Number(category) : null, merchantNormalized: merchant,
      createRule: card.querySelector('.create-rule').checked,
      rememberMerchant: card.querySelector('.remember-merchant').checked
    }) });
    toast('交易已确认'); await refreshAll();
  } catch (error) { toast(error.message); }
}

async function ignorePending(card) {
  if (!confirm('忽略这笔短信识别结果？')) return;
  try { await api(`/api/transactions/${card.dataset.id}/ignore`, { method: 'POST' }); toast('已忽略'); await refreshAll(); }
  catch (error) { toast(error.message); }
}

function openTransactionDialog(item = null) {
  $('#transaction-id').value = item?.id || '';
  $('#dialog-title').textContent = item ? '编辑交易' : '手动记账';
  $('#merchant').value = item?.merchantNormalized || '';
  $('#amount').value = item ? (item.amountMinor / 100).toFixed(2) : '';
  $('#date').value = inputDate(item?.purchasedAt);
  $('#category').innerHTML = categoryOptions(item?.categoryID);
  $('#note').value = item?.note || '';
  $('#remember-merchant-row').classList.toggle('hidden', !item?.sourceGUID);
  $('#remember-merchant').checked = Boolean(item?.sourceGUID);
  $('#form-error').textContent = '';
  $('#transaction-dialog').showModal();
}

async function saveTransaction(event) {
  event.preventDefault();
  const id = $('#transaction-id').value;
  const amountMinor = Math.round(Number($('#amount').value) * 100);
  const payload = { merchant: $('#merchant').value.trim(), amountMinor,
    purchasedDate: $('#date').value,
    categoryID: $('#category').value ? Number($('#category').value) : null, note: $('#note').value.trim() || null,
    rememberMerchant: Boolean(id) && !$('#remember-merchant-row').classList.contains('hidden') && $('#remember-merchant').checked };
  if (!payload.merchant || !Number.isSafeInteger(amountMinor) || amountMinor <= 0) {
    $('#form-error').textContent = '请填写有效商户和金额'; return;
  }
  try {
    await api(id ? `/api/transactions/${id}` : '/api/transactions/manual', { method: id ? 'PUT' : 'POST', body: JSON.stringify(payload) });
    $('#transaction-dialog').close(); toast(id ? '交易已更新' : '交易已添加'); await refreshAll();
  } catch (error) { $('#form-error').textContent = error.message; }
}

async function deleteTransaction(id) {
  if (!confirm('永久删除这笔交易及其关联短信导入记录？此操作不能撤销。')) return;
  try { await api(`/api/transactions/${id}`, { method: 'DELETE' }); toast('交易已删除'); await refreshAll(); }
  catch (error) { toast(error.message); }
}

async function restoreBackup() {
  const file = $('#backup-file').files[0];
  if (!file) { toast('请先选择 JSON 备份'); return; }
  if (file.size > 50 * 1024 * 1024) { toast('备份文件不能超过 50 MiB'); return; }
  if (!confirm('恢复会验证后整体替换当前账本。备份含短信原文，且所有网页会话将退出。继续吗？')) return;
  if (!confirm('最后确认：当前账本将被完整备份内容替换，此操作不能撤销。')) return;
  try {
    await api('/api/backup/restore', { method: 'POST', body: file, headers: { 'Content-Type': 'application/json' } });
    state.transactions = []; state.pending = [];
    showLogin();
    $('#login-error').textContent = '账本恢复成功，请使用当前 Mac 菜单栏 PIN 重新登录。';
  } catch (error) { toast(error.message); }
}

function bindEvents() {
  $('#login-form').addEventListener('submit', async event => {
    event.preventDefault(); $('#login-error').textContent = '';
    try { await api('/api/login', { method: 'POST', body: JSON.stringify({ pin: $('#pin').value }) }); $('#pin').value = ''; await showApp(); }
    catch (error) { $('#login-error').textContent = error.message; }
  });
  $('#logout-button').addEventListener('click', async () => { await api('/api/logout', { method: 'POST' }); showLogin(); });
  $('#refresh-button').addEventListener('click', loadDashboard);
  $('#dashboard-month-select').addEventListener('change', loadDashboard);
  $('#add-button').addEventListener('click', () => openTransactionDialog());
  $('#dialog-close').addEventListener('click', () => $('#transaction-dialog').close());
  $('#transaction-form').addEventListener('submit', saveTransaction);
  $('#budget-form').addEventListener('submit', saveBudgets);
  $('#pending-more').addEventListener('click', () => loadPending(false).catch(error => toast(error.message)));
  $('#transaction-more').addEventListener('click', () => loadTransactions(false).catch(error => toast(error.message)));
  $('#transaction-filters').addEventListener('submit', event => { event.preventDefault(); loadTransactions(true).catch(error => toast(error.message)); });
  $('#filter-clear').addEventListener('click', () => { $('#filter-from').value = ''; $('#filter-to').value = ''; loadTransactions(true).catch(error => toast(error.message)); });
  $('#restore-button').addEventListener('click', restoreBackup);
  $$('.tabs button').forEach(button => button.addEventListener('click', () => {
    $$('.tabs button').forEach(x => x.classList.remove('active')); $$('.panel').forEach(x => x.classList.remove('active'));
    button.classList.add('active'); $(`#${button.dataset.tab}`).classList.add('active');
  }));
  document.addEventListener('click', event => {
    const card = event.target.closest('.transaction-card');
    if (!card) return;
    if (event.target.closest('.confirm-button')) confirmPending(card);
    if (event.target.closest('.ignore-button')) ignorePending(card);
    if (event.target.closest('.edit-button')) openTransactionDialog(state.transactions.find(x => x.id === card.dataset.id));
    if (event.target.closest('.delete-button')) deleteTransaction(card.dataset.id);
  });
}

document.addEventListener('DOMContentLoaded', async () => {
  bindEvents();
  setDefaultDashboardMonth();
  setDefaultTransactionDateRange();
  try { const status = await api('/api/status'); if (status.authenticated) await showApp(); else showLogin(); }
  catch (error) { showLogin(); $('#login-error').textContent = `无法连接 Mac 账本：${error.message}`; }
});
