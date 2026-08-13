const state = { categories: [], transactions: [] };
const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];

const money = (minor) => new Intl.NumberFormat('en-AU', { style: 'currency', currency: 'AUD' }).format(minor / 100);
const displayDate = (value) => new Intl.DateTimeFormat('zh-CN', { year: 'numeric', month: 'short', day: 'numeric' }).format(new Date(value));
const inputDate = (value = new Date()) => {
  const date = new Date(value);
  const local = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
  return local.toISOString().slice(0, 10);
};
const escapeHTML = (value = '') => String(value).replace(/[&<>'"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', "'": '&#39;', '"': '&quot;' }[c]));

async function api(path, options = {}) {
  const response = await fetch(path, {
    credentials: 'same-origin',
    headers: options.body ? { 'Content-Type': 'application/json', ...(options.headers || {}) } : options.headers,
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
  toast.timer = setTimeout(() => node.classList.add('hidden'), 2400);
}

async function refreshAll() {
  try {
    const [dashboard, categories, pending, transactions] = await Promise.all([
      api('/api/dashboard'), api('/api/categories'), api('/api/pending'), api('/api/transactions')
    ]);
    state.categories = categories;
    state.transactions = transactions;
    renderDashboard(dashboard);
    renderPending(pending);
    renderTransactions(transactions);
    populateCategorySelect();
  } catch (error) { toast(error.message); }
}

function renderDashboard(data) {
  $('#dashboard-month').textContent = data.month;
  $('#dashboard-total').textContent = money(data.confirmedExpenseMinor);
  $('#dashboard-count').textContent = data.transactionCount;
  $('#dashboard-pending').textContent = data.pendingCount;
  const badge = $('#pending-badge');
  badge.textContent = data.pendingCount;
  badge.classList.toggle('hidden', data.pendingCount === 0);
  const root = $('#category-breakdown');
  if (!data.byCategory.length) {
    root.className = 'category-list empty-state';
    root.textContent = '暂无已确认支出';
    return;
  }
  root.className = 'category-list';
  const max = Math.max(...data.byCategory.map(x => x.amountMinor));
  root.innerHTML = data.byCategory.map(item => `
    <div class="category-row">
      <strong>${escapeHTML(item.category)}</strong><span>${money(item.amountMinor)}</span>
      <div class="progress-track"><div class="progress-fill" style="width:${Math.max(4, item.amountMinor / max * 100)}%"></div></div>
    </div>`).join('');
}

function categoryOptions(selected) {
  return `<option value="">未分类</option>` + state.categories.map(category =>
    `<option value="${category.id}" ${String(selected ?? '') === String(category.id) ? 'selected' : ''}>${escapeHTML(category.name)}</option>`
  ).join('');
}

function renderPending(items) {
  const root = $('#pending-list');
  if (!items.length) {
    root.innerHTML = '<div class="empty-state">没有待确认交易</div>';
    return;
  }
  root.innerHTML = items.map(item => `
    <article class="transaction-card" data-id="${item.id}">
      <div><h3>${escapeHTML(item.merchantRaw)}</h3><div class="transaction-meta">${displayDate(item.purchasedAt)} · 卡尾号 ${escapeHTML(item.cardLast4 || '—')} · ${escapeHTML(item.paymentMethod || '')}</div></div>
      <div class="amount">${money(item.amountMinor)}</div>
      <div class="pending-editor"><label>确认商户</label><input class="pending-merchant" value="${escapeHTML(item.merchantRaw)}" maxlength="120"></div>
      <div class="transaction-actions">
        <select class="pending-category" aria-label="交易分类">${categoryOptions(item.categoryID)}</select>
        <button class="ghost ignore-button">忽略</button>
        <button class="primary confirm-button" style="margin-top:0;width:auto">确认</button>
      </div>
      <label style="grid-column:1/-1;margin:0"><input class="create-rule" type="checkbox" style="width:auto"> 以后同名商户自动选择此分类</label>
    </article>`).join('');
}

function renderTransactions(items) {
  const root = $('#transaction-list');
  if (!items.length) {
    root.innerHTML = '<div class="empty-state">还没有已确认交易</div>';
    return;
  }
  root.innerHTML = items.map(item => `
    <article class="transaction-card" data-id="${item.id}">
      <div><h3>${escapeHTML(item.merchantNormalized)}</h3><div class="transaction-meta">${displayDate(item.purchasedAt)} · ${escapeHTML(item.categoryName || '未分类')} · ${item.sourceGUID ? '短信' : '手动'}</div></div>
      <div class="amount">${money(item.amountMinor)}</div>
      ${item.note ? `<div class="transaction-meta">${escapeHTML(item.note)}</div>` : '<div></div>'}
      <div class="transaction-actions"><button class="ghost edit-button">编辑</button><button class="ghost danger delete-button">删除</button></div>
    </article>`).join('');
}

function populateCategorySelect() {
  $('#category').innerHTML = categoryOptions($('#category').value);
}

async function confirmPending(card) {
  const id = card.dataset.id;
  const category = card.querySelector('.pending-category').value;
  const merchant = card.querySelector('.pending-merchant').value.trim();
  if (!merchant) { toast('商户不能为空'); return; }
  try {
    await api(`/api/transactions/${id}/confirm`, {
      method: 'POST', body: JSON.stringify({
        categoryID: category ? Number(category) : null,
        merchantNormalized: merchant,
        createRule: card.querySelector('.create-rule').checked
      })
    });
    toast('交易已确认');
    await refreshAll();
  } catch (error) { toast(error.message); }
}

async function ignorePending(card) {
  if (!confirm('忽略这笔短信识别结果？')) return;
  try {
    await api(`/api/transactions/${card.dataset.id}/ignore`, { method: 'POST' });
    toast('已忽略');
    await refreshAll();
  } catch (error) { toast(error.message); }
}

function openTransactionDialog(item = null) {
  $('#transaction-id').value = item?.id || '';
  $('#dialog-title').textContent = item ? '编辑交易' : '手动记账';
  $('#merchant').value = item?.merchantNormalized || '';
  $('#amount').value = item ? (item.amountMinor / 100).toFixed(2) : '';
  $('#date').value = inputDate(item?.purchasedAt);
  $('#category').innerHTML = categoryOptions(item?.categoryID);
  $('#note').value = item?.note || '';
  $('#form-error').textContent = '';
  $('#transaction-dialog').showModal();
}

async function saveTransaction(event) {
  event.preventDefault();
  const id = $('#transaction-id').value;
  const amountMinor = Math.round(Number($('#amount').value) * 100);
  const payload = {
    merchant: $('#merchant').value.trim(),
    amountMinor,
    purchasedAt: new Date(`${$('#date').value}T12:00:00`).toISOString(),
    categoryID: $('#category').value ? Number($('#category').value) : null,
    note: $('#note').value.trim() || null
  };
  if (!payload.merchant || !Number.isSafeInteger(amountMinor) || amountMinor <= 0) {
    $('#form-error').textContent = '请填写有效商户和金额'; return;
  }
  try {
    await api(id ? `/api/transactions/${id}` : '/api/transactions/manual', {
      method: id ? 'PUT' : 'POST', body: JSON.stringify(payload)
    });
    $('#transaction-dialog').close();
    toast(id ? '交易已更新' : '交易已添加');
    await refreshAll();
  } catch (error) { $('#form-error').textContent = error.message; }
}

async function deleteTransaction(id) {
  if (!confirm('永久删除这笔交易？此操作不能撤销。')) return;
  try {
    await api(`/api/transactions/${id}`, { method: 'DELETE' });
    toast('交易已删除');
    await refreshAll();
  } catch (error) { toast(error.message); }
}

function bindEvents() {
  $('#login-form').addEventListener('submit', async event => {
    event.preventDefault();
    $('#login-error').textContent = '';
    try {
      await api('/api/login', { method: 'POST', body: JSON.stringify({ pin: $('#pin').value }) });
      $('#pin').value = '';
      await showApp();
    } catch (error) { $('#login-error').textContent = error.message; }
  });
  $('#logout-button').addEventListener('click', async () => { await api('/api/logout', { method: 'POST' }); showLogin(); });
  $('#refresh-button').addEventListener('click', refreshAll);
  $('#add-button').addEventListener('click', () => openTransactionDialog());
  $('#dialog-close').addEventListener('click', () => $('#transaction-dialog').close());
  $('#transaction-form').addEventListener('submit', saveTransaction);
  $$('.tabs button').forEach(button => button.addEventListener('click', () => {
    $$('.tabs button').forEach(x => x.classList.remove('active'));
    $$('.panel').forEach(x => x.classList.remove('active'));
    button.classList.add('active');
    $(`#${button.dataset.tab}`).classList.add('active');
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
  try {
    const status = await api('/api/status');
    if (status.authenticated) await showApp(); else showLogin();
  } catch (error) {
    showLogin();
    $('#login-error').textContent = `无法连接 Mac 账本：${error.message}`;
  }
});
