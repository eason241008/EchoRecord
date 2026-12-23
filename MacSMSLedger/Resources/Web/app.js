const state = {
  categories: [], budgets: null,
  pendingCursor: null,
  transactions: [], transactionCursor: null,
  scheduledBills: [], billSuggestions: []
};
const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];

const currency = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'AUD' });
const money = minor => currency.format(minor / 100);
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
const listItems = (payload) => Array.isArray(payload) ? payload : (payload?.items || []);
const frequencyLabel = (frequency) => ({ weekly: '每周', monthly: '每月', yearly: '每年' }[frequency] || frequency || '—');
const minorInput = (value) => value == null ? '' : (value / 100).toFixed(2);
const parsedMinor = (value) => value.trim() ? Math.round(Number(value) * 100) : null;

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
  $$('dialog[open]').forEach(dialog => dialog.close());
  $('#pending-list').replaceChildren();
  $('#backup-file').value = '';
  state.budgets = null;
  $('#budget-form').hidden = true;
  $$('#settings details').forEach(details => details.open = false);
  $('#app-view').classList.add('hidden');
  $('#login-view').classList.remove('hidden');
  setTimeout(() => $('#pin').focus(), 50);
}

async function showApp() {
  const [categories, dashboard] = await Promise.all([api('/api/categories'), api(dashboardPath())]);
  state.categories = categories;
  renderDashboard(dashboard);
  showPanel('dashboard');
  $('#login-view').classList.add('hidden');
  $('#app-view').classList.remove('hidden');
}

function toast(message) {
  const node = $('#toast');
  node.textContent = message;
  node.classList.remove('hidden');
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => node.classList.add('hidden'), 3000);
}

function showPanel(tab) {
  const titles = { dashboard: '支出概览', pending: '待确认交易', transactions: '交易流水', settings: '更多' };
  $('#page-title').textContent = titles[tab];
  $('#dashboard-month-select').hidden = tab !== 'dashboard';
  $('[data-tab="settings"]').hidden = tab === 'settings';
  $('#logout-button').classList.toggle('hidden', tab !== 'settings');
  $$('.tabs button').forEach(button => {
    const selected = button.dataset.tab === tab;
    button.classList.toggle('active', selected);
    if (selected) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
  });
  window.scrollTo(0, 0);
  $$('.panel').forEach(panel => panel.classList.toggle('active', panel.id === tab));
}

async function selectPanel(tab) {
  showPanel(tab);
  try {
    if (tab === 'dashboard') await loadDashboard();
    if (tab === 'pending') await loadPending(true);
    if (tab === 'transactions') await loadTransactions(true);
    if (tab === 'settings') {
      if (!state.budgets) {
        state.budgets = await api('/api/budgets');
        renderBudgetForm();
        $('#budget-form').hidden = false;
      }
      await loadBills();
    }
  } catch (error) { toast(error.message); }
}

async function loadBills() {
  const [scheduled, suggestions] = await Promise.all([
    api('/api/scheduled-bills'), api('/api/scheduled-bill-suggestions')
  ]);
  state.scheduledBills = listItems(scheduled);
  state.billSuggestions = listItems(suggestions);
  renderScheduledBills();
  renderBillSuggestions();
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
    `<option value="${escapeHTML(month)}" ${month === data.month ? 'selected' : ''}>${escapeHTML(month.replace('-', ' 年 '))} 月</option>`
  ).join('');
  $('#dashboard-total').textContent = money(data.confirmedExpenseMinor);
  $('#dashboard-count').textContent = data.transactionCount;
  $('#average-expense').textContent = data.transactionCount
    ? money(Math.round(data.confirmedExpenseMinor / data.transactionCount)) : '—';
  $('#budget-remaining').textContent = data.remainingMinor == null ? '未设置' : money(data.remainingMinor);
  $('#budget-remaining').classList.toggle('danger', data.remainingMinor < 0);
  const badge = $('#pending-badge');
  badge.textContent = data.pendingCount;
  badge.classList.toggle('hidden', data.pendingCount === 0);

  $('#budget-notice').classList.toggle('hidden', data.totalBudgetMinor == null && !data.byCategory.some(item => item.budgetMinor != null));
  const overall = $('#overall-budget');
  overall.classList.toggle('hidden', data.totalBudgetMinor == null);
  if (data.totalBudgetMinor != null) {
    const percentage = data.totalBudgetMinor > 0 ? data.confirmedExpenseMinor / data.totalBudgetMinor * 100 : 0;
    $('#budget-summary').textContent = `${money(data.confirmedExpenseMinor)} / ${money(data.totalBudgetMinor)}`;
    $('#budget-progress').style.width = `${Math.min(100, percentage)}%`;
    $('#budget-progress').classList.toggle('over', percentage > 100);
  }

  const remainingBills = (data.scheduledOccurrences || []).filter(bill => !bill.isPaid);
  const transferNeededMinor = (data.byCategory || []).reduce((sum, item) => sum + Math.max(0, -(item.remainingMinor ?? 0)), 0);
  const projectedRemainingMinor = data.projectedMonthEndRemainingMinor;
  const forecast = $('#forecast-summary');
  forecast.classList.toggle('hidden', !remainingBills.length && !transferNeededMinor);
  $('#remaining-bills-total').textContent = money(data.scheduledRemainingMinor || 0);
  $('#remaining-bills-count').textContent = `${remainingBills.length} 笔`;
  $('#projected-balance').textContent = projectedRemainingMinor == null ? '未设置总预算' : money(projectedRemainingMinor);
  $('#projected-balance').classList.toggle('danger', projectedRemainingMinor != null && projectedRemainingMinor < 0);
  $('#transfer-needed').textContent = money(transferNeededMinor);
  $('#transfer-needed').classList.toggle('danger', transferNeededMinor > 0);

  const root = $('#category-breakdown');
  if (!data.byCategory.length) {
    root.className = 'category-list empty-state';
    root.textContent = '暂无已确认支出';
  } else {
    root.className = 'category-list';
    root.innerHTML = data.byCategory.map(item => {
      const percentage = data.confirmedExpenseMinor > 0 ? item.amountMinor / data.confirmedExpenseMinor * 100 : 0;
      const remainingMinor = item.remainingMinor;
      const budget = item.budgetMinor == null ? '' : `<div class="budget-detail">
        月预算 ${money(item.budgetMinor)} · 上月结转 ${money(item.rolloverMinor || 0)} · 可用 ${money(item.availableMinor)} · 剩余 ${money(remainingMinor)}
        <div class="progress-track"><div class="progress-fill ${remainingMinor < 0 ? 'over' : ''}" style="width:${item.availableMinor > 0 ? Math.min(100, item.amountMinor / item.availableMinor * 100) : 100}%"></div></div>
      </div>`;
      const goal = item.goal == null ? '' : `<div class="goal-detail">预算目标 ${money(item.goal.targetMinor)}${item.goal.targetMonth ? `（${escapeHTML(item.goal.targetMonth)} 前）` : ''} · 已规划 ${money(item.goal.plannedMinor)} · 尚需 ${money(item.goal.remainingMinor)}${item.goal.suggestedMonthlyMinor == null ? '' : ` · 建议每月 ${money(item.goal.suggestedMonthlyMinor)}`}</div>`;
      const overspendMinor = Math.max(0, -(remainingMinor ?? 0));
      const transfer = overspendMinor > 0 ? `<span class="overspend-detail">需调拨 ${money(overspendMinor)}</span>` : '';
      const merchants = (item.merchants || []).map(merchant => `
        <div class="merchant-total"><span>${escapeHTML(merchant.merchant)} <small>${merchant.transactionCount} 笔</small></span><strong>${money(merchant.amountMinor)}</strong></div>`
      ).join('');
      const title = `<strong>${escapeHTML(item.category)}</strong>
        <span>${money(item.amountMinor)} <span class="share">${Math.round(percentage)}%</span></span>
        <span class="progress-track"><span class="progress-fill" style="width:${percentage}%"></span></span>`;
      const details = budget + goal + (merchants ? `<div class="merchant-breakdown">${merchants}</div>` : '');
      return details
        ? `<details class="category-row"><summary>${title}${transfer}</summary>${details}</details>`
        : `<div class="category-row">${title}</div>`;
    }).join('');
  }

  $('#upcoming').classList.toggle('hidden', !remainingBills.length);
  $('#dashboard-scheduled-bills').innerHTML = remainingBills.map(bill => `<div class="compact-card compact-card-heading">
    <div><h4>${escapeHTML(bill.merchantName)}</h4><div class="compact-meta">预计 ${escapeHTML(bill.dueDate)}</div></div>
    <strong>${money(bill.expectedAmountMinor)}</strong></div>`).join('');

  const trend = data.trend || [];
  $('#spending-trend').classList.toggle('hidden', !trend.length);
  const previous = trend.at(-2)?.expenseMinor;
  const change = previous > 0 ? (data.confirmedExpenseMinor - previous) / previous * 100 : null;
  const comparison = $('#month-change');
  comparison.textContent = change == null ? '' : change === 0 ? '与上月持平'
    : `较上月 ${change > 0 ? '↑' : '↓'} ${Math.abs(change).toFixed(1)}%`;
  comparison.classList.toggle('decreased', change < 0);
  const maxTrend = Math.max(1, ...trend.map(x => Math.max(x.expenseMinor, x.totalBudgetMinor || 0)));
  $('#monthly-trend').innerHTML = trend.map(item => `
    <button class="trend-column" type="button" title="${escapeHTML(item.month)} · ${money(item.expenseMinor)} · ${item.transactionCount} 笔${item.totalBudgetMinor == null ? '' : ' · 预算 ' + money(item.totalBudgetMinor)}">
      <span class="trend-bar-wrap">
        ${item.totalBudgetMinor == null ? '' : `<span class="trend-budget-marker" title="月预算 ${money(item.totalBudgetMinor)}" style="bottom:${Math.min(100, item.totalBudgetMinor / maxTrend * 100)}%"></span>`}
        <span class="trend-bar" style="height:${item.expenseMinor / maxTrend * 100}%"></span>
      </span>
      <span class="sr-only">${money(item.expenseMinor)}</span><strong>${Number(item.month.slice(5))}月</strong>
    </button>`).join('');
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
  const more = $('#pending-more');
  if (more.disabled || (reset && $('#pending-list [data-dirty]'))) return;
  more.disabled = true;
  try {
    const page = await api(queryPath('/api/pending', reset ? null : state.pendingCursor));
    const root = $('#pending-list');
    // A user may have started editing while the refresh was in flight.
    if (reset && root.querySelector('[data-dirty]')) return;
    if (reset) root.replaceChildren();
    root.insertAdjacentHTML('beforeend', page.items.map(pendingCard).join(''));
    state.pendingCursor = page.nextCursor;
    more.classList.toggle('hidden', !page.nextCursor);
    if (!root.childElementCount) root.innerHTML = '<div class="empty-state">没有待确认交易</div>';
  } finally { more.disabled = false; }
}

async function loadTransactions(reset = false) {
  const page = await api(queryPath('/api/transactions', reset ? null : state.transactionCursor, true));
  state.transactions = reset ? page.items : [...state.transactions, ...page.items];
  state.transactionCursor = page.nextCursor;
  renderTransactions(state.transactions);
  $('#transaction-more').classList.toggle('hidden', !page.nextCursor);
}

function pendingCard(item) {
  return `<article class="transaction-card" data-id="${escapeHTML(item.id)}">
    <label class="pending-heading">
      <span aria-hidden="true">✎</span>
      <input class="pending-merchant" aria-label="修改商户名" value="${escapeHTML(item.merchantNormalized)}" maxlength="120">
    </label>
    <div class="amount">${money(item.amountMinor)}</div>
    <details class="pending-details transaction-meta">
      <summary>${displayDate(item.purchasedAt)} · 详情</summary>
      <p>银行原文：${escapeHTML(item.merchantRaw)} · 卡尾号 ${escapeHTML(item.cardLast4 || '—')} · ${escapeHTML(item.paymentMethod || '')}</p>
    </details>
    <label class="checkbox-row hidden"><input class="remember-merchant" type="checkbox" checked> 同步修改同一商户的历史和后续交易</label>
    <div class="transaction-actions">
      <select class="pending-category" aria-label="交易分类">${categoryOptions(item.categoryID)}</select>
      <button class="ghost ignore-button">忽略</button>
      <button class="primary compact confirm-button">确认</button>
    </div>
    <label class="checkbox-row ${item.categoryID ? '' : 'hidden'}"><input class="create-rule" type="checkbox"> 下次自动选择此分类</label>
  </article>`;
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

function renderBudgetForm() {
  $('#monthly-budget').value = state.budgets?.monthlyTotalMinor == null ? '' : (state.budgets.monthlyTotalMinor / 100).toFixed(2);
  const budgets = new Map((state.budgets?.categories || []).map(x => [String(x.categoryID), x]));
  $('#category-budget-fields').innerHTML = state.categories.map(category => `
    <div class="category-budget-row" data-category-id="${category.id}">
      <label><span class="category-name">${escapeHTML(category.name)}</span>
      <input class="category-budget" data-category-id="${category.id}" type="number" min="0.01" step="0.01" inputmode="decimal"
        value="${minorInput(budgets.get(String(category.id))?.monthlyMinor ?? budgets.get(String(category.id))?.monthlyLimitMinor)}" placeholder="每月 AUD">
      </label>
      <label class="rollover-control" title="将本月剩余或超支结转到下月"><input class="category-rollover" type="checkbox" ${budgets.get(String(category.id))?.rolloverEnabled ? 'checked' : ''}> 结转</label>
      <div class="goal-fields">
        <label><span class="sr-only">${escapeHTML(category.name)}目标金额</span><input class="category-goal" type="number" min="0.01" step="0.01" inputmode="decimal" value="${minorInput(budgets.get(String(category.id))?.goalMinor)}" placeholder="目标 AUD"></label>
        <label><span class="sr-only">${escapeHTML(category.name)}目标截止月</span><input class="category-goal-month" type="month" value="${escapeHTML(budgets.get(String(category.id))?.goalMonth || '')}" aria-label="${escapeHTML(category.name)}目标截止月"></label>
      </div>
    </div>`).join('');
}

async function saveBudgets(event) {
  event.preventDefault();
  const totalValue = $('#monthly-budget').value.trim();
  const monthlyTotalMinor = parsedMinor(totalValue);
  const categories = $$('.category-budget-row').map(row => ({
    categoryID: Number(row.dataset.categoryId),
    monthlyMinor: parsedMinor(row.querySelector('.category-budget').value),
    rolloverEnabled: row.querySelector('.category-rollover').checked,
    goalMinor: parsedMinor(row.querySelector('.category-goal').value),
    goalMonth: row.querySelector('.category-goal-month').value || null
  })).filter(item => item.monthlyMinor != null || item.rolloverEnabled || item.goalMinor != null || item.goalMonth != null);
  if ((monthlyTotalMinor != null && (!Number.isSafeInteger(monthlyTotalMinor) || monthlyTotalMinor <= 0)) ||
      categories.some(x => (x.monthlyMinor != null && (!Number.isSafeInteger(x.monthlyMinor) || x.monthlyMinor <= 0)) ||
        (x.goalMinor != null && (!Number.isSafeInteger(x.goalMinor) || x.goalMinor <= 0)))) {
    $('#budget-error').textContent = '预算必须是大于零的有效金额'; return;
  }
  if (categories.some(x => x.monthlyMinor == null)) {
    $('#budget-error').textContent = '开启结转或目标前，请先填写该分类的每月预算'; return;
  }
  if (categories.some(x => x.goalMonth != null && x.goalMinor == null)) {
    $('#budget-error').textContent = '设置目标截止月时也需要填写目标金额'; return;
  }
  try {
    state.budgets = await api('/api/budgets', { method: 'PUT', body: JSON.stringify({ monthlyTotalMinor, categories }) });
    $('#budget-error').textContent = '';
    toast('预算已保存');
    renderBudgetForm();
    await loadDashboard();
  } catch (error) { $('#budget-error').textContent = error.message; }
}

function scheduledBillPayload(root) {
  const expectedAmountMinor = parsedMinor(root.querySelector('.bill-amount').value);
  return {
    merchantName: root.querySelector('.bill-merchant').value.trim(),
    expectedAmountMinor,
    frequency: root.querySelector('.bill-frequency').value,
    nextDueDate: root.querySelector('.bill-next-date').value,
    isEnabled: root.querySelector('.bill-active')?.checked ?? true,
    note: root.querySelector('.bill-note')?.value.trim() || null
  };
}

function isValidScheduledBill(payload) {
  return payload.merchantName && Number.isSafeInteger(payload.expectedAmountMinor) && payload.expectedAmountMinor > 0 &&
    ['weekly', 'monthly', 'yearly'].includes(payload.frequency) && /^\d{4}-\d{2}-\d{2}$/.test(payload.nextDueDate);
}

function renderScheduledBills() {
  const root = $('#scheduled-bill-list');
  if (!state.scheduledBills.length) {
    root.innerHTML = '<div class="empty-state">尚未添加固定账单</div>'; return;
  }
  root.innerHTML = state.scheduledBills.map(bill => `<article class="compact-card scheduled-bill-card" data-id="${escapeHTML(bill.id)}">
    <div class="compact-card-heading"><div><h4>${escapeHTML(bill.merchantName)}</h4>
      <div class="compact-meta">${frequencyLabel(bill.frequency)} · 下次 ${escapeHTML(bill.nextDueDate)}${bill.note ? ` · ${escapeHTML(bill.note)}` : ''}</div></div>
      <div><strong>${money(bill.expectedAmountMinor)}</strong><br><span class="status-pill ${bill.isEnabled ? '' : 'paused'}">${bill.isEnabled ? '预测中' : '已暂停'}</span></div></div>
    <div class="compact-actions"><button class="ghost edit-bill-button" type="button">编辑</button><button class="ghost danger delete-bill-button" type="button">删除</button></div>
  </article>`).join('');
}

function renderBillSuggestions() {
  const root = $('#bill-suggestion-list');
  if (!state.billSuggestions.length) {
    root.innerHTML = '<div class="empty-state">暂未发现新的重复账单</div>'; return;
  }
  root.innerHTML = state.billSuggestions.map(item => `<article class="compact-card bill-suggestion-card" data-id="${escapeHTML(item.id)}">
    <div class="compact-meta">依据最近 ${item.sampleCount} 笔已确认消费，金额为最近三次中位数</div>
    <div class="suggestion-editor">
      <label>商户<input class="bill-merchant" value="${escapeHTML(item.merchantName)}" maxlength="120"></label>
      <label>金额 AUD<input class="bill-amount" type="number" min="0.01" step="0.01" value="${minorInput(item.expectedAmountMinor)}"></label>
      <label>周期<select class="bill-frequency"><option value="weekly" ${item.frequency === 'weekly' ? 'selected' : ''}>每周</option><option value="monthly" ${item.frequency === 'monthly' ? 'selected' : ''}>每月</option><option value="yearly" ${item.frequency === 'yearly' ? 'selected' : ''}>每年</option></select></label>
      <label>下次日期<input class="bill-next-date" type="date" value="${escapeHTML(item.nextDueDate)}"></label>
    </div>
    <div class="compact-actions"><button class="ghost danger dismiss-suggestion-button" type="button">永久忽略</button><button class="primary confirm-suggestion-button" type="button" style="margin-top:0;width:auto">确认并创建</button></div>
  </article>`).join('');
}

function openScheduledBillDialog(bill = null) {
  $('#scheduled-bill-id').value = bill?.id || '';
  $('#scheduled-bill-dialog-title').textContent = bill ? '编辑固定账单' : '添加固定账单';
  $('#scheduled-bill-merchant').value = bill?.merchantName || '';
  $('#scheduled-bill-amount').value = minorInput(bill?.expectedAmountMinor);
  $('#scheduled-bill-frequency').value = bill?.frequency || 'monthly';
  $('#scheduled-bill-next-date').value = bill?.nextDueDate || inputDate();
  $('#scheduled-bill-active').checked = bill?.isEnabled ?? true;
  $('#scheduled-bill-note').value = bill?.note || '';
  $('#scheduled-bill-error').textContent = '';
  $('#scheduled-bill-dialog').showModal();
}

async function saveScheduledBill(event) {
  event.preventDefault();
  const id = $('#scheduled-bill-id').value;
  const payload = scheduledBillPayload($('#scheduled-bill-form'));
  if (!isValidScheduledBill(payload)) {
    $('#scheduled-bill-error').textContent = '请填写有效商户、金额、周期和下次日期'; return;
  }
  try {
    await api(id ? `/api/scheduled-bills/${encodeURIComponent(id)}` : '/api/scheduled-bills', {
      method: id ? 'PUT' : 'POST', body: JSON.stringify(payload)
    });
    $('#scheduled-bill-dialog').close(); toast(id ? '固定账单已更新' : '固定账单已添加'); await loadBills();
  } catch (error) { $('#scheduled-bill-error').textContent = error.message; }
}

async function deleteScheduledBill(id) {
  if (!confirm('删除这个固定账单？已有交易不会受到影响。')) return;
  try { await api(`/api/scheduled-bills/${encodeURIComponent(id)}`, { method: 'DELETE' }); toast('固定账单已删除'); await loadBills(); }
  catch (error) { toast(error.message); }
}

async function confirmBillSuggestion(card) {
  const payload = scheduledBillPayload(card);
  if (!isValidScheduledBill(payload)) { toast('请填写有效商户、金额、周期和下次日期'); return; }
  try {
    await api(`/api/scheduled-bill-suggestions/${encodeURIComponent(card.dataset.id)}/confirm`, { method: 'POST', body: JSON.stringify(payload) });
    toast('已确认并创建固定账单'); await loadBills();
  } catch (error) { toast(error.message); }
}

async function dismissBillSuggestion(card) {
  if (!confirm('永久忽略这个商户的重复账单建议？以后不会再次提示。')) return;
  try {
    await api(`/api/scheduled-bill-suggestions/${encodeURIComponent(card.dataset.id)}/dismiss`, { method: 'POST' });
    toast('已永久忽略该建议'); await loadBills();
  } catch (error) { toast(error.message); }
}

async function resolvePending(card, action) {
  const merchant = card.querySelector('.pending-merchant');
  const category = card.querySelector('.pending-category').value;
  const name = merchant.value.trim();
  const confirming = action === 'confirm';
  if (confirming && !name) { toast('商户不能为空'); return; }
  if (!confirming && !confirm('忽略这笔短信识别结果？')) return;
  const remember = name !== merchant.defaultValue && card.querySelector('.remember-merchant').checked;
  const body = confirming ? JSON.stringify({
    categoryID: category ? Number(category) : null, merchantNormalized: name,
    createRule: Boolean(category) && card.querySelector('.create-rule').checked,
    rememberMerchant: remember
  }) : undefined;
  const buttons = card.querySelectorAll('button');
  buttons.forEach(button => button.disabled = true);
  try {
    await api(`/api/transactions/${card.dataset.id}/${action}`, { method: 'POST', body });
    card.remove();
    toast(confirming ? '交易已确认' : '已忽略');
    if (!$('#pending-list article') || (confirming && remember)) await loadPending(true);
    await loadDashboard();
  } catch (error) {
    buttons.forEach(button => button.disabled = false);
    toast(error.message);
  }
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
    $('#transaction-dialog').close(); toast(id ? '交易已更新' : '交易已添加'); await loadTransactions(true);
  } catch (error) { $('#form-error').textContent = error.message; }
}

async function deleteTransaction(id) {
  if (!confirm('永久删除这笔交易及其关联短信导入记录？此操作不能撤销。')) return;
  try { await api(`/api/transactions/${id}`, { method: 'DELETE' }); toast('交易已删除'); await loadTransactions(true); }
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
    state.transactions = [];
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
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && !$('#app-view').classList.contains('hidden')) {
      loadDashboard();
      if ($('#pending.active')) loadPending(true).catch(error => toast(error.message));
    }
  });
  $('#dashboard-month-select').addEventListener('change', loadDashboard);
  $('#monthly-trend').addEventListener('click', event => {
    const column = event.target.closest('.trend-column');
    if (column) toast(column.title);
  });
  $('#add-button').addEventListener('click', () => openTransactionDialog());
  $('#dialog-close').addEventListener('click', () => $('#transaction-dialog').close());
  $('#transaction-form').addEventListener('submit', saveTransaction);
  $('#budget-form').addEventListener('submit', saveBudgets);
  $('#add-bill-button').addEventListener('click', () => openScheduledBillDialog());
  $('#scheduled-bill-dialog-close').addEventListener('click', () => $('#scheduled-bill-dialog').close());
  $('#scheduled-bill-form').addEventListener('submit', saveScheduledBill);
  $('#pending-more').addEventListener('click', () => loadPending(false).catch(error => toast(error.message)));
  $('#transaction-more').addEventListener('click', () => loadTransactions(false).catch(error => toast(error.message)));
  $('#transaction-filters').addEventListener('submit', event => { event.preventDefault(); loadTransactions(true).catch(error => toast(error.message)); });
  $('#filter-clear').addEventListener('click', () => { $('#filter-from').value = ''; $('#filter-to').value = ''; loadTransactions(true).catch(error => toast(error.message)); });
  $('#restore-button').addEventListener('click', restoreBackup);
  $$('[data-tab]').forEach(button => button.addEventListener('click', () => selectPanel(button.dataset.tab)));
  $('#pending-list').addEventListener('input', event => {
    const field = event.target;
    const card = field.closest('article');
    card.dataset.dirty = 'true';
    if (field.matches('.pending-merchant')) {
      card.querySelector('.remember-merchant').closest('label').classList.toggle('hidden', field.value.trim() === field.defaultValue);
    }
    if (field.matches('.pending-category')) {
      card.querySelector('.create-rule').closest('label').classList.toggle('hidden', !field.value);
    }
  });
  document.addEventListener('click', event => {
    const billCard = event.target.closest('.scheduled-bill-card');
    if (billCard) {
      if (event.target.closest('.edit-bill-button')) openScheduledBillDialog(state.scheduledBills.find(x => String(x.id) === billCard.dataset.id));
      if (event.target.closest('.delete-bill-button')) deleteScheduledBill(billCard.dataset.id);
      return;
    }
    const suggestionCard = event.target.closest('.bill-suggestion-card');
    if (suggestionCard) {
      if (event.target.closest('.confirm-suggestion-button')) confirmBillSuggestion(suggestionCard);
      if (event.target.closest('.dismiss-suggestion-button')) dismissBillSuggestion(suggestionCard);
      return;
    }
    const card = event.target.closest('.transaction-card');
    if (!card) return;
    if (event.target.closest('.confirm-button')) resolvePending(card, 'confirm');
    if (event.target.closest('.ignore-button')) resolvePending(card, 'ignore');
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
