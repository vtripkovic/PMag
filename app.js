(() => {
  const state = {
    setupRequired: false,
    username: 'admin',
    warehouses: [],
    categories: [],
    items: [],
    movements: [],
    orders: [],
    warehouseId: '',
    inventoryAllWarehouses: true,
    historyAllWarehouses: true,
    receiptAllWarehouses: true,
    page: 'pregled',
    basket: [],
    workOrderNumber: '',
    search: '',
    categoryFilter: '',
    receiptSearch: '',
    activityRequest: 0,
    cameraScanning: false,
    cameraStream: null,
    cameraFrame: 0,
    cameraDetector: null,
    cameraLastScan: 0,
    cameraFrameCount: 0,
    toastTimer: null
  };

  const $ = (selector, root = document) => root.querySelector(selector);
  const esc = (value) => String(value ?? '').replace(/[&<>"']/g, (char) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
  }[char]));
  const number = (value) => Number(value || 0);
  const currentWarehouse = () => state.warehouses.find((warehouse) => String(warehouse.id) === String(state.warehouseId));
  const currentItems = () => state.items.filter((item) => String(item.warehouse_id) === String(state.warehouseId));
  const inventoryItems = () => state.inventoryAllWarehouses ? state.items : currentItems();
  const warehouseNameOf = (item) => state.warehouses.find((warehouse) => String(warehouse.id) === String(item.warehouse_id))?.name || 'Nepoznat magacin';

  function showToast(message, isError = false) {
    const toast = $('#toast');
    toast.textContent = message;
    toast.classList.toggle('error', isError);
    toast.classList.add('show');
    window.clearTimeout(state.toastTimer);
    state.toastTimer = window.setTimeout(() => toast.classList.remove('show'), 3400);
  }

  async function api(path, options = {}) {
    const headers = { ...(options.headers || {}) };
    if (options.body && !(options.body instanceof FormData)) headers['Content-Type'] = 'application/json';
    const response = await fetch(path, { ...options, headers, credentials: 'same-origin' });
    const type = response.headers.get('content-type') || '';
    const result = type.includes('application/json') ? await response.json() : null;
    if (!response.ok) {
      if (response.status === 401 && path !== '/api/login' && path !== '/api/setup') {
        $('#application').classList.add('hidden');
        $('#auth').classList.remove('hidden');
      }
      throw new Error(result?.error || `Greška pri zahtevu (${response.status}).`);
    }
    return result;
  }

  function setAuthMode(setupRequired) {
    state.setupRequired = setupRequired;
    $('#auth-title').textContent = setupRequired ? 'Podesite administratora' : 'Dobro došli';
    $('#auth-description').textContent = setupRequired
      ? 'Napravite jedini administratorski nalog za ovaj magacin.'
      : 'Prijavite se na administratorski nalog.';
    $('#auth-submit').textContent = setupRequired ? 'Kreiraj nalog' : 'Prijava';
    $('#password-label').querySelector('input').autocomplete = setupRequired ? 'new-password' : 'current-password';
    $('#password-label').querySelector('input').minLength = setupRequired ? 10 : 1;
    $('#setup-code-label').classList.toggle('hidden', !setupRequired);
    $('#setup-code-label input').required = setupRequired;
    $('#confirm-label').classList.toggle('hidden', !setupRequired);
    $('#confirm-label input').required = setupRequired;
    $('#username-field input').value = 'admin';
    $('#auth-help').textContent = setupRequired
      ? 'Unesi kod prikazan u PowerShell prozoru servera. Lozinka mora imati najmanje 10 znakova.'
      : 'Dostupno samo administratoru magacina.';
  }

  async function checkSession() {
    const status = await api('/api/status');
    if (status.setupRequired) {
      setAuthMode(true);
      $('#auth').classList.remove('hidden');
      $('#application').classList.add('hidden');
      return;
    }
    try {
      const data = await api('/api/data');
      showApplication(data);
    } catch (error) {
      if (error.message.includes('Sesija je istekla')) {
        setAuthMode(false);
        $('#auth').classList.remove('hidden');
        $('#application').classList.add('hidden');
      } else {
        throw error;
      }
    }
  }

  $('#auth-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const username = String(form.get('username')).trim();
    const password = String(form.get('password'));
    const setupCode = String(form.get('setupCode') || '').trim();
    if (state.setupRequired && password !== String(form.get('confirmPassword'))) {
      showToast('Lozinke se ne podudaraju.', true);
      return;
    }
    const button = $('#auth-submit');
    button.disabled = true;
    button.textContent = 'Sačekajte…';
    try {
      await api(state.setupRequired ? '/api/setup' : '/api/login', {
        method: 'POST',
        body: JSON.stringify({ username, password, setupCode })
      });
      state.username = username;
      const data = await api('/api/data');
      showApplication(data);
      showToast(state.setupRequired ? 'Administratorski nalog je kreiran.' : 'Uspešna prijava.');
    } catch (error) {
      showToast(error.message, true);
    } finally {
      button.disabled = false;
      button.textContent = state.setupRequired ? 'Kreiraj nalog' : 'Prijava';
    }
  });

  function showApplication(data) {
    state.username = data.username || state.username;
    state.warehouses = data.warehouses || [];
    state.categories = data.categories || [];
    state.items = data.items || [];
    if (!state.warehouses.some((warehouse) => String(warehouse.id) === String(state.warehouseId))) {
      state.warehouseId = state.warehouses[0] ? String(state.warehouses[0].id) : '';
    }
    $('#admin-name').textContent = state.username;
    $('#auth').classList.add('hidden');
    $('#application').classList.remove('hidden');
    renderWarehousePicker();
    renderPage();
    loadActivity();
  }

  async function refreshData() {
    const data = await api('/api/data');
    state.warehouses = data.warehouses || [];
    state.categories = data.categories || [];
    state.items = data.items || [];
    if (!state.warehouses.some((warehouse) => String(warehouse.id) === String(state.warehouseId))) {
      state.warehouseId = state.warehouses[0] ? String(state.warehouses[0].id) : '';
    }
    renderWarehousePicker();
    renderPage();
    await loadActivity();
  }

  async function loadActivity() {
    const requestId = ++state.activityRequest;
    const allHistoryWarehouses = state.page === 'istorija' && state.historyAllWarehouses;
    if (!state.warehouseId && !allHistoryWarehouses) {
      state.movements = [];
      state.orders = [];
      renderPage();
      return;
    }
    try {
      const query = `?warehouseId=${allHistoryWarehouses ? '__all__' : encodeURIComponent(state.warehouseId)}`;
      const [movementData, orderData] = await Promise.all([
        api(`/api/movements${query}`),
        api(`/api/orders${query}`)
      ]);
      if (requestId !== state.activityRequest) return;
      state.movements = movementData.movements || [];
      state.orders = orderData.orders || [];
      renderPage();
    } catch (error) {
      if (requestId === state.activityRequest) showToast(error.message, true);
    }
  }

  function renderWarehousePicker() {
    const select = $('#warehouse-select');
    const allWarehousesOption = state.page === 'artikli' || state.page === 'istorija' || state.page === 'prijem' ? '<option value="__all__">Svi magacini</option>' : '';
    select.innerHTML = state.warehouses.length
      ? allWarehousesOption + state.warehouses.map((warehouse) => `<option value="${esc(warehouse.id)}">${esc(warehouse.name)}</option>`).join('')
      : '<option value="">Nema magacina</option>';
    const allWarehousesSelected = (state.page === 'artikli' && state.inventoryAllWarehouses)
      || (state.page === 'istorija' && state.historyAllWarehouses)
      || (state.page === 'prijem' && state.receiptAllWarehouses);
    select.value = allWarehousesSelected ? '__all__' : state.warehouseId;
    select.disabled = state.warehouses.length === 0;
  }

  $('#warehouse-select').addEventListener('change', async (event) => {
    if (event.target.value === '__all__') {
      if (state.page === 'artikli') {
        state.inventoryAllWarehouses = true;
        renderPage();
      } else if (state.page === 'istorija') {
        state.historyAllWarehouses = true;
        await loadActivity();
      } else if (state.page === 'prijem') {
        state.receiptAllWarehouses = true;
        renderPage();
      }
      return;
    }
    const warehouseChanged = String(state.warehouseId) !== String(event.target.value);
    state.warehouseId = event.target.value;
    if (state.page === 'artikli') state.inventoryAllWarehouses = false;
    if (state.page === 'istorija') state.historyAllWarehouses = false;
    if (state.page === 'prijem') state.receiptAllWarehouses = false;
    if (warehouseChanged) {
      state.basket = [];
      state.workOrderNumber = '';
    }
    await loadActivity();
  });

  $('#logout').addEventListener('click', async () => {
    try {
      await api('/api/logout', { method: 'POST' });
      $('#application').classList.add('hidden');
      $('#auth').classList.remove('hidden');
      setAuthMode(false);
      $('#auth-form').reset();
      showToast('Odjavljeni ste.');
    } catch (error) {
      showToast(error.message, true);
    }
  });

  $('#menu-toggle').addEventListener('click', () => $('#sidebar').classList.toggle('open'));
  $('#sidebar').addEventListener('click', (event) => {
    const link = event.target.closest('[data-page]');
    if (!link) return;
    event.preventDefault();
    state.page = link.dataset.page;
    $('#sidebar').classList.remove('open');
    renderPage();
    if (state.page === 'istorija' || state.page === 'pregled') loadActivity();
  });

  function setPageTitle(title) {
    $('#page-title').textContent = title;
    document.querySelectorAll('.nav-link').forEach((link) => {
      link.classList.toggle('active', link.dataset.page === state.page);
    });
  }

  function renderPage() {
    const content = $('#page-content');
    const titles = {
      pregled: 'Pregled',
      artikli: 'Stanje zaliha',
      prijem: 'Prijem robe',
      izdavanje: 'Izdavanje',
      istorija: 'Promet i nalozi',
      podesavanja: 'Podešavanja'
    };
    renderWarehousePicker();
    setPageTitle(titles[state.page] || 'Pregled');
    $('#footer-date').textContent = new Intl.DateTimeFormat('sr-RS', { dateStyle: 'medium' }).format(new Date());
    if (!state.warehouses.length && state.page !== 'podesavanja') {
      content.innerHTML = noWarehouseTemplate();
      bindWarehouseForm();
      return;
    }
    const pages = {
      pregled: renderDashboard,
      artikli: renderInventory,
      prijem: renderReceipt,
      izdavanje: renderIssue,
      istorija: renderHistory,
      podesavanja: renderSettings
    };
    content.innerHTML = (pages[state.page] || renderDashboard)();
    bindPageEvents();
  }

  function noWarehouseTemplate() {
    return `<section class="form-layout">
      <form id="warehouse-form" class="form-card">
        <p class="eyebrow">PRVI KORAK</p><h3>Dodaj prvi magacin</h3>
        <p>Unesi naziv lokacije da započneš evidenciju robe. Kasnije možeš dodati više magacina.</p>
        <div class="form-grid"><label class="field-full">Naziv magacina<input name="name" required minlength="2" maxlength="80" placeholder="npr. Centralni magacin"></label></div>
        <div class="form-actions"><button class="button button-primary" type="submit">Kreiraj magacin</button></div>
      </form>
      <div class="scan-instructions"><strong>Šta sledi?</strong><br>Dodaj vrste artikala, kreiraj šifre artikala i njihove lokacije (red, polica, nivo). Zatim evidentiraj prijem ili izdavanje robe.</div>
    </section>`;
  }

  function bindWarehouseForm() {
    $('#warehouse-form')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      try {
        const warehouse = await api('/api/warehouses', { method: 'POST', body: JSON.stringify(Object.fromEntries(new FormData(event.currentTarget))) });
        state.warehouseId = String(warehouse.id);
        await refreshData();
        showToast('Magacin je kreiran.');
      } catch (error) { showToast(error.message, true); }
    });
  }

  function renderDashboard() {
    if (!state.warehouseId) return noWarehouseTemplate();
    const items = currentItems();
    const units = items.reduce((total, item) => total + number(item.stock), 0);
    const lowStock = items.filter((item) => number(item.stock) <= 3).length;
    const recent = state.movements.slice(0, 5);
    return `<div class="page-heading"><div><h2>Dobro došli u ${esc(currentWarehouse()?.name || 'magacin')}</h2><p>Trenutno stanje zaliha i nedavni promet.</p></div>
      <div class="heading-actions"><button class="button button-secondary" data-go="artikli">+ Novi artikal</button><button class="button button-primary" data-go="prijem">+ Prijem robe</button></div></div>
      <div class="stat-grid">
        ${statCard('Šifre artikala', items.length, '▦', 'različitih artikala')}
        ${statCard('Ukupno jedinica', units.toLocaleString('sr-RS'), '◫', 'na stanju')}
        ${statCard('Vrste artikala', state.categories.length, '◇', 'kategorija')}
        ${statCard('Niske zalihe', lowStock, '!', '3 ili manje komada')}
      </div>
      <div class="dashboard-grid">
        <section class="panel"><div class="panel-heading"><h3>Nedavni promet</h3><button class="text-button" data-go="istorija">Sva istorija →</button></div>
          <div class="panel-body">${recent.length ? `<div class="activity-list">${recent.map(activityTemplate).join('')}</div>` : emptyState('Još nema prometa', 'Prijem i izdavanje robe će se prikazati ovde.')}</div></section>
        <section class="panel"><div class="panel-heading"><h3>Brze radnje</h3></div><div class="panel-body quick-list">
          ${quickLink('↓', 'Unesi prijem', 'Ručno dopuni stanje artikla', 'prijem')}
          ${quickLink('▣', 'Skeniraj za izdavanje', 'Dodaj artikle u nalog', 'izdavanje')}
          ${quickLink('⇩', 'Izvezi stanje u CSV', 'Preuzmi tabelu za ovaj magacin', 'export-stock')}
        </div></section>
      </div>
      <div style="height:14px"></div>
      <section class="panel"><div class="panel-heading"><h3>Artikli na stanju</h3><button class="text-button" data-go="artikli">Prikaži sve →</button></div>${inventoryTable(items.slice(0, 6), false)}</section>`;
  }

  function statCard(label, value, icon, note) {
    return `<article class="stat-card"><div class="stat-top"><span>${esc(label)}</span><span class="stat-icon">${esc(icon)}</span></div><strong class="stat-value">${esc(value)}<span class="stat-note">${esc(note)}</span></strong></article>`;
  }

  function quickLink(icon, title, subtitle, page) {
    return `<button class="quick-link" data-go="${esc(page)}"><span>${esc(icon)}</span><span><strong>${esc(title)}</strong><small>${esc(subtitle)}</small></span></button>`;
  }

  function activityTemplate(movement) {
    const isIn = movement.kind === 'IN';
    return `<div class="activity-item"><span class="activity-icon">${isIn ? '↓' : '↑'}</span><span><strong>${esc(movement.sku)} · ${esc(movement.description)}</strong><small>${formatDate(movement.created_at)}${movement.order_id ? ` · Nalog #${esc(movement.order_id)}` : ''}</small></span><span class="activity-qty">${isIn ? '+' : '−'}${esc(movement.quantity)}</span></div>`;
  }

  function inventoryTable(items, withActions = true, showWarehouse = false) {
    if (!items.length) return emptyState('Nema artikala', 'Dodaj artikal da bi se prikazao u evidenciji.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>ARTIKAL</th>${showWarehouse ? '<th>MAGACIN</th>' : ''}<th>VRSTA</th><th>LOKACIJA</th><th>STANJE</th>${withActions ? '<th>AKCIJE</th>' : ''}</tr></thead><tbody>
      ${items.map((item) => `<tr><td><span class="sku">${esc(item.sku)}</span><span class="item-description">${esc(item.description)}</span></td>${showWarehouse ? `<td>${esc(warehouseNameOf(item))}</td>` : ''}<td>${esc(item.category || '—')}</td><td>${esc(locationOf(item))}</td><td><span class="stock-badge ${number(item.stock) <= 3 ? 'low' : ''}">${esc(item.stock)} kom</span></td>${withActions ? `<td class="item-actions"><button class="text-button" data-print-qr="${esc(item.id)}">Štampaj QR</button><button class="text-button" data-receive-item="${esc(item.id)}">Dopuni</button></td>` : ''}</tr>`).join('')}
      </tbody></table></div>`;
  }

  function locationOf(item) {
    return [item.row_code, item.shelf_code, item.level_code].filter(Boolean).join(' / ') || 'Nije određena';
  }

  function renderInventory() {
    const items = inventoryItems();
    const results = getInventoryResults(items);
    return `<div class="page-heading"><div><h2>Artikli i stanje</h2><p>${results.summary}</p></div><div class="heading-actions">${items.length && !state.inventoryAllWarehouses ? '<button class="button button-secondary" id="print-all-qr">Štampaj sve QR nalepnice</button>' : ''}<button class="button button-primary" id="add-item">+ Dodaj artikal</button></div></div>
      <div class="table-tools"><input id="inventory-search" class="table-search" type="search" placeholder="Pretraži šifru ili opis…" value="${esc(state.search)}"><select id="category-filter" class="filter-select"><option value="">Sve vrste</option>${state.categories.map((category) => `<option value="${esc(category.id)}">${esc(category.name)}</option>`).join('')}</select></div>
      <section class="panel" id="inventory-table">${results.html}</section>`;
  }

  function getInventoryResults(items = inventoryItems()) {
    const search = state.search.trim();
    const visible = filterItems(items);
    const summary = search
      ? `${visible.length} rezultata pretrage ${state.inventoryAllWarehouses ? 'u svim magacinima' : `u magacinu ${esc(currentWarehouse()?.name || '')}`}.`
      : state.inventoryAllWarehouses
        ? `${items.length} artikala ukupno u svim magacinima.`
        : `${items.length} artikala u magacinu ${esc(currentWarehouse()?.name || '')}.`;
    const html = visible.length
      ? inventoryTable(visible, !state.inventoryAllWarehouses, state.inventoryAllWarehouses)
      : search
        ? emptyState('Nema pronađenih artikala', 'Pokušaj drugu šifru ili opis.')
        : inventoryTable(visible);
    return { html, summary };
  }

  function updateInventoryResults() {
    const results = getInventoryResults();
    $('#inventory-table').innerHTML = results.html;
    $('.page-heading p').textContent = results.summary;
    bindInventoryActions();
  }

  function filterItems(items, searchText = state.search, categoryFilter = state.categoryFilter) {
    const search = searchText.trim().toLocaleLowerCase('sr');
    return items.filter((item) => {
      const matchesSearch = !search || `${item.sku} ${item.description} ${item.category} ${item.row_code} ${item.shelf_code} ${item.level_code}`.toLocaleLowerCase('sr').includes(search);
      const matchesCategory = !categoryFilter || String(item.category_id) === String(categoryFilter);
      return matchesSearch && matchesCategory;
    });
  }

  function renderReceipt() {
    const items = state.receiptAllWarehouses ? state.items : currentItems();
    const scope = state.receiptAllWarehouses ? 'svih magacina' : currentWarehouse()?.name || 'magacin';
    return `<div class="page-heading"><div><h2>Evidentiraj ulaz robe</h2><p>Odaberi artikal iz ${esc(scope)} i ručno unesi primljenu količinu. Datum i vreme beleže se automatski.</p></div></div>
      <div class="form-layout"><form id="receipt-form" class="form-card">
        <h3>Novi prijem</h3><p>Prijem će odmah povećati stanje izabranog artikla.</p>
        <div class="form-grid">
          <label class="field-full">Pretraži artikal<input id="receipt-search" type="search" value="${esc(state.receiptSearch)}" placeholder="Pretraži šifru ili opis…" autocomplete="off"></label>
          <input name="itemId" id="receipt-item" type="hidden">
          <div class="field-full" id="receipt-selected-item" aria-live="polite"></div>
          <div class="field-full" id="receipt-search-results">${receiptSearchResults(items)}</div>
          <label>Količina<input name="quantity" type="number" min="1" step="1" inputmode="numeric" placeholder="npr. 24" required></label>
          <label>Napomena <span class="muted">(opciono)</span><input name="note" maxlength="160" placeholder="npr. Broj otpremnice"></label>
          <div class="field-full form-actions"><button class="button button-primary" type="submit" ${items.length ? '' : 'disabled'}>Potvrdi prijem</button></div>
        </div>
      </form><div class="scan-instructions"><strong>Kako evidentirati prijem?</strong><br>Pretraži artikle po šifri ili opisu, izaberi rezultat i unesi količinu. Ako artikla nema u evidenciji, prvo ga dodaj u odeljku „Stanje zaliha“. Sva zaduženja ostaju zabeležena u istoriji.</div></div>`;
  }

  function receiptSearchResults(items) {
    const query = state.receiptSearch.trim();
    if (!query) return emptyState('Pretraži artikle', 'Unesi šifru ili opis da pronađeš artikal za prijem.');
    const matches = filterItems(items, state.receiptSearch, '').sort((a, b) =>
      String(a.sku).localeCompare(String(b.sku), 'sr') || warehouseNameOf(a).localeCompare(warehouseNameOf(b), 'sr'));
    if (!matches.length) return emptyState('Nema pronađenih artikala', 'Pokušaj drugu šifru ili opis.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>ARTIKAL</th>${state.receiptAllWarehouses ? '<th>MAGACIN</th>' : ''}<th>VRSTA</th><th>LOKACIJA</th><th>STANJE</th><th>AKCIJA</th></tr></thead><tbody>
      ${matches.map((item) => `<tr><td><span class="sku">${esc(item.sku)}</span><span class="item-description">${esc(item.description)}</span></td>${state.receiptAllWarehouses ? `<td>${esc(warehouseNameOf(item))}</td>` : ''}<td>${esc(item.category || '—')}</td><td>${esc(locationOf(item))}</td><td><span class="stock-badge ${number(item.stock) <= 3 ? 'low' : ''}">${esc(item.stock)} kom</span></td><td><button class="text-button" type="button" data-select-receipt-item="${esc(item.id)}">Izaberi</button></td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function updateReceiptSearchResults() {
    const items = state.receiptAllWarehouses ? state.items : currentItems();
    $('#receipt-search-results').innerHTML = receiptSearchResults(items);
    bindReceiptSearchActions();
  }

  function bindReceiptSearchActions() {
    document.querySelectorAll('[data-select-receipt-item]').forEach((button) => button.addEventListener('click', () => {
      const items = state.receiptAllWarehouses ? state.items : currentItems();
      const item = items.find((entry) => String(entry.id) === button.dataset.selectReceiptItem);
      if (!item) return;
      selectReceiptItem(item);
    }));
  }

  function selectReceiptItem(item) {
    $('#receipt-item').value = item.id;
    $('#receipt-selected-item').innerHTML = `<div class="result-card"><strong>${esc(item.sku)} · ${esc(item.description)}</strong><small>${esc(warehouseNameOf(item))} · ${esc(locationOf(item))} · stanje: ${esc(item.stock)} kom</small></div>`;
    $('#receipt-search-results').innerHTML = '';
  }

  function renderIssue() {
    return `<div class="page-heading"><div><h2>Nalog za preuzimanje</h2><p>Skeniraj QR kodove ili unesi šifre iz bilo kog magacina, zatim potvrdi ceo nalog odjednom.</p></div></div>
      <div class="form-layout"><section class="form-card">
        <h3>Dodaj artikal u nalog</h3><p>QR kod artikla sadrži njegovu jedinstvenu šifru.</p>
        <div class="form-grid"><label class="field-full">Broj radnog naloga<input id="work-order-number" type="text" inputmode="numeric" maxlength="80" autocomplete="off" placeholder="Unesi broj radnog naloga" value="${esc(state.workOrderNumber)}" required></label><label class="field-full">Šifra artikla / QR sadržaj
          <div class="scan-row"><input id="scan-code" autocomplete="off" placeholder="Unesi šifru artikla…" aria-label="Šifra artikla"><button id="scan-camera" class="button button-primary" type="button" aria-label="Pokreni skeniranje QR koda uživo">▣ Kamera uživo</button></div>
        </label><div class="field-full form-actions"><button id="add-to-order" class="button button-secondary" type="button">Dodaj artikal</button></div></div>
        <div id="issue-result"></div>
      </section>
      <section class="form-card"><h3>Sadržaj naloga</h3><p id="basket-summary">${state.basket.length} artikala u nalogu.</p>
        <div id="basket-list" class="basket-list">${basketTemplate()}</div>
        <div class="form-actions"><button id="submit-order" class="button button-primary" type="button" ${state.basket.length ? '' : 'disabled'}>Kreiraj nalog i skini sa stanja</button></div>
      </section></div>`;
  }

  function basketTemplate() {
    if (!state.basket.length) return '<div class="empty-state">Skeniraj ili pronađi artikal da ga dodaš u nalog.</div>';
    return state.basket.map((line) => `<div class="basket-row"><span><strong>${esc(line.sku)} · ${esc(line.description)}</strong><small>${esc(warehouseNameOf(line))} · dostupno: ${esc(line.stock)} kom · ${esc(locationOf(line))}</small></span><input type="number" min="1" max="${esc(line.stock)}" step="1" inputmode="numeric" value="${esc(line.quantity)}" data-basket-quantity="${esc(line.id)}" aria-label="Količina za ${esc(line.sku)}"><button class="remove-line" type="button" data-remove-line="${esc(line.id)}" aria-label="Ukloni ${esc(line.sku)}">×</button></div>`).join('');
  }

  function renderHistory() {
    const warehouse = currentWarehouse();
    const scope = state.historyAllWarehouses ? 'svih magacina' : warehouse?.name || 'magacin';
    return `<div class="page-heading"><div><h2>Promet i nalozi</h2><p>Pregled ulaza, izlaza i kreiranih naloga za ${esc(scope)}.</p></div><div class="heading-actions"><button class="button button-secondary" type="button" data-export-movements>Izvezi promet CSV</button></div></div>
      <section class="panel"><div class="panel-heading"><h3>Promet artikala</h3><span class="muted">${state.movements.length} poslednjih stavki</span></div>${movementTable()}</section>
      <div style="height:15px"></div>
      <section class="panel"><div class="panel-heading"><h3>Nalozi za preuzimanje</h3><span class="muted">${state.orders.length} poslednjih naloga</span></div>${orderTable()}</section>`;
  }

  function movementTable() {
    if (!state.movements.length) return emptyState('Nema evidentiranih promena', 'Promene stanja će se prikazati kada evidentiraš prijem ili izdavanje.');
    const warehouseColumn = state.historyAllWarehouses;
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>DATUM I VREME</th><th>TIP</th>${warehouseColumn ? '<th>MAGACIN</th>' : ''}<th>ARTIKAL</th><th>KOLIČINA</th><th>NAPOMENA / NALOG</th></tr></thead><tbody>
      ${state.movements.map((movement) => `<tr><td>${formatDate(movement.created_at)}</td><td><span class="type-badge ${movement.kind === 'IN' ? 'in' : 'out'}">${movement.kind === 'IN' ? 'Ulaz' : 'Izlaz'}</span></td>${warehouseColumn ? `<td>${esc(movement.warehouse_name || '—')}</td>` : ''}<td><span class="sku">${esc(movement.sku)}</span><span class="item-description">${esc(movement.description)}</span></td><td>${movement.kind === 'IN' ? '+' : '−'}${esc(movement.quantity)}</td><td>${movement.order_id ? `RN ${esc(movement.work_order_number || '—')} · nalog #${esc(movement.order_id)}` : esc(movement.note || '—')}</td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function orderTable() {
    if (!state.orders.length) return emptyState('Nema naloga', 'Potvrđeni nalozi za preuzimanje prikazaće se ovde.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>RADNI NALOG</th><th>INTERNI BROJ</th><th>MAGACINI</th><th>DATUM I VREME</th><th>BROJ ARTIKALA</th><th>UKUPNO JEDINICA</th></tr></thead><tbody>
      ${state.orders.map((order) => `<tr><td><span class="sku">${esc(order.work_order_number || '—')}</span></td><td>#${esc(order.id)}</td><td>${esc(order.warehouse_names || '—')}</td><td>${formatDate(order.created_at)}</td><td>${esc(order.line_count)}</td><td>${esc(order.unit_count)}</td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function renderSettings() {
    return `<div class="page-heading"><div><h2>Magacini, vrste i izvoz</h2><p>Magacini koriste zajedničku bazu; svaka evidencija i CSV izvoz su odvojeni po magacinu.</p></div></div>
      <div class="settings-grid">
        <section class="form-card"><h3>Magacini</h3><p>Dodaj fizičke lokacije koje želiš da pratiš odvojeno.</p>
          <form id="warehouse-form" class="form-grid"><label class="field-full">Naziv magacina<input name="name" required minlength="2" maxlength="80" placeholder="npr. Magacin Novi Sad"></label><div class="field-full form-actions"><button class="button button-primary" type="submit">Dodaj magacin</button></div></form>
          <div class="warehouse-list">${state.warehouses.map((warehouse) => `<div class="warehouse-entry"><strong>${esc(warehouse.name)}</strong><small>${esc(state.items.filter((item) => String(item.warehouse_id) === String(warehouse.id)).length)} artikala</small></div>`).join('')}</div>
        </section>
        <section class="form-card"><h3>Vrste artikala</h3><p>Grupe za sortiranje artikala, na primer alati, potrošni materijal ili rezervni delovi.</p>
          <form id="category-form" class="form-grid"><label class="field-full">Naziv vrste<input name="name" required minlength="2" maxlength="80" placeholder="npr. Rezervni delovi"></label><div class="field-full form-actions"><button class="button button-primary" type="submit">Dodaj vrstu</button></div></form>
          <div class="warehouse-list">${state.categories.map((category) => `<div class="warehouse-entry"><strong>${esc(category.name)}</strong><small>${esc(state.items.filter((item) => String(item.category_id) === String(category.id)).length)} artikala</small></div>`).join('') || '<div class="empty-state">Još nema definisanih vrsta.</div>'}</div>
        </section>
        <section class="form-card"><h3>CSV izvoz</h3><p>Preuzmi stanje zaliha ili evidenciju prometa za trenutno izabrani magacin. Fajl je UTF-8 i spreman za Excel.</p>
          <div class="heading-actions"><a class="button button-secondary" href="/api/export/stock.csv?warehouseId=${esc(state.warehouseId)}">⇩ Izvezi stanje</a><button class="button button-secondary" type="button" data-export-movements>⇩ Izvezi promet</button></div>
        </section>
        <section class="form-card"><h3>QR kodovi</h3><p>Za svaki artikal koristi QR kod čiji je sadržaj identičan šifri artikla. Svaka QR aplikacija ili štampač može da napravi kod iz te šifre.</p><div class="scan-instructions">Format: <strong>šifra artikla</strong> — na primer <code>ALAT-0142</code><br>Prijem se unosi ručno; QR skeniranje se koristi pri formiranju naloga za preuzimanje.</div></section>
      </div>`;
  }

  function emptyState(title, text) {
    return `<div class="empty-state"><strong>${esc(title)}</strong>${esc(text)}</div>`;
  }

  function formatDate(value) {
    if (!value) return '—';
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return esc(value);
    return new Intl.DateTimeFormat('sr-RS', { dateStyle: 'medium', timeStyle: 'short' }).format(date);
  }

  function printQrLabels(items) {
    if (typeof window.qrcode !== 'function') {
      showToast('QR generator nije učitan. Proveri da li je qrcode-generator.js fajl prisutan.', true);
      return;
    }

    const root = $('#print-root');
    if (!root || !items.length) return;
    try {
      const labels = items.map((item) => {
        const code = window.qrcode(0, 'M');
        code.addData(String(item.sku), 'Byte');
        code.make();
        return `<article class="qr-label"><div class="qr-label-heading"><span>MAGACIN</span><span>${esc(currentWarehouse()?.name || '')}</span></div>${code.createSvgTag(5, 4)}<strong class="qr-label-sku">${esc(item.sku)}</strong><span class="qr-label-description">${esc(item.description)}</span><span class="qr-label-location">${esc(locationOf(item))}</span></article>`;
      });
      root.innerHTML = `<section class="qr-print-page"><header class="qr-print-heading"><h1>QR nalepnice</h1><p>${esc(currentWarehouse()?.name || '')} · ${items.length} ${items.length === 1 ? 'artikal' : 'artikala'}</p></header><div class="qr-label-grid">${labels.join('')}</div></section>`;
      window.print();
    } catch (error) {
      root.innerHTML = '';
      const message = error instanceof Error ? error.message : String(error);
      showToast(`QR kodovi nisu mogli da se naprave za štampu: ${message}`, true);
    }
  }

  function bindPageEvents() {
    document.querySelectorAll('[data-go]').forEach((button) => button.addEventListener('click', () => {
      if (button.dataset.go === 'export-stock') {
        window.location.href = `/api/export/stock.csv?warehouseId=${encodeURIComponent(state.warehouseId)}`;
      } else {
        state.page = button.dataset.go;
        if (state.page === 'artikli') {
          window.setTimeout(() => $('#add-item')?.scrollIntoView({ block: 'nearest' }), 0);
        }
        renderPage();
        if (state.page === 'istorija' || state.page === 'pregled') loadActivity();
      }
    }));

    $('#add-item')?.addEventListener('click', showNewItemModal);
    document.querySelectorAll('[data-export-movements]').forEach((button) => button.addEventListener('click', showMovementExportModal));
    $('#print-all-qr')?.addEventListener('click', () => printQrLabels(currentItems()));
    $('#inventory-search')?.addEventListener('input', (event) => {
      state.search = event.target.value;
      updateInventoryResults();
    });
    $('#category-filter')?.addEventListener('change', (event) => {
      state.categoryFilter = event.target.value;
      updateInventoryResults();
    });
    bindInventoryActions();
    bindWarehouseForm();
    $('#category-form')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      try {
        await api('/api/categories', { method: 'POST', body: JSON.stringify(Object.fromEntries(new FormData(event.currentTarget))) });
        await refreshData();
        state.page = 'podesavanja';
        showToast('Vrsta artikla je dodata.');
      } catch (error) { showToast(error.message, true); }
    });
    $('#receipt-form')?.addEventListener('submit', submitReceipt);
    $('#receipt-search')?.addEventListener('input', (event) => {
      state.receiptSearch = event.target.value;
      $('#receipt-item').value = '';
      $('#receipt-selected-item').innerHTML = '';
      updateReceiptSearchResults();
    });
    bindReceiptSearchActions();
    $('#add-to-order')?.addEventListener('click', addScannedItem);
    $('#scan-code')?.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') { event.preventDefault(); addScannedItem(); }
    });
    $('#scan-camera')?.addEventListener('click', startLiveCamera);
    $('#work-order-number')?.addEventListener('input', (event) => {
      state.workOrderNumber = event.target.value;
    });
    $('#submit-order')?.addEventListener('click', submitOrder);
    document.querySelectorAll('[data-remove-line]').forEach((button) => button.addEventListener('click', () => {
      state.basket = state.basket.filter((line) => String(line.id) !== button.dataset.removeLine);
      renderPage();
    }));
    document.querySelectorAll('[data-basket-quantity]').forEach((input) => input.addEventListener('change', () => {
      const line = state.basket.find((item) => String(item.id) === input.dataset.basketQuantity);
      if (!line) return;
      line.quantity = Math.max(1, Math.min(number(input.value), number(line.stock)));
      renderPage();
    }));
  }

  function bindInventoryActions() {
    document.querySelectorAll('[data-print-qr]').forEach((button) => button.addEventListener('click', () => {
      const item = currentItems().find((entry) => String(entry.id) === button.dataset.printQr);
      if (item) printQrLabels([item]);
    }));
    document.querySelectorAll('[data-receive-item]').forEach((button) => button.addEventListener('click', () => {
      const item = state.items.find((entry) => String(entry.id) === button.dataset.receiveItem);
      if (!item) return;
      state.page = 'prijem';
      renderPage();
      selectReceiptItem(item);
      $('#receipt-form').scrollIntoView({ behavior: 'smooth', block: 'start' });
    }));
  }

  function showNewItemModal() {
    const categories = state.categories.map((category) => `<option value="${esc(category.id)}">${esc(category.name)}</option>`).join('');
    const warehouseName = state.inventoryAllWarehouses ? 'Izaberi magacin' : currentWarehouse()?.name || 'Nije izabran';
    const warehouseOptions = state.inventoryAllWarehouses
      ? `<label class="field-full">Magacin<select name="warehouseId" required><option value="" selected disabled>Odaberi magacin…</option>${state.warehouses.map((warehouse) => `<option value="${esc(warehouse.id)}">${esc(warehouse.name)}</option>`).join('')}</select></label>`
      : '';
    $('#modal-root').innerHTML = `<div class="modal-backdrop" id="item-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="item-modal-title">
      <p class="eyebrow">NOVI ARTIKAL · ${esc(warehouseName)}</p><h2 id="item-modal-title">Dodaj u evidenciju</h2><p>QR sadržaj je šifra artikla. Lokacija se unosi redom: red, polica, nivo police.</p>
      <form id="new-item-form" class="form-grid">
        ${warehouseOptions}
        <label>Šifra / QR vrednost<input name="sku" required maxlength="60" pattern="[A-Za-z0-9._/\-]+" placeholder="npr. ALAT-0142"></label>
        <label>Vrsta artikla<select name="categoryId"><option value="">Bez vrste</option>${categories}</select></label>
        <label class="field-full">Opis<input name="description" required minlength="2" maxlength="240" placeholder="Naziv i opis artikla"></label>
        <label>Red<input name="row" maxlength="60" placeholder="npr. A"></label>
        <label>Polica<input name="shelf" maxlength="60" placeholder="npr. 03"></label>
        <label>Nivo police<input name="level" maxlength="60" placeholder="npr. 2"></label>
        <div class="field-full form-actions"><button class="button button-secondary" id="cancel-item" type="button">Otkaži</button><button class="button button-primary" type="submit">Sačuvaj artikal</button></div>
      </form></section></div>`;
    $('#cancel-item').addEventListener('click', () => { $('#modal-root').innerHTML = ''; });
    $('#item-backdrop').addEventListener('click', (event) => {
      if (event.target.id === 'item-backdrop') $('#modal-root').innerHTML = '';
    });
    $('#new-item-form').addEventListener('submit', async (event) => {
      event.preventDefault();
      const formData = Object.fromEntries(new FormData(event.currentTarget));
      if (!state.inventoryAllWarehouses) formData.warehouseId = state.warehouseId;
      try {
        await api('/api/items', { method: 'POST', body: JSON.stringify(formData) });
        $('#modal-root').innerHTML = '';
        state.search = '';
        await refreshData();
        state.page = 'artikli';
        renderPage();
        showToast('Artikal je dodat. QR kod koristi unetu šifru.');
      } catch (error) { showToast(error.message, true); }
    });
  }

  function showMovementExportModal() {
    $('#modal-root').innerHTML = `<div class="modal-backdrop" id="movement-export-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="movement-export-title">
      <p class="eyebrow">CSV IZVOZ</p><h2 id="movement-export-title">Izvezi promet</h2><p>Izaberi datumski opseg. Datumi su uključeni u izvoz; prazno polje znači bez ograničenja na toj strani.</p>
      <form id="movement-export-form" class="form-grid">
        <label>Od datuma<input name="from" type="date"></label>
        <label>Do datuma<input name="to" type="date"></label>
        <div class="field-full form-actions"><button class="button button-secondary" id="cancel-movement-export" type="button">Otkaži</button><button class="button button-primary" type="submit">Preuzmi CSV</button></div>
      </form></section></div>`;
    $('#cancel-movement-export').addEventListener('click', () => { $('#modal-root').innerHTML = ''; });
    $('#movement-export-backdrop').addEventListener('click', (event) => {
      if (event.target.id === 'movement-export-backdrop') $('#modal-root').innerHTML = '';
    });
    $('#movement-export-form').addEventListener('submit', (event) => {
      event.preventDefault();
      const form = new FormData(event.currentTarget);
      const from = String(form.get('from') || '');
      const to = String(form.get('to') || '');
      if (from && to && from > to) {
        showToast('Početni datum ne može biti posle krajnjeg datuma.', true);
        return;
      }
      const warehouseId = state.page === 'istorija' && state.historyAllWarehouses ? '__all__' : state.warehouseId;
      const query = new URLSearchParams({ warehouseId });
      if (from) query.set('from', from);
      if (to) query.set('to', to);
      window.location.href = `/api/export/movements.csv?${query.toString()}`;
    });
  }

  async function submitReceipt(event) {
    event.preventDefault();
    const form = event.currentTarget;
    const values = Object.fromEntries(new FormData(form));
    if (!values.itemId) {
      showToast('Pretraži i izaberi artikal za prijem.', true);
      return;
    }
    try {
      await api('/api/receipts', {
        method: 'POST',
        body: JSON.stringify({ ...values, warehouseId: state.receiptAllWarehouses ? '__all__' : state.warehouseId })
      });
      state.receiptSearch = '';
      form.reset();
      await refreshData();
      state.page = 'prijem';
      showToast('Prijem robe je evidentiran.');
    } catch (error) { showToast(error.message, true); }
  }

  function findScannedItem(code) {
    const normalized = code.trim().toLocaleLowerCase('sr');
    return state.items.find((item) => String(item.sku).toLocaleLowerCase('sr') === normalized);
  }

  function addScannedItem() {
    const code = $('#scan-code')?.value || '';
    const item = findScannedItem(code);
    if (!item) {
      $('#issue-result').innerHTML = code.trim()
        ? '<div class="result-card"><strong>Artikal nije pronađen</strong><small>Proveri da li QR kod sadrži tačnu šifru artikla.</small></div>'
        : '';
      return false;
    }
    const quantity = 1;
    const existing = state.basket.find((line) => String(line.id) === String(item.id));
    const total = (existing?.quantity || 0) + quantity;
    if (total > number(item.stock)) {
      showToast(`Nema dovoljno zaliha. Dostupno: ${item.stock}.`, true);
      return false;
    }
    if (existing) existing.quantity = total;
    else state.basket.push({ ...item, quantity });
    $('#scan-code').value = '';
    $('#issue-result').innerHTML = `<div class="result-card"><strong>${esc(item.sku)} · ${esc(item.description)}</strong><small>Dodato u nalog iz magacina „${esc(warehouseNameOf(item))}“ · ${esc(item.stock)} kom dostupno</small></div>`;
    renderPage();
    $('#scan-code')?.focus();
    return true;
  }

  function handleDecodedQr(value) {
    const input = $('#scan-code');
    if (!input) {
      showToast('QR kod je očitan. Ponovo otvori izdavanje da dodaš artikal.', true);
      return;
    }

    input.value = value;
    const itemExists = Boolean(findScannedItem(value));
    const added = addScannedItem();
    if (added) showToast('QR kod je prepoznat i artikal je dodat u nalog.');
    else if (!itemExists) showToast(`QR kod „${value}“ je prepoznat, ali šifra ne postoji ni u jednom magacinu.`, true);
  }

  function closeLiveCamera() {
    state.cameraScanning = false;
    if (state.cameraFrame) window.cancelAnimationFrame(state.cameraFrame);
    state.cameraFrame = 0;
    state.cameraDetector = null;
    if (state.cameraStream) {
      state.cameraStream.getTracks().forEach((track) => track.stop());
      state.cameraStream = null;
    }
    $('#camera-modal')?.remove();
    document.removeEventListener('keydown', handleCameraEscape);
  }

  function handleCameraEscape(event) {
    if (event.key === 'Escape') closeLiveCamera();
  }

  async function startLiveCamera() {
    if (!window.isSecureContext) {
      showToast('Kamera uživo zahteva HTTPS. Otvori adresu https:// prikazanu u PowerShell prozoru.', true);
      return;
    }
    if (!navigator.mediaDevices?.getUserMedia) {
      showToast('Pregledač ne podržava kameru uživo. Unesi šifru artikla ručno.', true);
      return;
    }
    if (state.cameraScanning) return;

    state.cameraScanning = true;
    $('#modal-root').innerHTML = `<div id="camera-modal" class="camera-backdrop"><section class="live-camera" role="dialog" aria-modal="true" aria-labelledby="camera-title"><header class="live-camera-header"><div><p class="eyebrow">SKENIRANJE UŽIVO</p><h2 id="camera-title">Usmeri kameru na QR kod</h2></div><button id="camera-close" class="icon-button camera-close" type="button" aria-label="Zatvori kameru">×</button></header><div class="live-camera-view"><video id="live-video" autoplay muted playsinline></video><span class="camera-target" aria-hidden="true"></span></div><p id="camera-status" class="camera-status" role="status">Dozvoli pristup kameri i postavi QR kod u okvir.</p><div class="live-camera-actions"><button id="camera-stop" class="button button-primary" type="button">Zatvori skener</button></div></section></div>`;
    $('#camera-close').addEventListener('click', closeLiveCamera);
    $('#camera-stop').addEventListener('click', closeLiveCamera);
    $('#camera-modal').addEventListener('click', (event) => {
      if (event.target.id === 'camera-modal') closeLiveCamera();
    });
    document.addEventListener('keydown', handleCameraEscape);

    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: false,
        video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 }, height: { ideal: 720 } }
      });
      if (!state.cameraScanning) {
        stream.getTracks().forEach((track) => track.stop());
        return;
      }

      state.cameraStream = stream;
      const video = $('#live-video');
      video.srcObject = stream;
      await video.play();
      if (!state.cameraScanning) return;
      $('#camera-status').textContent = 'Kamera je aktivna. Drži QR kod unutar okvira.';

      if (typeof window.BarcodeDetector === 'function') {
        try {
          state.cameraDetector = new window.BarcodeDetector({ formats: ['qr_code'] });
        } catch {
          state.cameraDetector = null;
        }
      }
      state.cameraLastScan = 0;
      state.cameraFrameCount = 0;
      scanLiveCameraFrame();
    } catch (error) {
      closeLiveCamera();
      const message = error.name === 'NotAllowedError'
        ? 'Dozvoli pregledaču pristup kameri, pa pokušaj ponovo.'
        : error.name === 'NotFoundError'
          ? 'Na ovom uređaju nije pronađena kamera.'
          : error.name === 'NotReadableError'
            ? 'Kamera je zauzeta drugom aplikacijom.'
            : `Kamera nije mogla da se pokrene: ${error.message}`;
      showToast(message, true);
    }
  }

  async function scanLiveCameraFrame() {
    if (!state.cameraScanning) return;
    const video = $('#live-video');
    if (!video || video.readyState < 2 || !video.videoWidth || !video.videoHeight) {
      state.cameraFrame = window.requestAnimationFrame(scanLiveCameraFrame);
      return;
    }

    const now = performance.now();
    if (now - state.cameraLastScan < 130) {
      state.cameraFrame = window.requestAnimationFrame(scanLiveCameraFrame);
      return;
    }
    state.cameraLastScan = now;
    state.cameraFrameCount++;

    let value = '';
    if (state.cameraDetector) {
      try {
        const codes = await state.cameraDetector.detect(video);
        if (codes.length) value = codes[0].rawValue;
      } catch {
        state.cameraDetector = null;
      }
    }

    if (!value) {
      try {
        const scale = Math.min(1, 1200 / Math.max(video.videoWidth, video.videoHeight));
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(video.videoWidth * scale));
        canvas.height = Math.max(1, Math.round(video.videoHeight * scale));
        const context = canvas.getContext('2d', { willReadFrequently: true });
        if (!context) throw new Error('Pregledač ne može da obradi sliku kamere.');
        context.drawImage(video, 0, 0, canvas.width, canvas.height);
        const pixels = context.getImageData(0, 0, canvas.width, canvas.height);
        let result = window.jsQR(pixels.data, pixels.width, pixels.height, { inversionAttempts: 'dontInvert' });
        if (!result && state.cameraFrameCount % 8 === 0) {
          result = window.jsQR(pixels.data, pixels.width, pixels.height, { inversionAttempts: 'attemptBoth' });
        }
        if (result) value = result.data;
      } catch (error) {
        closeLiveCamera();
        const message = error instanceof Error ? error.message : String(error);
        showToast(`QR kod nije mogao biti očitan: ${message}`, true);
        return;
      }
    }

    if (value) {
      closeLiveCamera();
      handleDecodedQr(value);
      return;
    }

    state.cameraFrame = window.requestAnimationFrame(scanLiveCameraFrame);
  }

  async function submitOrder() {
    if (!state.basket.length) return;
    const workOrderNumber = $('#work-order-number').value.trim();
    if (!workOrderNumber) {
      showToast('Unesi broj radnog naloga.', true);
      $('#work-order-number').focus();
      return;
    }
    const button = $('#submit-order');
    button.disabled = true;
    try {
      const result = await api('/api/orders', {
        method: 'POST',
        body: JSON.stringify({
          warehouseId: state.warehouseId,
          workOrderNumber,
          items: state.basket.map((line) => ({ itemId: line.id, quantity: line.quantity }))
        })
      });
      state.basket = [];
      state.workOrderNumber = '';
      await refreshData();
      state.page = 'istorija';
      renderPage();
      showToast(`Radni nalog ${result.workOrderNumber} je evidentiran; stanje je odmah ažurirano.`);
    } catch (error) {
      await refreshData();
      showToast(error.message, true);
    }
  }

  async function initialize() {
    try {
      await checkSession();
    } catch (error) {
      $('#auth').classList.remove('hidden');
      setAuthMode(false);
      showToast(`Aplikacija nije mogla da se poveže sa bazom: ${error.message}`, true);
    }
  }

  initialize();
})();
