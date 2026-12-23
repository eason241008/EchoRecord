// Run with Node and an installed Chrome. No network, Messages or ledger access.
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

function exerciseLedger() {
  const assert = (value, message) => { if (!value) throw Error(message); };
  const items = ['Cafe', 'Market', 'Books'].map(id => ({
    id, merchantRaw: id, merchantNormalized: id, amountMinor: 1250,
    purchasedAt: '2026-08-13T02:00:00Z', cardLast4: '5333', paymentMethod: 'VISA Apple Pay'
  }));
  const reads = [];
  window.confirm = () => true;
  window.fetch = async (url, options) => {
    const path = url.split('?')[0];
    if (options.method === 'POST') {
      const item = items.findIndex(x => path.startsWith('/api/transactions/' + x.id + '/'));
      assert(item >= 0, 'Unknown transaction');
      items.splice(item, 1);
      return Response.json({});
    }
    reads.push(path);
    const data = {
      '/api/status': {authenticated: true},
      '/api/dashboard': {month: '2026-12', confirmedExpenseMinor: 122860, transactionCount: 38,
        scheduledRemainingMinor: 4500, scheduledOccurrences: [
          {merchantName:'宽带', expectedAmountMinor:4500, dueDate:'2026-12-28', isPaid:false},
          {merchantName:'电话', expectedAmountMinor:2000, dueDate:'2026-12-05', isPaid:true}
        ],
        pendingCount: items.length, trend: [75200, 98000, 86500, 146300, 132400, 122860].map((expenseMinor, i) =>
          ({month: '2026-' + String(i + 7).padStart(2, '0'), expenseMinor, transactionCount: [23, 29, 30, 48, 41, 38][i]})),
        byCategory: ['餐饮', '购物', '交通', '其他'].map((category, i) => ({
          category, amountMinor: [52680,34820,19600,15760][i],
          merchants: [{merchant: 'Market', transactionCount: 1, amountMinor: 1250}]
        }))},
      '/api/categories': [{id:1,name:'餐饮'}],
      '/api/scheduled-bills': [], '/api/scheduled-bill-suggestions': [],
      '/api/pending': {items:items.slice(0,2),nextCursor:items.length>2?'more':null},
      '/api/transactions': {items:[]}
    };
    if (url.includes('cursor=more')) return Response.json({items:items.slice(2)});
    assert(path in data, 'Unexpected API ' + path);
    return Response.json(data[path]);
  };
  const settle = () => new Promise(resolve => setTimeout(resolve, 50));
  window.addEventListener('load', async () => {
    try {
      await settle();
      const screen = location.hash.slice(1);
      if (!screen) {
        assert(document.querySelector('#average-expense')?.textContent === 'A$32.33', 'Average expense');
        assert(document.querySelector('#previous-expense')?.textContent === 'A$1,324.00', 'Previous month expense');
        assert(!document.querySelector('main').textContent.includes('预算'), 'Budget still visible');
        const upcoming = document.querySelector('#upcoming');
        assert(upcoming.offsetHeight && upcoming.textContent.includes('1 笔 · A$45.00'), 'Unpaid bill total');
        assert(upcoming.textContent.includes('宽带') && !upcoming.textContent.includes('电话'), 'Paid bill shown');
        assert(document.querySelector('#month-change').textContent.includes('7.2%'), 'Monthly change');
        assert(document.querySelector('.share').textContent === '43%', 'Category share');
        assert(document.querySelectorAll('.trend-column').length === 6, 'Six month chart');
        document.querySelector('.trend-column').click();
        assert(document.querySelector('#toast').textContent.includes('A$752.00'), 'Trend amount');
        document.querySelector('.category-row summary').click();
        assert(document.querySelector('.merchant-total').offsetHeight > 0, 'Merchant details');
        renderDashboard({month: '2026-12', confirmedExpenseMinor: 0, transactionCount: 0, pendingCount: items.length,
          byCategory: [], trend: [{month:'2026-11', expenseMinor:0}, {month:'2026-12', expenseMinor:0}]});
        assert(document.querySelector('#average-expense').textContent === '—', 'Empty month');
        assert(!document.querySelector('#month-change').textContent, 'Zero denominator');
        assert(document.querySelector('#previous-expense').textContent === 'A$0.00', 'Zero previous expense');
        assert(!upcoming.offsetHeight, 'Empty scheduled bills');
        assert(getComputedStyle(document.querySelector('.tabs')).position === 'fixed', 'Bottom navigation');
      }
      document.querySelector('[data-tab="' + (screen || 'pending') + '"]').click();
      await settle();
      if (screen) return;
      const input = () => document.querySelector('[data-id="Market"] .pending-merchant');
      input().value = '蔬果店';
      input().dispatchEvent(new Event('input', { bubbles:true }));
      const category = document.querySelector('[data-id="Market"] select');
      category.value = '1';
      category.dispatchEvent(new Event('input', { bubbles:true }));
      assert(document.querySelector('.tabs').children.length === 3, 'Navigation');
      assert(!category.closest('article').querySelector('.create-rule').closest('label').classList.contains('hidden'), 'Rule hidden');
      document.querySelector('#pending-more').click();
      await settle();
      assert(input().value === '蔬果店', 'Pagination lost draft');
      assert(document.querySelector('[data-id="Books"]'), 'Missing next page');
      reads.length = 0;
      document.querySelector('.confirm-button').click();
      await settle();
      assert(input().value === '蔬果店' && input().closest('article').querySelector('select').value === '1', 'Confirm lost draft');
      document.querySelector('[data-id="Books"] .ignore-button').click();
      await settle();
      assert(input().value === '蔬果店' && document.querySelector('#pending-badge').textContent === '1', 'Ignore lost draft or count');
      assert(!reads.some(x => ['/api/categories','/api/budgets','/api/scheduled-bills','/api/pending'].includes(x)), 'Unrelated reload');
      document.querySelector('[data-tab="transactions"]').click();
      await settle();
      document.querySelector('#add-button').click();
      assert(document.querySelector('#transaction-dialog').open && document.querySelector('#category').options.length === 2, 'Manual entry');
      document.querySelector('#transaction-dialog').close();
      document.querySelector('[data-tab="settings"]').click();
      await settle();
      assert(!reads.includes('/api/budgets') && !document.querySelector('#budget-form'), 'Budget settings still active');
      assert(reads.includes('/api/scheduled-bills') && document.querySelector('#restore-button'), 'Settings missing');
      document.querySelector('#add-bill-button').click();
      assert(document.querySelector('#scheduled-bill-dialog').open, 'Cannot add scheduled bill');
      document.querySelector('#scheduled-bill-dialog').close();
      document.querySelector('[data-tab="pending"]').click();
      await settle();
      assert(input().value === '蔬果店', 'Tab switch lost draft');
      document.querySelector('.confirm-button').click();
      await settle();
      assert(document.querySelector('#pending-list .empty-state') && document.querySelector('#pending-badge').classList.contains('hidden'), 'Last confirmation');
      document.body.textContent = 'PASS';
    } catch (error) { document.body.textContent = 'FAIL ' + error.message; }
  });
}

const dir = mkdtempSync(join(tmpdir(), 'echo-web-'));
try {
  const read = name => readFileSync(new URL('../MacSMSLedger/Resources/Web/' + name, import.meta.url), 'utf8');
  const html = read('index.html')
    .replace('<link rel="stylesheet" href="/styles.css">', () => '<style>' + read('styles.css') + '</style>')
    .replace('<script src="/app.js" defer></script>', () => '<script>(' + exerciseLedger + ')();</script><script>' + read('app.js') + '</script>');
  const file = join(dir, 'ledger.html');
  writeFileSync(file, html);
  const chrome = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
  const screen = process.argv[2];
  const preview = join(dir, 'preview.html');
  if (screen) writeFileSync(preview, '<style>body{margin:0}iframe{border:0}</style><iframe width="390" height="844" src="ledger.html#' + screen + '"></iframe>');
  const output = execFileSync(chrome, ['--headless','--disable-background-networking','--no-first-run',
    '--user-data-dir=' + dir, '--virtual-time-budget=1800', '--window-size=390,844',
    ...(screen ? ['--screenshot=' + screen + '.png'] : ['--dump-dom']),
    pathToFileURL(screen ? preview : file).href], {encoding:'utf8',stdio:['ignore','pipe','ignore']});
  if (!screen && !output.includes('<body>PASS</body>')) throw Error(output.match(/<body>FAIL [^<]*/)?.[0] || 'Smoke test did not finish');
  console.log(screen || 'Web smoke test passed');
} finally { rmSync(dir, {recursive:true, force:true}); }
