(() => {
  const state = {
    setupRequired: false,
    username: 'admin',
    role: 'admin',
    warehouses: [],
    categories: [],
    items: [],
    movements: [],
    orders: [],
    purchaseOrders: [],
    purchaseOrderItemIds: [],
    purchaseOrdersLoaded: false,
    purchaseOrdersLoading: false,
    purchaseOrdersRefreshPending: false,
    purchaseOrdersError: '',
    requisitions: [],
    requisitionsLoaded: false,
    requisitionsLoading: false,
    requisitionsError: '',
    tools: [],
    toolIssues: [],
    toolMovements: [],
    toolWarehouseId: null,
    defectiveWarehouseId: null,
    toolsLoaded: false,
    toolsLoading: false,
    toolLoadError: '',
    warehouseId: '',
    inventoryAllWarehouses: true,
    historyAllWarehouses: true,
    receiptAllWarehouses: true,
    settingsAllWarehouses: false,
    page: 'pregled',
    basket: [],
    workOrderNumber: '',
    requisitionSearch: '',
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
  const roundQuantity = (value) => Math.round((number(value) + Number.EPSILON) * 10) / 10;
  const formatQuantity = (value, unit = 'kom') => unit === 'kom'
    ? String(Math.round(number(value)))
    : String(roundQuantity(value));
  const isValidQuantity = (value, unit) => Number.isFinite(value)
    && value >= (unit === 'kom' ? 1 : 0.1)
    && (unit === 'kom' ? Number.isInteger(value) : Math.abs(value * 10 - Math.round(value * 10)) < 1e-8);
  const currentWarehouse = () => state.warehouses.find((warehouse) => String(warehouse.id) === String(state.warehouseId));
  const currentItems = () => state.items.filter((item) => String(item.warehouse_id) === String(state.warehouseId));
  const receiptItems = () => state.receiptAllWarehouses ? state.items : currentItems();
  const belowMinimumItems = (items = receiptItems()) => {
    const orderedItemIds = new Set(state.purchaseOrderItemIds.map(String));
    return items
    .filter((item) => number(item.stock) < number(item.minimum_stock) && !orderedItemIds.has(String(item.id)))
    .sort((a, b) => warehouseNameOf(a).localeCompare(warehouseNameOf(b), 'sr') || String(a.sku).localeCompare(String(b.sku), 'sr'));
  };
  const stockedItems = () => state.items.filter((item) => number(item.stock) > 0);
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

  async function createPurchaseOrder() {
    const items = belowMinimumItems();
    if (!items.length) return;
    const quantities = new Map(Array.from(document.querySelectorAll('[data-purchase-quantity]'), (input) => [
      input.dataset.purchaseQuantity,
      Number(input.value)
    ]));
    const orderItems = items.map((item) => ({ ...item, purchase_quantity: quantities.get(String(item.id)) }));
    const invalidItem = orderItems.find((item) => !isValidQuantity(item.purchase_quantity, item.unit));
    if (invalidItem) {
      showToast(`Unesi količinu za poručivanje artikla ${invalidItem.sku} u skladu sa mernom jedinicom.`, true);
      $(`[data-purchase-quantity="${invalidItem.id}"]`)?.focus();
      return;
    }
    const button = $('#create-purchase-order');
    button.disabled = true;
    try {
      const result = await api('/api/purchase-orders', {
        method: 'POST',
        body: JSON.stringify({
          items: orderItems.map((item) => ({ itemId: item.id, quantity: item.purchase_quantity }))
        })
      });
      state.purchaseOrders.unshift(result.order);
      state.purchaseOrderItemIds = Array.from(new Set([
        ...state.purchaseOrderItemIds.map(String),
        ...orderItems.map((item) => String(item.id))
      ]));
      state.purchaseOrdersLoaded = true;
      state.purchaseOrdersError = '';
      renderPage();
      printPurchaseOrder(orderItems, result.order.order_number);
    } catch (error) {
      showToast(error.message, true);
    } finally {
      if (button.isConnected) button.disabled = false;
    }
  }

  function printPurchaseOrder(items, orderNumber) {
    const root = $('#print-root');
    if (!root || !items.length) return;
    try {
      const date = new Intl.DateTimeFormat('sr-RS', { dateStyle: 'long' }).format(new Date());
      const rows = items.map((item) => `<tr><td>${esc(item.sku)}</td><td>${esc(item.description)}<small>${esc(locationOf(item))}</small></td><td>${esc(warehouseNameOf(item))}</td><td>${esc(formatQuantity(item.stock, item.unit))} ${esc(item.unit || 'kom')}</td><td>${esc(formatQuantity(item.minimum_stock, item.unit))} ${esc(item.unit || 'kom')}</td><td>${esc(formatQuantity(item.purchase_quantity, item.unit))} ${esc(item.unit || 'kom')}</td></tr>`).join('');
      root.innerHTML = `<article class="purchase-order-print"><header><p class="eyebrow">MAGACIN</p><h1>Nalog za porudžbinu artikala</h1><p>Broj naloga: ${esc(orderNumber)}</p><p>Datum: ${esc(date)}</p><p>Dobavljač: __________________________________</p></header>
        <table><thead><tr><th>ŠIFRA</th><th>ARTIKAL</th><th>MAGACIN</th><th>STANJE</th><th>MINIMUM</th><th>ZA PORUČIVANJE</th></tr></thead><tbody>${rows}</tbody></table></article>`;
      window.print();
    } catch (error) {
      root.innerHTML = '';
      const message = error instanceof Error ? error.message : String(error);
      showToast(`Nalog za porudžbinu nije mogao da se pripremi za štampu: ${message}`, true);
    }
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
    state.role = data.role || 'admin';
    if (state.role === 'user') {
      state.page = 'izdavanje';
      state.inventoryAllWarehouses = true;
    }
    state.warehouses = data.warehouses || [];
    state.categories = data.categories || [];
    state.items = data.items || [];
    if (!state.warehouses.some((warehouse) => String(warehouse.id) === String(state.warehouseId))) {
      state.warehouseId = state.warehouses[0] ? String(state.warehouses[0].id) : '';
    }
    $('#admin-name').textContent = state.username;
    $('#session-role').textContent = state.role === 'admin' ? 'Administrator' : 'Korisnik';
    $('#session-avatar').textContent = state.role === 'admin'
      ? 'A'
      : state.username.trim().charAt(0).toLocaleUpperCase('sr') || 'K';
    $('#auth').classList.add('hidden');
    $('#application').classList.remove('hidden');
    configureRoleNavigation();
    renderWarehousePicker();
    renderPage();
    loadActivity();
    loadNotifications();
  }

  function configureRoleNavigation() {
    document.querySelectorAll('.nav-link').forEach((link) => {
      if (state.role === 'user') {
        link.classList.toggle('hidden', !['artikli', 'izdavanje'].includes(link.dataset.page));
      } else {
        link.classList.remove('hidden');
      }
    });
    $('.warehouse-picker').classList.toggle('hidden', state.role === 'user' || state.page === 'alat');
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
    await loadNotifications();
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
      if (state.role === 'admin' && state.page === 'istorija') {
        try {
          const requisitionData = await api('/api/requisitions');
          state.requisitions = requisitionData.requisitions || [];
          state.requisitionsError = '';
        } catch (error) {
          state.requisitions = [];
          state.requisitionsError = error.message;
        }
        state.requisitionsLoaded = true;
      }
      if (state.role === 'admin' && state.page === 'istorija') {
        await api('/api/orders/read', { method: 'POST', body: '{}' });
        await loadNotifications();
      }
      renderPage();
    } catch (error) {
      if (requestId === state.activityRequest) showToast(error.message, true);
    }
  }

  async function loadPurchaseOrders(force = false) {
    if (state.purchaseOrdersLoading) {
      if (force) state.purchaseOrdersRefreshPending = true;
      return;
    }
    if (state.purchaseOrdersLoaded && !force) return;
    state.purchaseOrdersLoading = true;
    state.purchaseOrdersError = '';
    try {
      const data = await api('/api/purchase-orders');
      state.purchaseOrders = data.orders || [];
      state.purchaseOrderItemIds = (data.orderedItemIds || []).map(String);
      state.purchaseOrdersLoaded = true;
      if (state.page === 'prijem') renderPage();
    } catch (error) {
      state.purchaseOrdersError = error.message;
      if (state.page === 'prijem') renderPage();
      else showToast(error.message, true);
    } finally {
      state.purchaseOrdersLoading = false;
      if (state.purchaseOrdersRefreshPending) {
        state.purchaseOrdersRefreshPending = false;
        loadPurchaseOrders(true);
      }
    }
  }

  async function loadNotifications() {
    if (state.role !== 'admin') return;
    try {
      const data = await api('/api/notifications');
      const badge = $('#new-orders-badge');
      if (badge) {
        badge.textContent = String(data.unreadOrders || 0);
        badge.classList.toggle('hidden', !data.unreadOrders);
      }
    } catch {
      // Notification status is supplemental and must not block the application.
    }
  }

  function renderWarehousePicker() {
    const select = $('#warehouse-select');
    $('.warehouse-picker').classList.toggle('hidden', state.role === 'user' || state.page === 'alat');
    const allWarehousesOption = ['artikli', 'istorija', 'prijem', 'podesavanja'].includes(state.page) ? '<option value="__all__">Svi magacini</option>' : '';
    select.innerHTML = state.warehouses.length
      ? allWarehousesOption + state.warehouses.map((warehouse) => `<option value="${esc(warehouse.id)}">${esc(warehouse.name)}</option>`).join('')
      : '<option value="">Nema magacina</option>';
    const allWarehousesSelected = (state.page === 'artikli' && state.inventoryAllWarehouses)
      || (state.page === 'istorija' && state.historyAllWarehouses)
      || (state.page === 'prijem' && state.receiptAllWarehouses)
      || (state.page === 'podesavanja' && state.settingsAllWarehouses);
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
      } else if (state.page === 'podesavanja') {
        state.settingsAllWarehouses = true;
        renderPage();
      }
      return;
    }
    const warehouseChanged = String(state.warehouseId) !== String(event.target.value);
    state.warehouseId = event.target.value;
    if (state.page === 'artikli') state.inventoryAllWarehouses = false;
    if (state.page === 'istorija') state.historyAllWarehouses = false;
    if (state.page === 'prijem') state.receiptAllWarehouses = false;
    if (state.page === 'podesavanja') state.settingsAllWarehouses = false;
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
    if (state.role === 'user' && !['artikli', 'izdavanje'].includes(link.dataset.page)) return;
    event.preventDefault();
    state.page = link.dataset.page;
    $('#sidebar').classList.remove('open');
    renderPage();
    if (state.page === 'alat') loadTools();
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
    if (state.role === 'user' && state.page === 'alat') state.page = 'izdavanje';
    const titles = {
      pregled: 'Pregled',
      artikli: 'Stanje zaliha',
      prijem: 'Prijem robe',
      izdavanje: 'Trebovanje',
      alat: 'Alat',
      istorija: 'Promet i nalozi',
      podesavanja: 'Podešavanja'
    };
    renderWarehousePicker();
    setPageTitle(titles[state.page] || 'Pregled');
    $('#footer-date').textContent = new Intl.DateTimeFormat('sr-RS', { dateStyle: 'medium' }).format(new Date());
    if (!state.warehouses.length && !['podesavanja', 'alat'].includes(state.page)) {
      if (state.role === 'user') {
        content.innerHTML = emptyState('Nema dostupnih artikala', 'Administrator još nije dodao magacine i artikle.');
        return;
      }
      content.innerHTML = noWarehouseTemplate();
      bindWarehouseForm();
      return;
    }
    if (state.page === 'prijem' && state.role === 'admin'
      && !state.purchaseOrdersLoaded && !state.purchaseOrdersLoading && !state.purchaseOrdersError) {
      loadPurchaseOrders();
    }
    const pages = {
      pregled: renderDashboard,
      artikli: renderInventory,
      prijem: renderReceipt,
      izdavanje: renderIssue,
      alat: renderTools,
      istorija: renderHistory,
      podesavanja: renderSettings
    };
    content.innerHTML = (pages[state.page] || renderDashboard)();
    bindPageEvents();
    if (state.page === 'izdavanje') loadRequisitions();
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
    const units = roundQuantity(items.reduce((total, item) => total + number(item.stock), 0));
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
          ${quickLink('▣', 'Trebovanja delova', 'Pregledaj zahteve korisnika', 'izdavanje')}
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
    return `<div class="activity-item"><span class="activity-icon">${isIn ? '↓' : '↑'}</span><span><strong>${esc(movement.sku)} · ${esc(movement.description)}</strong><small>${formatDate(movement.created_at)}${movement.order_id ? ` · Nalog #${esc(movement.order_id)}` : ''}</small></span><span class="activity-qty">${isIn ? '+' : '−'}${esc(movement.quantity)} ${esc(movement.unit || 'kom')}</span></div>`;
  }

  function inventoryTable(items, withActions = true, showWarehouse = false) {
    if (!items.length) return emptyState('Nema artikala', 'Dodaj artikal da bi se prikazao u evidenciji.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>ARTIKAL</th><th>STANJE</th>${showWarehouse ? '<th>MAGACIN</th>' : ''}<th>VRSTA</th><th>LOKACIJA</th>${withActions ? '<th>AKCIJE</th>' : ''}</tr></thead><tbody>
      ${items.map((item) => `<tr><td><span class="sku">${esc(item.sku)}</span><span class="item-description">${esc(item.description)}</span></td><td><span class="stock-badge ${number(item.stock) <= 3 ? 'low' : ''}">${esc(formatQuantity(item.stock, item.unit))} ${esc(item.unit || 'kom')}</span>${number(item.minimum_stock) > 0 ? `<small class="stock-minimum">Min: ${esc(formatQuantity(item.minimum_stock, item.unit))}</small>` : ''}</td>${showWarehouse ? `<td>${esc(warehouseNameOf(item))}</td>` : ''}<td>${esc(item.category || '—')}</td><td>${esc(locationOf(item))}</td>${withActions ? `<td><div class="item-actions"><button class="text-button" data-print-qr="${esc(item.id)}">Štampaj QR</button><button class="text-button" data-edit-item="${esc(item.id)}">Izmeni</button><button class="text-button" data-receive-item="${esc(item.id)}">Dopuni</button>${number(item.stock) <= 0 ? `<button class="text-button button-danger" data-delete-item="${esc(item.id)}">Obriši</button>` : ''}</div></td>` : ''}</tr>`).join('')}
      </tbody></table></div>`;
  }

  function locationOf(item) {
    return [item.row_code, item.shelf_code, item.level_code].filter(Boolean).join(' / ') || 'Nije određena';
  }

  function renderInventory() {
    const items = inventoryItems();
    const results = getInventoryResults(items);
    const actions = state.role === 'admin'
      ? `${items.length && !state.inventoryAllWarehouses ? '<button class="button button-secondary" id="print-all-qr">Štampaj sve QR nalepnice</button>' : ''}<button class="button button-primary" id="add-item">+ Dodaj artikal</button>`
      : '';
    return `<div class="page-heading"><div><h2>Artikli i stanje</h2><p>${results.summary}</p></div><div class="heading-actions">${actions}</div></div>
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
      ? inventoryTable(visible, state.role === 'admin', state.inventoryAllWarehouses)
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
    const items = receiptItems();
    const scope = state.receiptAllWarehouses ? 'svih magacina' : currentWarehouse()?.name || 'magacin';
    const lowItems = state.purchaseOrdersLoaded ? belowMinimumItems(items) : [];
    return `<div class="page-heading"><div><h2>Evidentiraj ulaz robe</h2><p>Odaberi artikal iz ${esc(scope)} i ručno unesi primljenu količinu. Datum i vreme beleže se automatski.</p></div></div>
      <div class="form-layout"><form id="receipt-form" class="form-card">
        <h3>Novi prijem</h3><p>Prijem će odmah povećati stanje izabranog artikla.</p>
        <div class="form-grid">
          <label class="field-full">Pretraži artikal<input id="receipt-search" type="search" value="${esc(state.receiptSearch)}" placeholder="Pretraži šifru ili opis…" autocomplete="off"></label>
          <input name="itemId" id="receipt-item" type="hidden">
          <div class="field-full" id="receipt-selected-item" aria-live="polite"></div>
          <div class="field-full" id="receipt-search-results">${receiptSearchResults(items)}</div>
          <label>Količina<input name="quantity" type="number" min="0.1" step="0.1" inputmode="decimal" placeholder="npr. 2.5" required></label>
          <label>Napomena <span class="muted">(opciono)</span><input name="note" maxlength="160" placeholder="npr. Broj otpremnice"></label>
          <div class="field-full form-actions"><button class="button button-primary" type="submit" ${items.length ? '' : 'disabled'}>Potvrdi prijem</button></div>
        </div>
      </form><div class="scan-instructions"><strong>Kako evidentirati prijem?</strong><br>Pretraži artikle po šifri ili opisu, izaberi rezultat i unesi količinu. Ako artikla nema u evidenciji, prvo ga dodaj u odeljku „Stanje zaliha“. Sva zaduženja ostaju zabeležena u istoriji.</div></div>
      <section class="form-card purchase-order-card"><div class="purchase-order-heading"><div><h3>Artikli ispod minimalne količine</h3><p>Predložena porudžbina dopunjava stanje do minimuma; možeš izmeniti količinu pre štampe.</p></div><span class="muted">${state.purchaseOrdersLoaded ? `${lowItems.length} artikala` : 'Učitavanje…'}</span></div>
        ${state.purchaseOrdersLoaded ? purchaseOrderTable(lowItems) : state.purchaseOrdersError
          ? `<div class="empty-state"><strong>Nalozi nisu učitani</strong>${esc(state.purchaseOrdersError)}<button class="text-button" type="button" data-reload-purchase-orders>Pokušaj ponovo</button></div>`
          : emptyState('Učitavanje naloga', 'Lista artikala biće prikazana kada se učitaju prethodne porudžbine.')}
        <div class="form-actions"><button class="button button-primary" id="create-purchase-order" type="button" ${lowItems.length ? '' : 'disabled'}>Kreiraj nalog za porudžbinu</button></div>
      </section>
      <section class="form-card purchase-order-card"><div class="purchase-order-heading"><div><h3>Sačuvani nalozi za porudžbinu</h3><p>Izaberi broj naloga da pogledaš poručene artikle.</p></div></div>
        ${state.purchaseOrdersLoaded ? purchaseOrdersTable() : emptyState('Učitavanje naloga', 'Sačuvani nalozi biće prikazani nakon učitavanja.')}
      </section>`;
  }

  function purchaseOrderTable(items) {
    if (!items.length) return emptyState('Nema artikala ispod minimuma', 'Kada stanje nekog artikla padne ispod minimalne količine, on će se pojaviti ovde.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>ARTIKAL</th>${state.receiptAllWarehouses ? '<th>MAGACIN</th>' : ''}<th>STANJE</th><th>MINIMUM</th><th>ZA PORUČIVANJE</th></tr></thead><tbody>
      ${items.map((item) => {
        const isCount = (item.unit || 'kom') === 'kom';
        const deficit = number(item.minimum_stock) - number(item.stock);
        const suggestedQuantity = isCount ? Math.max(1, Math.ceil(deficit)) : roundQuantity(Math.max(0.1, deficit));
        return `<tr><td><span class="sku">${esc(item.sku)}</span><span class="item-description">${esc(item.description)} · ${esc(locationOf(item))}</span></td>${state.receiptAllWarehouses ? `<td>${esc(warehouseNameOf(item))}</td>` : ''}<td>${esc(formatQuantity(item.stock, item.unit))} ${esc(item.unit || 'kom')}</td><td>${esc(formatQuantity(item.minimum_stock, item.unit))} ${esc(item.unit || 'kom')}</td><td><input data-purchase-quantity="${esc(item.id)}" type="number" min="${isCount ? '1' : '0.1'}" step="${isCount ? '1' : '0.1'}" inputmode="${isCount ? 'numeric' : 'decimal'}" value="${suggestedQuantity}" aria-label="Količina za poručivanje za ${esc(item.sku)}"></td></tr>`;
      }).join('')}
      </tbody></table></div>`;
  }

  function purchaseOrdersTable() {
    if (!state.purchaseOrders.length) return emptyState('Nema sačuvanih naloga', 'Kreirani nalozi za porudžbinu biće prikazani ovde.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>BROJ NALOGA</th><th>DATUM I VREME</th><th>KREIRAO</th><th>ARTIKALA</th></tr></thead><tbody>
      ${state.purchaseOrders.map((order) => `<tr><td><button class="history-date-button" type="button" data-purchase-order-detail="${esc(order.id)}">${esc(order.order_number)}</button></td><td>${formatDate(order.created_at)}</td><td>${esc(order.created_by)}</td><td>${esc(order.line_count)}</td></tr>`).join('')}
      </tbody></table></div>`;
  }

  async function showPurchaseOrderDetail(orderId) {
    try {
      const result = await api(`/api/purchase-orders/${encodeURIComponent(orderId)}`);
      const order = result.order;
      const lines = result.lines.map((line) => `<tr><td><span class="sku">${esc(line.sku)}</span><span class="item-description">${esc(line.description)}</span></td><td>${esc(line.warehouse_name)}</td><td>${esc(line.location || '—')}</td><td>${esc(formatQuantity(line.quantity, line.unit))} ${esc(line.unit || 'kom')}</td></tr>`).join('');
      showHistoryDetail(`Nalog za porudžbinu ${order.order_number}`, `<div class="history-details">
        <p><strong>Datum i vreme:</strong> ${formatDate(order.created_at)}</p><p><strong>Kreirao:</strong> ${esc(order.created_by)}</p>
        <h3>Artikli (${result.lines.length})</h3><div class="table-wrap"><table class="data-table"><thead><tr><th>ARTIKAL</th><th>MAGACIN</th><th>LOKACIJA</th><th>KOLIČINA</th></tr></thead><tbody>${lines}</tbody></table></div>
      </div>`);
    } catch (error) {
      showToast(error.message, true);
    }
  }

  function receiptSearchResults(items) {
    const query = state.receiptSearch.trim();
    if (!query) return emptyState('Pretraži artikle', 'Unesi šifru ili opis da pronađeš artikal za prijem.');
    const matches = filterItems(items, state.receiptSearch, '').sort((a, b) =>
      String(a.sku).localeCompare(String(b.sku), 'sr') || warehouseNameOf(a).localeCompare(warehouseNameOf(b), 'sr'));
    if (!matches.length) return emptyState('Nema pronađenih artikala', 'Pokušaj drugu šifru ili opis.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>ARTIKAL</th>${state.receiptAllWarehouses ? '<th>MAGACIN</th>' : ''}<th>VRSTA</th><th>LOKACIJA</th><th>STANJE</th><th>AKCIJA</th></tr></thead><tbody>
      ${matches.map((item) => `<tr><td><span class="sku">${esc(item.sku)}</span><span class="item-description">${esc(item.description)}</span></td>${state.receiptAllWarehouses ? `<td>${esc(warehouseNameOf(item))}</td>` : ''}<td>${esc(item.category || '—')}</td><td>${esc(locationOf(item))}</td><td><span class="stock-badge ${number(item.stock) <= 3 ? 'low' : ''}">${esc(item.stock)} ${esc(item.unit || 'kom')}</span></td><td><button class="text-button" type="button" data-select-receipt-item="${esc(item.id)}">Izaberi</button></td></tr>`).join('')}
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
    const quantityInput = $('#receipt-form [name="quantity"]');
    const isCount = (item.unit || 'kom') === 'kom';
    if ($('#receipt-item').value !== String(item.id)) quantityInput.value = '';
    quantityInput.min = isCount ? '1' : '0.1';
    quantityInput.step = isCount ? '1' : '0.1';
    quantityInput.inputMode = isCount ? 'numeric' : 'decimal';
    $('#receipt-item').value = item.id;
    $('#receipt-selected-item').innerHTML = `<div class="result-card"><strong>${esc(item.sku)} · ${esc(item.description)}</strong><small>${esc(warehouseNameOf(item))} · ${esc(locationOf(item))} · stanje: ${esc(item.stock)} ${esc(item.unit || 'kom')}</small></div>`;
    $('#receipt-search-results').innerHTML = '';
  }

  function renderIssue() {
    const isAdmin = state.role === 'admin';
    return `<div class="page-heading"><div><h2>Trebovanje delova</h2><p>${isAdmin ? 'Pregledaj zahteve korisnika, označi pripremljene naloge kao spremne, otkaži stavke ili trebovanja, pa potvrdi predaju.' : 'Izaberi potrebne delove i pošalji trebovanje magacioneru. Stanje se menja tek kada magacioner potvrdi predaju.'}</p></div></div>
      ${isAdmin ? `<section class="form-card"><div class="requisition-panel-heading"><h3>Primljena trebovanja</h3><button class="button button-secondary" type="button" data-reload-requisitions>Osveži</button></div>${requisitionList(true)}</section>` : `<div class="form-layout">
        <section class="form-card"><h3>Stavke trebovanja</h3><p>Broj radnog naloga je obavezan. Artikle možeš pronaći po šifri ili opisu; stanje je informativno i ne menja se slanjem zahteva.</p>
          <label class="field-full">Broj radnog naloga<input id="work-order-number" type="text" inputmode="numeric" maxlength="80" autocomplete="off" placeholder="Unesi broj radnog naloga" value="${esc(state.workOrderNumber)}" required></label>
          <label class="field-full requisition-search-label">Pretraži artikle<input id="requisition-search" type="search" placeholder="Šifra ili opis artikla…" value="${esc(state.requisitionSearch)}"></label>
          <div id="requisition-search-results" class="requisition-search-results">${requisitionSearchResults()}</div>
          <label class="field-full">Šifra artikla / QR sadržaj
            <div class="scan-row"><input id="scan-code" autocomplete="off" placeholder="Unesi šifru artikla…" aria-label="Šifra artikla"><button id="scan-camera" class="button button-secondary" type="button" aria-label="Pokreni skeniranje QR koda uživo">▣ Kamera uživo</button></div>
          </label>
          <div class="form-actions"><button id="add-to-requisition" class="button button-secondary" type="button">Dodaj šifru</button></div>
          <div id="issue-result"></div>
          <h3 class="requisition-basket-title">Sadržaj trebovanja</h3><p id="basket-summary">${state.basket.length} stavki u trebovanju.</p>
          <div id="basket-list" class="basket-list">${basketTemplate()}</div>
          <div class="form-actions"><button id="submit-requisition" class="button button-primary" type="button" ${state.basket.length ? '' : 'disabled'}>Pošalji trebovanje</button></div>
        </section>
        <section class="form-card"><div class="requisition-panel-heading"><h3>Moja trebovanja</h3><button class="button button-secondary" type="button" data-reload-requisitions>Osveži</button></div>${requisitionList(false)}</section>
      </div>`}`;
  }

  function requisitionSearchResults() {
    const query = state.requisitionSearch.trim().toLocaleLowerCase('sr');
    if (!query) return '<div class="empty-state">Unesi šifru ili deo opisa da pronađeš artikal.</div>';
    const matches = state.items.filter((item) =>
      `${item.sku} ${item.description} ${warehouseNameOf(item)}`.toLocaleLowerCase('sr').includes(query)
    );
    if (!matches.length) return '<div class="empty-state">Nema pronađenih artikala.</div>';
    return matches.map((item) => {
      const available = number(item.stock) > 0;
      return `<div class="requisition-search-result${available ? '' : ' out-of-stock'}"><span><strong>${esc(item.sku)} · ${esc(item.description)}</strong><small>${esc(warehouseNameOf(item))} · ${esc(locationOf(item))} · stanje: ${esc(item.stock)} ${esc(item.unit || 'kom')}</small></span><button class="text-button" type="button" data-add-requisition-item="${esc(item.id)}" ${available ? '' : 'disabled title="Nema na stanju"'}>${available ? 'Dodaj' : 'Nema'}</button></div>`;
    }).join('');
  }

  function updateRequisitionSearchResults() {
    const results = $('#requisition-search-results');
    if (!results) return;
    results.innerHTML = requisitionSearchResults();
    results.querySelectorAll('[data-add-requisition-item]').forEach((button) => button.addEventListener('click', () => {
      const item = state.items.find((entry) => String(entry.id) === button.dataset.addRequisitionItem);
      if (!item) return;
      if (!addItemToRequisition(item)) return;
      renderPage();
    }));
  }

  function requisitionList(isAdmin) {
    if (!state.requisitionsLoaded) return '<div class="empty-state">Učitavanje trebovanja…</div>';
    if (state.requisitionsError) {
      return `<div class="empty-state"><strong>Ne mogu da učitam trebovanja</strong>${esc(state.requisitionsError)}<button class="button button-secondary" type="button" data-reload-requisitions>Pokušaj ponovo</button></div>`;
    }
    const requests = isAdmin
      ? state.requisitions.filter((request) => request.status !== 'HANDED_OVER' && !isCancelledRequisition(request))
      : state.requisitions;
    if (!requests.length) return emptyState('Nema trebovanja', isAdmin ? 'Korisnička trebovanja će se prikazati ovde.' : 'Tvoja poslata trebovanja prikazaće se ovde.');
    const statusLabels = { PENDING: 'Čeka pripremu', READY: 'Spremno za preuzimanje', HANDED_OVER: 'Predato', CANCELLED: 'Otkazano' };
    return `<div class="requisition-list">${requests.map((request) => `<article class="requisition-entry">
      <div class="requisition-heading"><span><strong>Trebovanje #${esc(request.id)} · RN ${esc(request.work_order_number)}</strong><small>${isAdmin ? `Korisnik: ${esc(request.created_by)} · ` : ''}Kreirano: ${formatDate(request.created_at)}</small></span><span class="type-badge ${request.cancelled_at ? 'cancelled' : request.status === 'PENDING' ? 'pending' : request.status === 'READY' ? 'ready' : 'handed-over'}">${request.cancelled_at ? statusLabels.CANCELLED : esc(statusLabels[request.status] || request.status)}</span></div>
      <ul class="requisition-lines">${request.lines.map((line) => `<li class="${line.cancelled_at ? 'cancelled' : ''}"><strong>${esc(line.sku)} · ${esc(line.description)}</strong><span>${esc(line.quantity)} ${esc(line.unit || 'kom')} · ${esc(line.warehouse_name)} · ${esc([line.row_code, line.shelf_code, line.level_code].filter(Boolean).join(' / ') || 'Lokacija nije određena')}</span>${line.cancelled_at ? `<small class="requisition-meta">Artikal otkazan: ${formatDate(line.cancelled_at)}${line.cancelled_by ? ` · ${esc(line.cancelled_by)}` : ''}</small>` : ''}${isAdmin && !request.cancelled_at && request.status !== 'HANDED_OVER' && !line.cancelled_at ? `<button class="button button-danger" type="button" data-cancel-requisition-line="${esc(request.id)}" data-cancel-line-item="${esc(line.item_id)}">Otkaži artikal</button>` : ''}</li>`).join('')}</ul>
      ${request.status === 'READY' ? `<p class="requisition-meta">Spremno: ${formatDate(request.ready_at)}${request.ready_by ? ` · ${esc(request.ready_by)}` : ''}</p>` : ''}
      ${request.status === 'HANDED_OVER' ? `<p class="requisition-meta">Predato: ${formatDate(request.handed_over_at)}${request.handed_over_by ? ` · ${esc(request.handed_over_by)}` : ''}</p>` : ''}
      ${request.cancelled_at ? `<p class="requisition-meta">Otkazano: ${formatDate(request.cancelled_at)}${request.cancelled_by ? ` · ${esc(request.cancelled_by)}` : ''}</p>` : ''}
      ${isAdmin ? `<div class="form-actions">${request.status === 'PENDING' && !request.cancelled_at ? `<button class="button button-primary" type="button" data-ready-requisition="${esc(request.id)}">Potvrdi da je spremno</button>` : ''}${request.status === 'READY' && !request.cancelled_at ? `<button class="button button-primary" type="button" data-handover-requisition="${esc(request.id)}">Potvrdi predaju</button>` : ''}${request.status !== 'HANDED_OVER' && !request.cancelled_at ? `<button class="button button-danger" type="button" data-cancel-requisition="${esc(request.id)}">Otkaži trebovanje</button>` : ''}</div>` : ''}
    </article>`).join('')}</div>`;
  }

  async function loadRequisitions(force = false) {
    if (state.requisitionsLoading || (state.requisitionsLoaded && !force)) return;
    state.requisitionsLoading = true;
    state.requisitionsError = '';
    try {
      const data = await api('/api/requisitions');
      state.requisitions = data.requisitions || [];
      state.requisitionsLoaded = true;
    } catch (error) {
      state.requisitionsError = error.message;
      state.requisitionsLoaded = true;
    } finally {
      state.requisitionsLoading = false;
      if (state.page === 'izdavanje') renderPage();
    }
  }

  async function updateRequisitionStatus(requestId, action) {
    if (action === 'handover' && !window.confirm('Potvrđuješ da je trebovanje predato korisniku? Stanje zaliha biće umanjeno.')) return;
    try {
      await api(`/api/requisitions/${encodeURIComponent(requestId)}/${action}`, { method: 'POST', body: '{}' });
      if (action === 'handover') await refreshData();
      await loadRequisitions(true);
      showToast(action === 'ready' ? 'Trebovanje je označeno kao spremno.' : 'Predaja je potvrđena i stanje zaliha je ažurirano.');
    } catch (error) {
      showToast(error.message, true);
    }
  }

  async function cancelRequisition(requestId, itemId = null) {
    const isLine = itemId !== null;
    const message = isLine
      ? 'Otkažeš ovaj artikal u trebovanju?'
      : 'Otkažeš celo trebovanje? Ova radnja se ne može poništiti.';
    if (!window.confirm(message)) return;
    const path = isLine
      ? `/api/requisitions/${encodeURIComponent(requestId)}/lines/${encodeURIComponent(itemId)}/cancel`
      : `/api/requisitions/${encodeURIComponent(requestId)}/cancel`;
    try {
      const result = await api(path, { method: 'POST', body: '{}' });
      await loadRequisitions(true);
      const message = isLine
        ? (result.requestStatus === 'CANCELLED' ? 'Artikal je otkazan; trebovanje je zatvoreno jer više nema aktivnih artikala.' : 'Artikal je otkazan u trebovanju.')
        : 'Trebovanje je otkazano.';
      showToast(message);
    } catch (error) {
      showToast(error.message, true);
    }
  }

  async function loadTools() {
    if (state.toolsLoading) return;
    state.toolsLoading = true;
    try {
      const data = await api('/api/tools');
      state.tools = data.tools || [];
      state.toolIssues = data.issues || [];
      state.toolMovements = data.movements || [];
      state.toolWarehouseId = data.toolWarehouseId || null;
      state.defectiveWarehouseId = data.defectiveWarehouseId || null;
      state.toolsLoaded = true;
      state.toolLoadError = '';
    } catch (error) {
      state.toolLoadError = error.message;
    } finally {
      state.toolsLoading = false;
      if (state.page === 'alat') renderPage();
    }
  }

  function renderTools() {
    if (!state.toolsLoaded) {
      if (state.toolLoadError) {
        return `<div class="page-heading"><div><h2>Zaduživanje alata</h2><p>Nije moguće učitati evidenciju alata.</p></div></div><section class="form-card"><p>${esc(state.toolLoadError)}</p><button class="button button-primary" type="button" data-reload-tools>Pokušaj ponovo</button></section>`;
      }
      return `<div class="page-heading"><div><h2>Zaduživanje alata</h2><p>Evidencija dostupnog i zaduženog alata.</p></div></div><section class="form-card"><p>Učitavanje evidencije alata…</p></section>`;
    }
    if (!state.toolWarehouseId || !state.defectiveWarehouseId) {
      const missing = [
        !state.toolWarehouseId ? 'Skladište alata' : '',
        !state.defectiveWarehouseId ? 'Neispravan alat' : ''
      ].filter(Boolean).join(' i ');
      return `<div class="page-heading"><div><h2>Zaduživanje alata</h2><p>Za korišćenje ove evidencije potrebni su posebni magacini.</p></div></div>
        <section class="form-card"><h3>Nedostaje ${esc(missing)}</h3><p>U podešavanjima prvo kreiraj magacin${missing.includes(' i ') ? 'e' : ''} sa tačno navedenim nazivom.</p>${state.role === 'admin' ? '<button class="button button-primary" type="button" data-go="podesavanja">Otvori podešavanja</button>' : '<p>Obavesti administratora da kreira potrebne magacine.</p>'}</section>`;
    }
    const availableTools = state.tools.filter((tool) => number(tool.available_stock) > 0);
    const choices = availableTools.length
      ? `<div class="tool-choice-list">${availableTools.map((tool) => `<label class="tool-choice"><input type="checkbox" data-tool-check="${esc(tool.id)}"><span><strong>${esc(tool.sku)} · ${esc(tool.name)}</strong><small>Dostupno: ${esc(tool.available_stock)}</small></span><input type="number" min="1" max="${esc(tool.available_stock)}" step="1" value="1" data-tool-quantity="${esc(tool.id)}" aria-label="Količina za ${esc(tool.name)}" disabled></label>`).join('')}</div>`
      : emptyState('Nema dostupnog alata', 'Dodaj alat i početno stanje da bi mogao da se zaduži.');
    return `<div class="page-heading"><div><h2>Zaduživanje alata</h2><p>Izaberi alat i količinu, pa unesi kome, gde i za koji posao se predaje.</p></div>${state.role === 'admin' ? '<button class="button button-primary" type="button" data-add-tool>+ Dodaj alat</button>' : ''}</div>
      <div class="form-layout"><form id="tool-issue-form" class="form-card">
        <h3>Novo zaduženje</h3><p>Raspoloživa količina umanjiće se nakon potvrde.</p>
        <div class="form-grid">${choices}
          <label class="field-full">Predato na korišćenje<input name="recipient" required minlength="2" maxlength="120" placeholder="Ime i prezime"></label>
          <label class="field-full">Lokacija<input name="location" required minlength="2" maxlength="160" placeholder="Gde se alat nosi"></label>
          <label class="field-full">Posao<input name="job" required minlength="2" maxlength="160" placeholder="Opis posla"></label>
          <label class="field-full">Broj naloga<input name="workOrderNumber" required minlength="1" maxlength="80" placeholder="Broj radnog naloga"></label>
          <div class="field-full form-actions"><button class="button button-primary" type="submit" ${availableTools.length ? '' : 'disabled'}>Potvrdi zaduženje</button></div>
        </div>
      </form><section class="form-card"><h3>Stanje alata</h3><p>Alati u „Skladište alata” i „Neispravan alat”.</p>
        ${toolsStockTable(state.tools, state.role === 'admin')}
      </section></div>
      <section class="form-card tool-section"><h3>Aktivna zaduženja</h3><p>Razduži alat povratom ili evidentiraj neispravnu količinu.</p>${toolIssuesTable(state.toolIssues)}</section>
      <section class="form-card tool-section"><h3>Nedavne promene</h3>${toolMovementsTable(state.toolMovements)}</section>`;
  }

  function toolsStockTable(tools, canAddStock) {
    if (!tools.length) return emptyState('Još nema alata', 'Dodaj prvi alat i njegovu početnu količinu.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>ŠIFRA</th><th>ALAT</th><th>SKLADIŠTE ALATA</th><th>NEISPRAVAN ALAT</th><th>AKCIJE</th></tr></thead><tbody>
      ${tools.map((tool) => `<tr><td><span class="sku">${esc(tool.sku)}</span></td><td>${esc(tool.name)}</td><td>${esc(tool.available_stock)}</td><td>${esc(tool.defective_stock)}</td><td><div class="tool-actions">${canAddStock ? `<button class="text-button" type="button" data-add-tool-stock="${esc(tool.id)}">Dopuni</button><button class="text-button" type="button" data-edit-tool="${esc(tool.id)}">Izmeni</button><button class="text-button button-danger" type="button" data-delete-tool="${esc(tool.id)}">Obriši</button>` : ''}<button class="text-button button-danger" type="button" data-transfer-defective="${esc(tool.id)}" ${number(tool.available_stock) > 0 ? '' : 'disabled'}>Prebaci</button></div></td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function toolIssuesTable(issues) {
    if (!issues.length) return emptyState('Nema aktivnih zaduženja', 'Potvrđena zaduženja alata prikazaće se ovde.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>DATUM</th><th>ALAT</th><th>ZADUŽIO</th><th>PREDATO</th><th>LOKACIJA / POSAO</th><th>NALOG</th><th>PREOSTALO</th><th>AKCIJA</th></tr></thead><tbody>
      ${issues.map((line) => `<tr><td>${formatDate(line.created_at)}</td><td><span class="sku">${esc(line.sku)}</span><span class="item-description">${esc(line.name)}</span></td><td>${esc(line.created_by)}</td><td>${esc(line.recipient)}</td><td>${esc(line.location)}<span class="item-description">${esc(line.job)}</span></td><td>${esc(line.work_order_number)}</td><td>${esc(line.outstanding_quantity)} / ${esc(line.quantity)}</td><td><div class="tool-actions"><button class="text-button" type="button" data-resolve-tool="${esc(line.issue_id)}" data-tool-id="${esc(line.tool_id)}" data-tool-action="RETURN" data-outstanding="${esc(line.outstanding_quantity)}">Vrati</button><button class="text-button button-danger" type="button" data-resolve-tool="${esc(line.issue_id)}" data-tool-id="${esc(line.tool_id)}" data-tool-action="DEFECTIVE" data-outstanding="${esc(line.outstanding_quantity)}">Neispravan</button></div></td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function toolMovementsTable(movements) {
    if (!movements.length) return emptyState('Nema promena', 'Zaduženja, povrati i premeštanja biće zabeleženi ovde.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>DATUM</th><th>TIP</th><th>ALAT</th><th>KOLIČINA</th><th>OD</th><th>DO</th><th>NAPOMENA</th><th>KORISNIK</th></tr></thead><tbody>
      ${movements.map((movement) => `<tr><td>${formatDate(movement.created_at)}</td><td>${esc(movement.kind_label)}</td><td><span class="sku">${esc(movement.sku)}</span><span class="item-description">${esc(movement.name)}</span></td><td>${esc(movement.quantity)} ${esc(movement.unit || 'kom')}</td><td>${esc(movement.source_name || '—')}</td><td>${esc(movement.destination_name || '—')}</td><td>${esc(movement.note || '—')}</td><td>${esc(movement.created_by)}</td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function basketTemplate() {
    if (!state.basket.length) return '<div class="empty-state">Pretraži artikle ili unesi šifru da ih dodaš u trebovanje.</div>';
    return state.basket.map((line) => {
      const isCount = (line.unit || 'kom') === 'kom';
      return `<div class="basket-row"><span><strong>${esc(line.sku)} · ${esc(line.description)}</strong><small>${esc(warehouseNameOf(line))} · stanje: ${esc(line.stock)} ${esc(line.unit || 'kom')} · ${esc(locationOf(line))}</small></span><input type="number" min="${isCount ? '1' : '0.1'}" step="${isCount ? '1' : '0.1'}" inputmode="${isCount ? 'numeric' : 'decimal'}" value="${esc(line.quantity)}" data-basket-quantity="${esc(line.id)}" aria-label="Količina za ${esc(line.sku)}"><button class="remove-line" type="button" data-remove-line="${esc(line.id)}" aria-label="Ukloni ${esc(line.sku)}">×</button></div>`;
    }).join('');
  }

  function renderHistory() {
    const warehouse = currentWarehouse();
    const scope = state.historyAllWarehouses ? 'svih magacina' : warehouse?.name || 'magacin';
    return `<div class="page-heading"><div><h2>Promet i nalozi</h2><p>Pregled ulaza, izlaza i kreiranih naloga za ${esc(scope)}.</p></div><div class="heading-actions"><button class="button button-secondary" type="button" data-export-movements>Izvezi promet CSV</button></div></div>
      <section class="panel"><div class="panel-heading"><h3>Promet artikala</h3><span class="muted">${state.movements.length + (state.role === 'admin' ? cancelledRequisitions().length : 0)} poslednjih stavki</span></div><div class="history-table-scroll">${movementTable()}</div></section>
      <div style="height:15px"></div>
      <section class="panel"><div class="panel-heading"><h3>Nalozi za preuzimanje</h3><span class="muted">${state.orders.length} poslednjih naloga</span></div><div class="history-table-scroll">${orderTable()}</div></section>
      ${state.role === 'admin' ? `<div style="height:15px"></div><section class="panel"><div class="panel-heading"><h3>Predata trebovanja</h3><span class="muted">${handedOverRequisitions().length} trebovanja</span><button class="button button-secondary" type="button" data-reload-requisitions>Osveži</button></div><div class="history-table-scroll">${requisitionHistoryTable()}</div></section>` : ''}`;
  }

  function movementTable() {
    const cancelledRequests = state.role === 'admin' ? cancelledRequisitions() : [];
    if (!state.movements.length && !cancelledRequests.length) return emptyState('Nema evidentiranih promena', 'Promene stanja će se prikazati kada evidentiraš prijem ili izdavanje.');
    const warehouseColumn = state.historyAllWarehouses;
    const entries = [
      ...state.movements.map((movement) => ({ type: 'movement', created_at: movement.created_at, movement })),
      ...cancelledRequests.map((request) => ({ type: 'cancelled-requisition', created_at: request.cancelled_at, request }))
    ].sort((a, b) => new Date(b.created_at).getTime() - new Date(a.created_at).getTime());
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>DATUM I VREME</th><th>TIP</th>${warehouseColumn ? '<th>MAGACIN</th>' : ''}<th>ARTIKAL</th><th>KOLIČINA</th><th>NAPOMENA / NALOG</th></tr></thead><tbody>
      ${entries.map((entry) => {
        if (entry.type === 'cancelled-requisition') {
          const request = entry.request;
          const warehouseNames = Array.from(new Set(request.lines.map((line) => line.warehouse_name).filter(Boolean)));
          return `<tr><td><button class="history-date-button" type="button" data-history-requisition="${esc(request.id)}">${formatDate(request.cancelled_at)}</button></td><td><span class="type-badge cancelled">Otkazano</span></td>${warehouseColumn ? `<td>${esc(warehouseNames.join(', ') || '—')}</td>` : ''}<td><span class="sku">Trebovanje #${esc(request.id)}</span><span class="item-description">RN ${esc(request.work_order_number || '—')} · ${esc(request.created_by || '—')}</span></td><td>—</td><td>${request.cancelled_by ? `Otkazao: ${esc(request.cancelled_by)}` : 'Otkazano trebovanje'}</td></tr>`;
        }
        const movement = entry.movement;
        return `<tr><td><button class="history-date-button" type="button" data-history-movement="${esc(movement.id)}">${formatDate(movement.created_at)}</button></td><td><span class="type-badge ${movement.kind === 'IN' ? 'in' : 'out'}">${movement.kind === 'IN' ? 'Ulaz' : 'Izlaz'}</span></td>${warehouseColumn ? `<td>${esc(movement.warehouse_name || '—')}</td>` : ''}<td><span class="sku">${esc(movement.sku)}</span><span class="item-description">${esc(movement.description)}</span></td><td>${movement.kind === 'IN' ? '+' : '−'}${esc(movement.quantity)} ${esc(movement.unit || 'kom')}</td><td>${movement.order_id ? `RN ${esc(movement.work_order_number || '—')} · nalog #${esc(movement.order_id)}` : esc(movement.note || '—')}</td></tr>`;
      }).join('')}
      </tbody></table></div>`;
  }

  function orderTable() {
    if (!state.orders.length) return emptyState('Nema naloga', 'Potvrđeni nalozi za preuzimanje prikazaće se ovde.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>RADNI NALOG</th><th>INTERNI BROJ</th><th>KREIRAO</th><th>MAGACINI</th><th>DATUM I VREME</th><th>BROJ ARTIKALA</th><th>UKUPNO JEDINICA</th></tr></thead><tbody>
      ${state.orders.map((order) => `<tr><td><span class="sku">${esc(order.work_order_number || '—')}</span></td><td>#${esc(order.id)}</td><td>${esc(order.created_by || '—')}${Number(order.is_read) === 0 ? ' · <strong>Novo</strong>' : ''}</td><td>${esc(order.warehouse_names || '—')}</td><td><button class="history-date-button" type="button" data-history-order="${esc(order.id)}">${formatDate(order.created_at)}</button></td><td>${esc(order.line_count)}</td><td>${esc(order.unit_count)}</td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function requisitionHistoryTable() {
    if (!state.requisitionsLoaded) return '<div class="empty-state">Učitavanje predatih trebovanja…</div>';
    if (state.requisitionsError) {
      return `<div class="empty-state"><strong>Ne mogu da učitam predate trebovanja</strong>${esc(state.requisitionsError)}</div>`;
    }
    const requests = handedOverRequisitions();
    if (!requests.length) return emptyState('Nema predatih trebovanja', 'Trebovanja će se prikazati ovde nakon potvrde predaje.');
    return `<div class="table-wrap"><table class="data-table"><thead><tr><th>DATUM I VREME PREDAJE</th><th>RADNI NALOG</th><th>TREBOVANJE</th><th>KORISNIK</th><th>BROJ ARTIKALA</th></tr></thead><tbody>
      ${requests.map((request) => `<tr><td><button class="history-date-button" type="button" data-history-requisition="${esc(request.id)}">${formatDate(request.handed_over_at)}</button></td><td>${esc(request.work_order_number || '—')}</td><td>#${esc(request.id)}</td><td>${esc(request.created_by || '—')}</td><td>${request.lines.filter((line) => !line.cancelled_at).length}</td></tr>`).join('')}
      </tbody></table></div>`;
  }

  function handedOverRequisitions() {
    const requests = state.requisitions.filter((request) => request.status === 'HANDED_OVER');
    if (state.historyAllWarehouses) return requests;
    const warehouseName = currentWarehouse()?.name;
    return requests.filter((request) => request.lines.some((line) => line.warehouse_name === warehouseName));
  }

  function isCancelledRequisition(request) {
    return Boolean(request.cancelled_at) || request.status === 'CANCELLED';
  }

  function cancelledRequisitions() {
    const requests = state.requisitions.filter(isCancelledRequisition);
    if (state.historyAllWarehouses) return requests;
    const warehouseName = currentWarehouse()?.name;
    return requests.filter((request) => request.lines.some((line) => line.warehouse_name === warehouseName));
  }

  function showHistoryDetail(title, content) {
    const root = $('#modal-root');
    root.innerHTML = `<div class="modal-backdrop" id="history-detail-backdrop"><section class="modal-card history-modal-card" role="dialog" aria-modal="true" aria-labelledby="history-detail-title">
      <p class="eyebrow">PROMET I NALOZI</p><h2 id="history-detail-title">${esc(title)}</h2>${content}
      <div class="form-actions"><button class="button button-primary" id="close-history-detail" type="button">Zatvori</button></div>
    </section></div>`;
    const close = () => { root.innerHTML = ''; };
    $('#close-history-detail').addEventListener('click', close);
    $('#history-detail-backdrop').addEventListener('click', (event) => {
      if (event.target.id === 'history-detail-backdrop') close();
    });
  }

  function showRequisitionHistoryDetail(request) {
    const lines = request.lines.map((line) => `<li class="${line.cancelled_at ? 'cancelled' : ''}"><strong>${esc(line.sku)} · ${esc(line.description)}</strong><span>${esc(line.quantity)} ${esc(line.unit || 'kom')} · ${esc(line.warehouse_name)} · ${esc([line.row_code, line.shelf_code, line.level_code].filter(Boolean).join(' / ') || 'Lokacija nije određena')}</span></li>`).join('');
    const statusDetails = isCancelledRequisition(request)
      ? `<p><strong>Otkazano:</strong> ${formatDate(request.cancelled_at)}${request.cancelled_by ? ` · ${esc(request.cancelled_by)}` : ''}</p>`
      : `<p><strong>Predato:</strong> ${formatDate(request.handed_over_at)}${request.handed_over_by ? ` · ${esc(request.handed_over_by)}` : ''}</p>`;
    showHistoryDetail(`Trebovanje #${request.id}`, `<div class="history-details">
      <p><strong>Radni nalog:</strong> ${esc(request.work_order_number || '—')}</p>
      <p><strong>Korisnik:</strong> ${esc(request.created_by || '—')}</p>
      <p><strong>Kreirano:</strong> ${formatDate(request.created_at)}</p>
      ${statusDetails}
      <h3>Artikli</h3><ul class="requisition-lines">${lines}</ul>
    </div>`);
  }

  function showMovementHistoryDetail(movement) {
    const requisitionId = String(movement.note || '').match(/Trebovanje #(\d+)/)?.[1];
    const requisition = requisitionId && state.requisitions.find((request) => String(request.id) === requisitionId);
    if (requisition) {
      showRequisitionHistoryDetail(requisition);
      return;
    }
    const isReceipt = movement.kind === 'IN';
    showHistoryDetail(isReceipt ? 'Nalog za ulaz' : 'Detalji prometa', `<div class="history-details">
      <p><strong>Evidencioni broj:</strong> #${esc(movement.id)}</p>
      <p><strong>Datum i vreme:</strong> ${formatDate(movement.created_at)}</p>
      <p><strong>Tip:</strong> ${isReceipt ? 'Ulaz' : 'Izlaz'}</p>
      <p><strong>Artikal:</strong> ${esc(movement.sku)} · ${esc(movement.description)}</p>
      <p><strong>Magacin:</strong> ${esc(movement.warehouse_name || '—')}</p>
      <p><strong>Količina:</strong> ${isReceipt ? '+' : '−'}${esc(movement.quantity)} ${esc(movement.unit || 'kom')}</p>
      <p><strong>Napomena:</strong> ${esc(movement.note || '—')}</p>
    </div>`);
  }

  function showOrderHistoryDetail(order) {
    const lines = state.movements.filter((movement) => String(movement.order_id) === String(order.id));
    const items = lines.length
      ? `<ul class="requisition-lines">${lines.map((line) => `<li><strong>${esc(line.sku)} · ${esc(line.description)}</strong><span>${esc(line.quantity)} ${esc(line.unit || 'kom')} · ${esc(line.warehouse_name || '—')}</span></li>`).join('')}</ul>`
      : '<p>Stavke naloga nisu dostupne u trenutno učitanom prometu.</p>';
    const itemsHeading = lines.length ? `Artikli (${lines.length} prikazano)` : 'Artikli';
    showHistoryDetail(`Nalog #${order.id}`, `<div class="history-details">
      <p><strong>Radni nalog:</strong> ${esc(order.work_order_number || '—')}</p>
      <p><strong>Kreirao:</strong> ${esc(order.created_by || '—')}</p>
      <p><strong>Datum i vreme:</strong> ${formatDate(order.created_at)}</p>
      <p><strong>Magacini:</strong> ${esc(order.warehouse_names || '—')}</p>
      <h3>${itemsHeading}</h3>${items}
    </div>`);
  }

  function renderSettings() {
    const labelItems = stockedItems();
    return `<div class="page-heading"><div><h2>Magacini, vrste i izvoz</h2><p>Magacini koriste zajedničku bazu; svaka evidencija i CSV izvoz su odvojeni po magacinu.</p></div></div>
      <div class="settings-grid">
        <section class="form-card"><h3>Magacini</h3><p>Dodaj fizičke lokacije. Naziv možeš izmeniti u svakom trenutku; magacin možeš obrisati samo kada je ukupno stanje nula i nema sačuvanih naloga ili prometa.</p>
          <form id="warehouse-form" class="form-grid"><label class="field-full">Naziv magacina<input name="name" required minlength="2" maxlength="80" placeholder="npr. Magacin Novi Sad"></label><div class="field-full form-actions"><button class="button button-primary" type="submit">Dodaj magacin</button></div></form>
          <div class="warehouse-list">${state.warehouses.map((warehouse) => {
            const hasStock = number(warehouse.stock) !== 0;
            const hasHistory = number(warehouse.history_count) > 0;
            const isToolWarehouse = ['skladište alata', 'neispravan alat'].includes(String(warehouse.name).toLocaleLowerCase('sr'));
            return `<div class="warehouse-entry"><span><strong>${esc(warehouse.name)}</strong><small>${esc(warehouse.item_count)} artikala · ${esc(warehouse.stock)} kom na stanju · ${esc(warehouse.tool_stock || 0)} alatnih jedinica · ${esc(warehouse.order_count)} naloga</small></span><span class="heading-actions"><button class="text-button" type="button" data-edit-entity="warehouse" data-entity-id="${esc(warehouse.id)}" ${isToolWarehouse ? 'disabled title="Naziv je rezervisan za evidenciju alata."' : ''}>Izmeni</button><button class="text-button button-danger" type="button" data-delete-entity="warehouse" data-entity-id="${esc(warehouse.id)}" ${hasStock || hasHistory ? 'disabled title="Stanje mora biti nula; sačuvani nalozi ili promet ne mogu biti obrisani."' : ''}>Obriši</button></span></div>`;
          }).join('')}</div>
        </section>
        <section class="form-card"><h3>Vrste artikala</h3><p>Grupe za sortiranje artikala. Naziv možeš izmeniti u svakom trenutku; vrstu možeš obrisati samo kada je ukupno stanje nula.</p>
          <form id="category-form" class="form-grid"><label class="field-full">Naziv vrste<input name="name" required minlength="2" maxlength="80" placeholder="npr. Rezervni delovi"></label><div class="field-full form-actions"><button class="button button-primary" type="submit">Dodaj vrstu</button></div></form>
          <div class="warehouse-list">${state.categories.map((category) => {
            const hasStock = number(category.stock) !== 0;
            return `<div class="warehouse-entry"><span><strong>${esc(category.name)}</strong><small>${esc(category.item_count)} artikala · ${esc(category.stock)} kom na stanju</small></span><span class="heading-actions"><button class="text-button" type="button" data-edit-entity="category" data-entity-id="${esc(category.id)}">Izmeni</button><button class="text-button button-danger" type="button" data-delete-entity="category" data-entity-id="${esc(category.id)}" ${hasStock ? 'disabled title="Vrsta se može obrisati samo kada je stanje nula."' : ''}>Obriši</button></span></div>`;
          }).join('') || '<div class="empty-state">Još nema definisanih vrsta.</div>'}</div>
        </section>
        <section class="form-card"><h3>CSV izvoz</h3><p>Preuzmi stanje zaliha ili evidenciju prometa za izabrani magacin ili sve magacine. Fajl je UTF-8 i spreman za Excel.</p>
          <div class="heading-actions"><a class="button button-secondary" href="/api/export/stock.csv?warehouseId=${esc(state.settingsAllWarehouses ? '__all__' : state.warehouseId)}">⇩ Izvezi stanje</a><button class="button button-secondary" type="button" data-export-movements>⇩ Izvezi promet</button></div>
        </section>
        <section class="form-card"><h3>Uvoz artikala iz CSV-a</h3><p>Uvezi šifru, magacin, vrstu artikla i opis. Postojeće šifre se ne menjaju; duplikati se preskaču. Magacini i vrste koji nedostaju biće kreirani.</p>
          <form id="item-import-form" class="form-grid">
            <label class="field-full">CSV fajl<input name="file" type="file" accept=".csv,text/csv" required></label>
            <div class="field-full scan-instructions">Prvi red mora sadržati kolone: <code>sifra,magacin,vrsta,opis</code>. Prihvaćeni su i nazivi <code>sku,warehouse,category,description</code>. Zarez ili tačka-zarez se prepoznaje automatski.</div>
            <div class="field-full form-actions"><button class="button button-primary" type="submit">Uvezi artikle</button></div>
          </form>
          <div id="import-result" class="scan-instructions hidden" role="status" aria-live="polite"></div>
        </section>
        <section class="form-card"><h3>PDF etikete svih magacina</h3><p>Pripremi etiketu za svaki artikal koji je trenutno na stanju u svim magacinima. Svaka etiketa je 100 × 40 mm; u štampačkom prozoru izaberi „Sačuvaj kao PDF“.</p>
          <div class="heading-actions"><button class="button button-primary" id="print-all-warehouses-qr" type="button" ${labelItems.length ? '' : 'disabled'}>Kreiraj PDF etiketa (${labelItems.length})</button></div>
        </section>
        <section class="form-card"><h3>QR kodovi</h3><p>Za svaki artikal koristi QR kod čiji je sadržaj identičan šifri artikla. Svaka QR aplikacija ili štampač može da napravi kod iz te šifre.</p><div class="scan-instructions">Format: <strong>šifra artikla</strong> — na primer <code>ALAT-0142</code><br>Prijem se unosi ručno; QR skeniranje se koristi pri formiranju naloga za preuzimanje.</div></section>
        <section class="form-card"><h3>Korisnici</h3><p>Korisnik može da pregleda stanje svih magacina i kreira naloge za izdavanje. Ne može da menja evidenciju ili bira magacin.</p>
          <form id="user-form" class="form-grid"><label>Korisničko ime<input name="username" required minlength="3" maxlength="40" autocomplete="username" placeholder="npr. operater1"></label><label>Lozinka<input name="password" type="password" required minlength="10" autocomplete="new-password" placeholder="Najmanje 10 znakova"></label><div class="field-full form-actions"><button class="button button-primary" type="submit">Dodaj korisnika</button></div></form>
          <div id="users-list" class="warehouse-list">Učitavanje korisnika…</div>
        </section>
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
        return `<article class="qr-label"><div class="qr-label-code">${code.createSvgTag(5, 4)}</div><div class="qr-label-details"><div class="qr-label-field"><strong class="qr-label-key">Šifra:</strong><span class="qr-label-sku">${esc(item.sku)}</span></div><div class="qr-label-field"><strong class="qr-label-key">Opis:</strong><span class="qr-label-description">${esc(item.description)}</span></div><div class="qr-label-field"><strong class="qr-label-key">Pozicija:</strong><span class="qr-label-location">${esc(locationOf(item))}</span></div></div></article>`;
      });
      const pages = [];
      for (let index = 0; index < labels.length; index += 12) {
        pages.push(`<section class="qr-print-page"><div class="qr-label-grid">${labels.slice(index, index + 12).join('')}</div></section>`);
      }
      root.innerHTML = pages.join('');
      window.print();
    } catch (error) {
      root.innerHTML = '';
      const message = error instanceof Error ? error.message : String(error);
      showToast(`QR kodovi nisu mogli da se naprave za štampu: ${message}`, true);
    }
  }

  async function loadUsersList() {
    const list = $('#users-list');
    if (!list) return;
    try {
      const data = await api('/api/users');
      list.innerHTML = data.users.length
        ? data.users.map((user) => `<div class="warehouse-entry"><strong>${esc(user.username)}</strong><small>${Number(user.active) ? 'Aktivan' : 'Neaktivan'}</small></div>`).join('')
        : '<div class="empty-state">Još nema dodatnih korisnika.</div>';
    } catch (error) {
      list.textContent = error.message;
    }
  }

  function parseImportCsv(text) {
    const source = text.replace(/^\uFEFF/, '');
    let commas = 0;
    let semicolons = 0;
    let quoted = false;
    for (let index = 0; index < source.length; index++) {
      const character = source[index];
      if (character === '"') {
        if (quoted && source[index + 1] === '"') index++;
        else quoted = !quoted;
      } else if (!quoted && (character === '\r' || character === '\n')) {
        break;
      } else if (!quoted && character === ',') {
        commas++;
      } else if (!quoted && character === ';') {
        semicolons++;
      }
    }
    const delimiter = semicolons > commas ? ';' : ',';
    const rows = [];
    let row = [];
    let field = '';
    quoted = false;
    for (let index = 0; index < source.length; index++) {
      const character = source[index];
      if (quoted) {
        if (character === '"' && source[index + 1] === '"') {
          field += '"';
          index++;
        } else if (character === '"') {
          quoted = false;
        } else {
          field += character;
        }
      } else if (character === '"' && field.length === 0) {
        quoted = true;
      } else if (character === delimiter) {
        row.push(field);
        field = '';
      } else if (character === '\r' || character === '\n') {
        row.push(field);
        if (row.some((value) => value.trim())) rows.push(row);
        row = [];
        field = '';
        if (character === '\r' && source[index + 1] === '\n') index++;
      } else {
        field += character;
      }
    }
    if (quoted) throw new Error('CSV sadrži navodnik koji nije zatvoren.');
    row.push(field);
    if (row.some((value) => value.trim())) rows.push(row);
    if (rows.length < 2) throw new Error('CSV mora sadržati zaglavlje i najmanje jedan red artikla.');

    const aliases = {
      sku: 'sku', sifra: 'sku', sifraartikla: 'sku', code: 'sku',
      warehouse: 'warehouse', magacin: 'warehouse', nazivmagacina: 'warehouse',
      category: 'category', vrsta: 'category', vrstaartikla: 'category', kategorija: 'category',
      description: 'description', opis: 'description', naziv: 'description', nazivartikla: 'description'
    };
    const columns = {};
    rows[0].forEach((header, index) => {
      const normalized = header.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLocaleLowerCase('sr').replace(/[^a-z0-9]/g, '');
      const name = aliases[normalized];
      if (name) {
        if (columns[name] !== undefined) throw new Error(`CSV sadrži više kolona za polje „${name}“.`);
        columns[name] = index;
      }
    });
    const required = ['sku', 'warehouse', 'category', 'description'];
    const missing = required.filter((name) => columns[name] === undefined);
    if (missing.length) throw new Error(`Nedostaju kolone u CSV zaglavlju: ${missing.join(', ')}.`);
    const records = rows.slice(1).map((values, index) => ({
      rowNumber: index + 2,
      sku: values[columns.sku] || '',
      warehouse: values[columns.warehouse] || '',
      category: values[columns.category] || '',
      description: values[columns.description] || ''
    }));
    if (records.length > 500) throw new Error('U jednom uvozu može biti najviše 500 redova.');
    return records;
  }

  function renderImportResults(result) {
    const output = $('#import-result');
    if (!output) return;
    const issues = result.issues || [];
    const reasonLabels = {
      invalid_sku: 'Neispravna ili prazna šifra.',
      invalid_warehouse: 'Naziv magacina mora imati 2 do 80 znakova.',
      invalid_category: 'Naziv vrste mora imati najviše 80 znakova.',
      invalid_description: 'Opis mora imati 2 do 240 znakova.',
      duplicate_sku: 'Šifra već postoji; artikal nije izmenjen.'
    };
    const details = issues.length
      ? `<ul>${issues.map((issue) => `<li>Red ${esc(issue.rowNumber)} · ${esc(issue.sku || 'bez šifre')}: ${esc(reasonLabels[issue.reason] || issue.reason)}</li>`).join('')}</ul>`
      : '';
    output.innerHTML = `<strong>Uvezeno: ${esc(result.importedCount)} · već postojeće šifre: ${esc(result.duplicateCount)} · neispravni redovi: ${esc(result.rejectedCount)}</strong>${details}`;
    output.classList.remove('hidden');
  }

  function bindPageEvents() {
    document.querySelectorAll('.history-table-scroll').forEach((wrapper) => {
      const rows = Array.from(wrapper.querySelectorAll('.data-table thead tr, .data-table tbody tr'));
      if (rows.length) {
        const visibleRows = rows.slice(0, 11);
        const height = visibleRows.reduce((total, row) => total + row.getBoundingClientRect().height, 0);
        wrapper.style.maxHeight = `${height}px`;
      }
    });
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

    document.querySelectorAll('[data-edit-entity]').forEach((button) => button.addEventListener('click', () => {
      showSettingsEntityModal(button.dataset.editEntity, button.dataset.entityId);
    }));
    document.querySelectorAll('[data-delete-entity]').forEach((button) => button.addEventListener('click', () => {
      deleteSettingsEntity(button.dataset.deleteEntity, button.dataset.entityId);
    }));
    $('#add-item')?.addEventListener('click', () => showItemModal());
    document.querySelectorAll('[data-export-movements]').forEach((button) => button.addEventListener('click', showMovementExportModal));
    document.querySelectorAll('[data-history-movement]').forEach((button) => button.addEventListener('click', () => {
      const movement = state.movements.find((entry) => String(entry.id) === button.dataset.historyMovement);
      if (movement) showMovementHistoryDetail(movement);
    }));
    document.querySelectorAll('[data-history-order]').forEach((button) => button.addEventListener('click', () => {
      const order = state.orders.find((entry) => String(entry.id) === button.dataset.historyOrder);
      if (order) showOrderHistoryDetail(order);
    }));
    document.querySelectorAll('[data-history-requisition]').forEach((button) => button.addEventListener('click', () => {
      const request = state.requisitions.find((entry) => String(entry.id) === button.dataset.historyRequisition);
      if (request) showRequisitionHistoryDetail(request);
    }));
    document.querySelectorAll('[data-purchase-order-detail]').forEach((button) => button.addEventListener('click', () => {
      showPurchaseOrderDetail(button.dataset.purchaseOrderDetail);
    }));
    document.querySelectorAll('[data-reload-purchase-orders]').forEach((button) => button.addEventListener('click', () => {
      state.purchaseOrdersError = '';
      renderPage();
    }));
    $('#print-all-qr')?.addEventListener('click', () => printQrLabels(currentItems()));
    $('#print-all-warehouses-qr')?.addEventListener('click', () => printQrLabels(stockedItems()));
    bindToolEvents();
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
    $('#user-form')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      const submitButton = event.currentTarget.querySelector('button[type="submit"]');
      if (submitButton?.disabled) return;
      submitButton.disabled = true;
      try {
        const form = new FormData(event.currentTarget);
        await api('/api/users', { method: 'POST', body: JSON.stringify({ username: form.get('username'), password: form.get('password') }) });
        event.currentTarget.reset();
        await loadUsersList();
        showToast('Korisnik je kreiran.');
      } catch (error) { showToast(error.message, true); }
      finally { submitButton.disabled = false; }
    });
    $('#item-import-form')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      const form = event.currentTarget;
      const submitButton = form.querySelector('button[type="submit"]');
      if (submitButton.disabled) return;
      submitButton.disabled = true;
      try {
        const file = form.elements.file.files[0];
        if (!file) throw new Error('Izaberi CSV fajl za uvoz.');
        if (file.size > 750 * 1024) throw new Error('CSV fajl ne sme biti veći od 750 KB.');
        const rows = parseImportCsv(await file.text());
        const result = await api('/api/items/import', {
          method: 'POST',
          body: JSON.stringify({ rows })
        });
        form.reset();
        await refreshData();
        renderImportResults(result);
        showToast(`Uvezeno artikala: ${result.importedCount}.`);
      } catch (error) {
        showToast(error.message, true);
      } finally {
        if (submitButton.isConnected) submitButton.disabled = false;
      }
    });

      function bindToolEvents() {
        $('[data-reload-tools]')?.addEventListener('click', loadTools);
        document.querySelectorAll('[data-tool-check]').forEach((checkbox) => checkbox.addEventListener('change', () => {
          const quantity = $(`[data-tool-quantity="${checkbox.dataset.toolCheck}"]`);
          quantity.disabled = !checkbox.checked;
          if (checkbox.checked && !quantity.value) quantity.value = '1';
        }));
        document.querySelectorAll('[data-add-tool]').forEach((button) => button.addEventListener('click', () => showToolModal()));
        document.querySelectorAll('[data-add-tool-stock]').forEach((button) => button.addEventListener('click', () => showToolStockModal(button.dataset.addToolStock)));
        document.querySelectorAll('[data-edit-tool]').forEach((button) => button.addEventListener('click', () => showToolEditModal(button.dataset.editTool)));
        document.querySelectorAll('[data-delete-tool]').forEach((button) => button.addEventListener('click', () => deleteTool(button.dataset.deleteTool)));
        document.querySelectorAll('[data-transfer-defective]').forEach((button) => button.addEventListener('click', () => showToolTransferModal(button.dataset.transferDefective)));
        document.querySelectorAll('[data-resolve-tool]').forEach((button) => button.addEventListener('click', () => showToolResolutionModal(button)));
        $('#tool-issue-form')?.addEventListener('submit', submitToolIssue);
      }

      async function submitToolIssue(event) {
        event.preventDefault();
        const form = event.currentTarget;
        const selected = Array.from(form.querySelectorAll('[data-tool-check]:checked')).map((checkbox) => ({
          toolId: Number(checkbox.dataset.toolCheck),
          quantity: Number($(`[data-tool-quantity="${checkbox.dataset.toolCheck}"]`).value)
        }));
        if (!selected.length) {
          showToast('Izaberi bar jedan alat.', true);
          return;
        }
        const values = Object.fromEntries(new FormData(form));
        const button = form.querySelector('button[type="submit"]');
        button.disabled = true;
        try {
          await api('/api/tools/issues', {
            method: 'POST',
            body: JSON.stringify({
              recipient: values.recipient,
              location: values.location,
              job: values.job,
              workOrderNumber: values.workOrderNumber,
              items: selected
            })
          });
          form.reset();
          await loadTools();
          showToast('Zaduženje alata je sačuvano.');
        } catch (error) {
          showToast(error.message, true);
          button.disabled = false;
        }
      }

      function showToolModal() {
        $('#modal-root').innerHTML = `<div class="modal-backdrop" id="tool-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="tool-modal-title">
          <p class="eyebrow">EVIDENCIJA ALATA</p><h2 id="tool-modal-title">Dodaj alat</h2><p>Unesi šifru i početnu količinu u magacinu „Skladište alata“.</p>
          <form id="tool-form" class="form-grid">
            <label>Šifra<input name="sku" required maxlength="60" pattern="[A-Za-z0-9._/\\-]+" placeholder="npr. ALAT-0142"></label>
            <label>Početna količina<input name="quantity" type="number" min="0" step="1" value="0" required></label>
            <label class="field-full">Naziv alata<input name="name" required minlength="2" maxlength="120" placeholder="Naziv alata"></label>
            <div class="field-full form-actions"><button class="button button-secondary" id="cancel-tool" type="button">Otkaži</button><button class="button button-primary" type="submit">Sačuvaj alat</button></div>
          </form></section></div>`;
        bindToolModal('tool-form', 'cancel-tool', 'tool-backdrop', async (form) => {
          const data = Object.fromEntries(new FormData(form));
          await api('/api/tools', { method: 'POST', body: JSON.stringify(data) });
          $('#modal-root').innerHTML = '';
          await loadTools();
          showToast('Alat je dodat.');
        });
      }

      function showToolEditModal(toolId) {
        const tool = state.tools.find((entry) => String(entry.id) === String(toolId));
        if (!tool) return;
        $('#modal-root').innerHTML = `<div class="modal-backdrop" id="tool-edit-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="tool-edit-title">
          <p class="eyebrow">IZMENA ALATA</p><h2 id="tool-edit-title">Izmeni alat</h2>
          <form id="tool-edit-form" class="form-grid">
            <label>Šifra<input name="sku" required maxlength="60" pattern="[A-Za-z0-9._/\\-]+" value="${esc(tool.sku)}"></label>
            <label class="field-full">Naziv alata<input name="name" required minlength="2" maxlength="120" value="${esc(tool.name)}"></label>
            <div class="field-full form-actions"><button class="button button-secondary" id="cancel-tool-edit" type="button">Otkaži</button><button class="button button-primary" type="submit">Sačuvaj izmene</button></div>
          </form></section></div>`;
        bindToolModal('tool-edit-form', 'cancel-tool-edit', 'tool-edit-backdrop', async (form) => {
          const data = Object.fromEntries(new FormData(form));
          await api(`/api/tools/${encodeURIComponent(tool.id)}`, { method: 'PUT', body: JSON.stringify(data) });
          $('#modal-root').innerHTML = '';
          await loadTools();
          showToast('Podaci o alatu su izmenjeni.');
        });
      }

      async function deleteTool(toolId) {
        const tool = state.tools.find((entry) => String(entry.id) === String(toolId));
        if (!tool) return;
        if (!window.confirm(`Obrisati alat ${tool.sku} · ${tool.name}? Ostatak stanja će biti uklonjen iz aktivne evidencije, a istorija zaduženja ostaje sačuvana.`)) return;
        try {
          await api(`/api/tools/${encodeURIComponent(tool.id)}`, { method: 'DELETE' });
          await loadTools();
          showToast('Alat je obrisan iz aktivne evidencije.');
        } catch (error) {
          showToast(error.message, true);
        }
      }

      function showToolStockModal(toolId) {
        const tool = state.tools.find((entry) => String(entry.id) === String(toolId));
        if (!tool) return;
        $('#modal-root').innerHTML = `<div class="modal-backdrop" id="tool-stock-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="tool-stock-title">
          <p class="eyebrow">SKLADIŠTE ALATA</p><h2 id="tool-stock-title">Dopuni alat</h2><p>${esc(tool.sku)} · ${esc(tool.name)}</p>
          <form id="tool-stock-form" class="form-grid"><label class="field-full">Količina za prijem<input name="quantity" type="number" min="1" step="1" required></label>
            <div class="field-full form-actions"><button class="button button-secondary" id="cancel-tool-stock" type="button">Otkaži</button><button class="button button-primary" type="submit">Dopuni stanje</button></div></form></section></div>`;
        bindToolModal('tool-stock-form', 'cancel-tool-stock', 'tool-stock-backdrop', async (form) => {
          const data = Object.fromEntries(new FormData(form));
          await api(`/api/tools/${encodeURIComponent(tool.id)}/stock`, { method: 'POST', body: JSON.stringify(data) });
          $('#modal-root').innerHTML = '';
          await loadTools();
          showToast('Stanje alata je dopunjeno.');
        });
      }

      function showToolTransferModal(toolId) {
        const tool = state.tools.find((entry) => String(entry.id) === String(toolId));
        if (!tool || number(tool.available_stock) < 1) return;
        $('#modal-root').innerHTML = `<div class="modal-backdrop" id="tool-transfer-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="tool-transfer-title">
          <p class="eyebrow">PREMEŠTANJE ALATA</p><h2 id="tool-transfer-title">Evidentiraj neispravan alat</h2><p>${esc(tool.sku)} · ${esc(tool.name)} · dostupno: ${esc(tool.available_stock)}</p>
          <form id="tool-transfer-form" class="form-grid"><label class="field-full">Količina za premeštanje<input name="quantity" type="number" min="1" max="${esc(tool.available_stock)}" step="1" value="1" required></label>
            <div class="field-full form-actions"><button class="button button-secondary" id="cancel-tool-transfer" type="button">Otkaži</button><button class="button button-primary" type="submit">Prebaci u neispravan alat</button></div></form></section></div>`;
        bindToolModal('tool-transfer-form', 'cancel-tool-transfer', 'tool-transfer-backdrop', async (form) => {
          const data = Object.fromEntries(new FormData(form));
          await api(`/api/tools/${encodeURIComponent(tool.id)}/defective`, { method: 'POST', body: JSON.stringify(data) });
          $('#modal-root').innerHTML = '';
          await loadTools();
          showToast('Alat je prebačen u „Neispravan alat“.');
        });
      }

      function bindToolModal(formId, cancelId, backdropId, onSubmit) {
        $(`#${cancelId}`).addEventListener('click', () => { $('#modal-root').innerHTML = ''; });
        $(`#${backdropId}`).addEventListener('click', (event) => {
          if (event.target.id === backdropId) $('#modal-root').innerHTML = '';
        });
        $(`#${formId}`).addEventListener('submit', async (event) => {
          event.preventDefault();
          const form = event.currentTarget;
          const button = form.querySelector('button[type="submit"]');
          button.disabled = true;
          try {
            await onSubmit(form);
          } catch (error) {
            showToast(error.message, true);
            button.disabled = false;
          }
        });
      }

      function showToolResolutionModal(button) {
        const issueId = button.dataset.resolveTool;
        const toolId = button.dataset.toolId;
        const action = button.dataset.toolAction;
        const outstanding = Number(button.dataset.outstanding);
        const isDefective = action === 'DEFECTIVE';
        $('#modal-root').innerHTML = `<div class="modal-backdrop" id="tool-resolution-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="tool-resolution-title">
          <p class="eyebrow">${isDefective ? 'PREMEŠTANJE' : 'RAZDUŽENJE'}</p><h2 id="tool-resolution-title">${isDefective ? 'Prebaci neispravan alat' : 'Vrati alat u skladište'}</h2>
          <p>${isDefective ? 'Izabrana količina biće prebačena u magacin „Neispravan alat“.' : 'Izabrana količina biće vraćena u magacin „Skladište alata“.'}</p>
          <form id="tool-resolution-form" class="form-grid"><label class="field-full">Količina (preostalo: ${outstanding})<input name="quantity" type="number" min="1" max="${outstanding}" step="1" value="${outstanding}" required></label>
            <div class="field-full form-actions"><button class="button button-secondary" id="cancel-tool-resolution" type="button">Otkaži</button><button class="button button-primary" type="submit">Potvrdi</button></div></form></section></div>`;
        bindToolModal('tool-resolution-form', 'cancel-tool-resolution', 'tool-resolution-backdrop', async (form) => {
          const data = Object.fromEntries(new FormData(form));
          await api(`/api/tools/issues/${encodeURIComponent(issueId)}/resolve`, {
            method: 'POST',
            body: JSON.stringify({ toolId, quantity: data.quantity, action })
          });
          $('#modal-root').innerHTML = '';
          await loadTools();
          showToast(isDefective ? 'Alat je prebačen u „Neispravan alat“.' : 'Alat je vraćen u skladište.');
        });
      }
    if (state.role === 'admin') loadUsersList();
    $('#receipt-form')?.addEventListener('submit', submitReceipt);
    $('#create-purchase-order')?.addEventListener('click', createPurchaseOrder);
    $('#receipt-search')?.addEventListener('input', (event) => {
      state.receiptSearch = event.target.value;
      $('#receipt-item').value = '';
      $('#receipt-selected-item').innerHTML = '';
      updateReceiptSearchResults();
    });
    bindReceiptSearchActions();
    $('#add-to-requisition')?.addEventListener('click', addScannedItem);
    $('#scan-code')?.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') { event.preventDefault(); addScannedItem(); }
    });
    $('#requisition-search')?.addEventListener('input', (event) => {
      state.requisitionSearch = event.target.value;
      updateRequisitionSearchResults();
    });
    $('#scan-camera')?.addEventListener('click', startLiveCamera);
    $('#work-order-number')?.addEventListener('input', (event) => {
      state.workOrderNumber = event.target.value;
    });
    $('#submit-requisition')?.addEventListener('click', submitRequisition);
    document.querySelectorAll('[data-add-requisition-item]').forEach((button) => button.addEventListener('click', () => {
      const item = state.items.find((entry) => String(entry.id) === button.dataset.addRequisitionItem);
      if (!item) return;
      if (!addItemToRequisition(item)) return;
      renderPage();
    }));
    document.querySelectorAll('[data-ready-requisition]').forEach((button) => button.addEventListener('click', () => {
      updateRequisitionStatus(button.dataset.readyRequisition, 'ready');
    }));
    document.querySelectorAll('[data-handover-requisition]').forEach((button) => button.addEventListener('click', () => {
      updateRequisitionStatus(button.dataset.handoverRequisition, 'handover');
    }));
    document.querySelectorAll('[data-cancel-requisition]').forEach((button) => button.addEventListener('click', () => {
      cancelRequisition(button.dataset.cancelRequisition);
    }));
    document.querySelectorAll('[data-cancel-requisition-line]').forEach((button) => button.addEventListener('click', () => {
      cancelRequisition(button.dataset.cancelRequisitionLine, button.dataset.cancelLineItem);
    }));
    document.querySelectorAll('[data-reload-requisitions]').forEach((button) => button.addEventListener('click', () => {
      state.requisitionsLoaded = false;
      if (state.page === 'istorija') {
        state.requisitionsError = '';
        renderPage();
        loadActivity();
      } else {
        loadRequisitions(true);
      }
    }));
    document.querySelectorAll('[data-remove-line]').forEach((button) => button.addEventListener('click', () => {
      state.basket = state.basket.filter((line) => String(line.id) !== button.dataset.removeLine);
      renderPage();
    }));
    document.querySelectorAll('[data-basket-quantity]').forEach((input) => input.addEventListener('change', () => {
      const line = state.basket.find((item) => String(item.id) === input.dataset.basketQuantity);
      if (!line) return;
      const quantity = Number(input.value);
      if (!isValidQuantity(quantity, line.unit)) {
        showToast(line.unit === 'kom' ? 'Količina za artikal meren komadima mora biti ceo broj.' : 'Količina mora biti najmanje 0.1 i imati najviše jednu decimalu.', true);
        input.value = String(line.quantity);
        return;
      }
      line.quantity = roundQuantity(quantity);
      renderPage();
    }));
  }

  function bindInventoryActions() {
    document.querySelectorAll('[data-print-qr]').forEach((button) => button.addEventListener('click', () => {
      const item = state.items.find((entry) => String(entry.id) === button.dataset.printQr);
      if (item) printQrLabels([item]);
    }));
    document.querySelectorAll('[data-edit-item]').forEach((button) => button.addEventListener('click', () => {
      if (state.role !== 'admin') return;
      const item = state.items.find((entry) => String(entry.id) === button.dataset.editItem);
      if (item) showItemModal(item);
    }));
    document.querySelectorAll('[data-delete-item]').forEach((button) => button.addEventListener('click', async () => {
      if (state.role !== 'admin') return;
      const item = state.items.find((entry) => String(entry.id) === button.dataset.deleteItem);
      if (!item || number(item.stock) > 0) return;
      if (!window.confirm(`Ukloniti artikal ${item.sku} iz stanja zaliha? Istorija prometa će ostati sačuvana.`)) return;
      try {
        const result = await api(`/api/items/${encodeURIComponent(item.id)}`, { method: 'DELETE' });
        await refreshData();
        showToast(result.archived ? 'Artikal je arhiviran iz stanja zaliha; istorija je sačuvana.' : 'Artikal je obrisan.');
      } catch (error) { showToast(error.message, true); }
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

  function showSettingsEntityModal(type, entityId) {
    const collection = type === 'warehouse' ? 'warehouses' : 'categories';
    const entity = state[collection].find((entry) => String(entry.id) === String(entityId));
    if (!entity) return;
    const label = type === 'warehouse' ? 'magacina' : 'vrste artikla';
    const heading = type === 'warehouse' ? 'Naziv magacina' : 'Naziv vrste artikla';
    $('#modal-root').innerHTML = `<div class="modal-backdrop" id="settings-entity-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="settings-entity-title">
      <p class="eyebrow">IZMENA PODEŠAVANJA</p><h2 id="settings-entity-title">Izmeni ${label}</h2>
      <form id="settings-entity-form" class="form-grid"><label class="field-full">${heading}<input name="name" required minlength="2" maxlength="80" value="${esc(entity.name)}"></label><div class="field-full form-actions"><button class="button button-secondary" id="cancel-settings-entity" type="button">Otkaži</button><button class="button button-primary" type="submit">Sačuvaj</button></div></form>
    </section></div>`;
    const closeModal = () => { $('#modal-root').innerHTML = ''; };
    $('#cancel-settings-entity').addEventListener('click', closeModal);
    $('#settings-entity-backdrop').addEventListener('click', (event) => {
      if (event.target.id === 'settings-entity-backdrop') closeModal();
    });
    $('#settings-entity-form').addEventListener('submit', async (event) => {
      event.preventDefault();
      const form = event.currentTarget;
      const button = form.querySelector('button[type="submit"]');
      button.disabled = true;
      try {
        const name = new FormData(form).get('name');
        await api(`/api/${collection}/${encodeURIComponent(entity.id)}`, {
          method: 'PUT',
          body: JSON.stringify({ name })
        });
        closeModal();
        await refreshData();
        showToast(type === 'warehouse' ? 'Magacin je izmenjen.' : 'Vrsta artikla je izmenjena.');
      } catch (error) {
        showToast(error.message, true);
        button.disabled = false;
      }
    });
  }

  async function deleteSettingsEntity(type, entityId) {
    const collection = type === 'warehouse' ? 'warehouses' : 'categories';
    const entity = state[collection].find((entry) => String(entry.id) === String(entityId));
    if (!entity) return;
    if (number(entity.stock) !== 0 || (type === 'warehouse' && number(entity.history_count) > 0)) {
      showToast(type === 'warehouse'
        ? 'Magacin može da se obriše samo kada je stanje nula i nema sačuvanih naloga ili prometa.'
        : 'Vrsta artikla može da se obriše samo kada je stanje nula.', true);
      return;
    }
    const label = type === 'warehouse' ? 'magacin' : 'vrstu artikla';
    const confirmation = type === 'warehouse'
      ? `Obrisati magacin „${entity.name}“? Artikli bez zaliha biće uklonjeni.`
      : `Obrisati vrstu artikla „${entity.name}“? Artikli bez zaliha ostaće bez vrste.`;
    if (!window.confirm(confirmation)) return;
    try {
      await api(`/api/${collection}/${encodeURIComponent(entity.id)}`, { method: 'DELETE' });
      await refreshData();
      showToast(type === 'warehouse' ? 'Magacin je obrisan.' : 'Vrsta artikla je obrisana.');
    } catch (error) { showToast(error.message, true); }
  }

  function showItemModal(item = null) {
    const editing = item !== null;
    const categories = state.categories.map((category) => `<option value="${esc(category.id)}">${esc(category.name)}</option>`).join('');
    const selectedWarehouseId = editing ? String(item.warehouse_id) : state.warehouseId;
    const warehouseName = state.inventoryAllWarehouses
      ? editing ? warehouseNameOf(item) : 'Izaberi magacin'
      : currentWarehouse()?.name || 'Nije izabran';
    const warehouseOptions = state.inventoryAllWarehouses
      ? `<label class="field-full">Magacin<select name="warehouseId" required>${!editing ? '<option value="" selected disabled>Odaberi magacin…</option>' : ''}${state.warehouses.map((warehouse) => `<option value="${esc(warehouse.id)}" ${String(warehouse.id) === selectedWarehouseId ? 'selected' : ''}>${esc(warehouse.name)}</option>`).join('')}</select></label>`
      : '';
    $('#modal-root').innerHTML = `<div class="modal-backdrop" id="item-backdrop"><section class="modal-card" role="dialog" aria-modal="true" aria-labelledby="item-modal-title">
      <p class="eyebrow">${editing ? 'IZMENA ARTIKLA' : 'NOVI ARTIKAL'} · ${esc(warehouseName)}</p><h2 id="item-modal-title">${editing ? 'Izmeni artikal' : 'Dodaj u evidenciju'}</h2><p>QR sadržaj je šifra artikla. Lokacija se unosi redom: red, polica, nivo police.</p>
      <form id="new-item-form" class="form-grid">
        ${warehouseOptions}
        <label>Šifra / QR vrednost<input name="sku" required maxlength="60" pattern="[A-Za-z0-9._/\-]+" placeholder="npr. ALAT-0142" value="${esc(item?.sku || '')}"></label>
        <label>Vrsta artikla<select name="categoryId"><option value="">Bez vrste</option>${categories}</select></label>
        <label class="field-full">Opis<input name="description" required minlength="2" maxlength="240" placeholder="Naziv i opis artikla" value="${esc(item?.description || '')}"></label>
        <label>Merna jedinica<select name="unit">${[['kom', 'kom (komada)'], ['m', 'm (metara)'], ['kg', 'kg (kilograma)'], ['g', 'g (grama)'], ['l', 'l (litara)']].map(([value, label]) => `<option value="${value}" ${value === (item?.unit || 'kom') ? 'selected' : ''}>${label}</option>`).join('')}</select></label>
        <label>Minimalna količina<input name="minimumStock" type="number" min="0" step="${(item?.unit || 'kom') === 'kom' ? '1' : '0.1'}" inputmode="${(item?.unit || 'kom') === 'kom' ? 'numeric' : 'decimal'}" value="${esc(item?.minimum_stock ?? 0)}" required></label>
        <label>Red<input name="row" maxlength="60" placeholder="npr. A" value="${esc(item?.row_code || '')}"></label>
        <label>Polica<input name="shelf" maxlength="60" placeholder="npr. 03" value="${esc(item?.shelf_code || '')}"></label>
        <label>Nivo police<input name="level" maxlength="60" placeholder="npr. 2" value="${esc(item?.level_code || '')}"></label>
        <div class="field-full form-actions"><button class="button button-secondary" id="cancel-item" type="button">Otkaži</button><button class="button button-primary" type="submit">${editing ? 'Sačuvaj izmene' : 'Sačuvaj artikal'}</button></div>
      </form></section></div>`;
    const categorySelect = $('#new-item-form select[name="categoryId"]');
    if (item?.category_id) categorySelect.value = String(item.category_id);
    const unitSelect = $('#new-item-form select[name="unit"]');
    const minimumStockInput = $('#new-item-form [name="minimumStock"]');
    unitSelect.addEventListener('change', () => {
      const isCount = unitSelect.value === 'kom';
      minimumStockInput.step = isCount ? '1' : '0.1';
      minimumStockInput.inputMode = isCount ? 'numeric' : 'decimal';
    });
    $('#cancel-item').addEventListener('click', () => { $('#modal-root').innerHTML = ''; });
    $('#item-backdrop').addEventListener('click', (event) => {
      if (event.target.id === 'item-backdrop') $('#modal-root').innerHTML = '';
    });
    $('#new-item-form').addEventListener('submit', async (event) => {
      event.preventDefault();
      const formData = Object.fromEntries(new FormData(event.currentTarget));
      if (!formData.warehouseId) formData.warehouseId = selectedWarehouseId;
      try {
        const saved = await api(editing ? `/api/items/${encodeURIComponent(item.id)}` : '/api/items', {
          method: editing ? 'PUT' : 'POST',
          body: JSON.stringify(formData)
        });
        await refreshData();
        const savedItem = state.items.find((entry) => String(entry.id) === String(saved.id));
        if (savedItem?.unit !== formData.unit) {
          throw new Error('Merna jedinica nije sačuvana. Zaustavi i ponovo pokreni server kroz Start-Magacin.ps1, pa pokušaj ponovo.');
        }
        if (number(savedItem?.minimum_stock) !== number(formData.minimumStock)) {
          throw new Error('Minimalna količina nije sačuvana. Zaustavi i ponovo pokreni server kroz Start-Magacin.ps1, pa pokušaj ponovo.');
        }
        $('#modal-root').innerHTML = '';
        state.search = '';
        state.page = 'artikli';
        renderPage();
        showToast(editing ? 'Izmene artikla su sačuvane.' : 'Artikal je dodat. QR kod koristi unetu šifru.');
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
      const allWarehouses = (state.page === 'istorija' && state.historyAllWarehouses)
        || (state.page === 'podesavanja' && state.settingsAllWarehouses);
      const warehouseId = allWarehouses ? '__all__' : state.warehouseId;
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
      await loadPurchaseOrders(true);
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
    if (!addItemToRequisition(item)) return false;
    renderPage();
    $('#issue-result').innerHTML = `<div class="result-card"><strong>${esc(item.sku)} · ${esc(item.description)}</strong><small>Dodato u trebovanje iz magacina „${esc(warehouseNameOf(item))}“ · stanje: ${esc(item.stock)} ${esc(item.unit || 'kom')}</small></div>`;
    $('#scan-code')?.focus();
    return true;
  }

  function addItemToRequisition(item) {
    if (number(item.stock) <= 0) {
      showToast(`Artikal ${item.sku} nije na stanju i ne može se dodati u trebovanje.`, true);
      return false;
    }
    const quantity = 1;
    const existing = state.basket.find((line) => String(line.id) === String(item.id));
    if (existing) existing.quantity += quantity;
    else state.basket.push({ ...item, quantity });
    return true;
  }

  function handleDecodedQr(value) {
    const input = $('#scan-code');
    if (!input) {
      showToast('QR kod je očitan. Ponovo otvori trebovanje da dodaš artikal.', true);
      return;
    }

    input.value = value;
    const itemExists = Boolean(findScannedItem(value));
    const added = addScannedItem();
    if (added) showToast('QR kod je prepoznat i artikal je dodat u trebovanje.');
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

  async function submitRequisition() {
    if (!state.basket.length) return;
    const workOrderNumber = $('#work-order-number').value.trim();
    if (!workOrderNumber) {
      showToast('Unesi broj radnog naloga.', true);
      $('#work-order-number').focus();
      return;
    }
    const button = $('#submit-requisition');
    button.disabled = true;
    try {
      const result = await api('/api/requisitions', {
        method: 'POST',
        body: JSON.stringify({
          workOrderNumber,
          items: state.basket.map((line) => ({ itemId: line.id, quantity: line.quantity }))
        })
      });
      state.basket = [];
      state.workOrderNumber = '';
      await loadRequisitions(true);
      showToast(`Trebovanje #${result.id} je poslato magacioneru.`);
    } catch (error) {
      showToast(error.message, true);
    } finally {
      if (button.isConnected) button.disabled = false;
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
