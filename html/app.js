// vanta-houses page: list menus, the purchase contract, the door camera label and the decorating panel.
// Everything shown here only asks the client script; the server checks every action.
(() => {
    const $ = (s) => document.querySelector(s);
    const esc = (t) => String(t ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const IN_GAME = typeof window.GetParentResourceName === 'function';
    const post = (event, data) =>
        IN_GAME
            ? fetch(`https://${GetParentResourceName()}/${event}`, { method: 'POST', body: JSON.stringify(data || {}) }).catch(() => {})
            : console.log('[preview]', event, data);
    const money = (n) => '$' + Math.round(Number(n) || 0).toLocaleString('en-US');
    const shown = (id) => !$(id).classList.contains('is-hidden');

    // ── list menu ──
    function menu(d) {
        const el = $('#menu');
        el.classList.toggle('is-hidden', !d.show);
        if (!d.show) return;
        const items = d.items || [];
        el.innerHTML = `
            <div class="v-panel hs-card">
                <header class="hs-head"><h3>${esc(d.title)}</h3><button type="button" class="hs-x" data-close title="Close">${icon('x')}</button></header>
                <div class="hs-list">
                    ${items.map((item, i) => `
                        <button type="button" class="hs-item" data-index="${i + 1}">
                            <strong>${esc(item.label)}</strong>${item.sub ? `<small>${esc(item.sub)}</small>` : ''}
                        </button>`).join('') || '<p class="hs-empty">Nothing here</p>'}
                </div>
            </div>`;
    }
    $('#menu').addEventListener('click', (e) => {
        if (e.target.closest('[data-close]')) return post('menuClose');
        const item = e.target.closest('[data-index]');
        if (item) post('menuSelect', { index: Number(item.dataset.index) });
    });

    // ── contract ──
    function contract(d) {
        const el = $('#contract');
        el.classList.toggle('is-hidden', !d.show);
        if (!d.show) return;
        const row = (label, value, total) => `<div class="hs-row${total ? ' is-total' : ''}"><span>${esc(label)}</span><strong>${money(value)}</strong></div>`;
        el.innerHTML = `
            <div class="v-panel">
                <div class="v-eyebrow">Property purchase contract</div>
                <h2>${esc(d.street)}</h2>
                <p class="v-muted">Buyer: ${esc(d.firstname)} ${esc(d.lastname)}</p>
                <div class="hs-rows">
                    ${row('House price', d.houseprice)}
                    ${row('Agency fees', d.brokerfee)}
                    ${row('Bank fees', d.bankfee)}
                    ${row('Government tax', d.taxes)}
                    ${row('Total (paid from your bank)', d.totalprice, true)}
                </div>
                <div class="hs-actions">
                    <button type="button" class="v-btn" data-act="exit">Cancel</button>
                    <button type="button" class="v-btn v-btn--primary" data-act="buy">${icon('home')}Buy house</button>
                </div>
            </div>`;
    }
    $('#contract').addEventListener('click', (e) => {
        const b = e.target.closest('[data-act]');
        if (b) post(b.dataset.act);
    });

    // ── door camera ──
    function frontcam(d) {
        const el = $('#cam');
        el.classList.toggle('is-hidden', !d.show);
        if (d.show) el.innerHTML = `${esc(d.label)}<br>#FRONTDOOR<small>● CONNECTED · Backspace to exit</small>`;
    }

    // ── decorating ──
    let categories = [], placed = [], tab = 'shop', cat = null;
    function renderDecor() {
        const list = tab === 'shop'
            ? (() => {
                const c = categories.find((x) => x.key === cat) || categories[0];
                if (!c) return '<p class="hs-empty">Nothing for sale</p>';
                return (c.items || []).map((it, i) => `
                    <button type="button" class="hs-item" data-pick="${i + 1}" data-cat="${esc(c.key)}">
                        <strong>${esc(it.label)}</strong><small class="hs-price">${money(it.price)}</small>
                    </button>`).join('');
            })()
            : placed.map((p) => `
                <div class="hs-placed">
                    <button type="button" class="hs-item" data-edit="${Number(p.id)}"><strong>${esc(p.label)}</strong><small>Move</small></button>
                    <button type="button" class="hs-x" data-remove="${Number(p.id)}" title="Remove">${icon('trash')}</button>
                </div>`).join('') || '<p class="hs-empty">Nothing placed yet</p>';
        $('#decor').innerHTML = `
            <div class="v-panel">
                <header class="hs-head"><h3>Decorate</h3><button type="button" class="hs-x" data-close title="Close">${icon('x')}</button></header>
                <div class="v-segmented hs-tabs">
                    <button type="button" data-tab="shop" aria-pressed="${tab === 'shop'}">Shop</button>
                    <button type="button" data-tab="placed" aria-pressed="${tab === 'placed'}">Placed (${placed.length})</button>
                </div>
                ${tab === 'shop' ? `<div class="hs-cats">${categories.map((c) => `<button type="button" data-cat-pick="${esc(c.key)}" aria-pressed="${c.key === (cat || categories[0]?.key)}">${esc(c.label)}</button>`).join('')}</div>` : ''}
                <div class="hs-list">${list}</div>
                <p class="hs-hint">Pick an object, then place it in the room. F5 switches between this menu and placing.</p>
            </div>`;
    }
    function decor(d) {
        $('#decor').classList.toggle('is-hidden', !d.show);
        if (!d.show) { $('#confirm').classList.add('is-hidden'); return; }
        categories = d.categories || [];
        cat = cat || categories[0]?.key;
        renderDecor();
    }
    function decorPlaced(d) {
        placed = d.items || [];
        if (shown('#decor')) renderDecor();
    }
    function decorBuy(d) {
        const el = $('#confirm');
        el.classList.remove('is-hidden');
        el.innerHTML = `<div class="v-panel"><p>Buy ${esc(d.label)} for ${money(d.price)}?</p>
            <div class="hs-actions"><button type="button" class="v-btn" data-yes="0">No</button><button type="button" class="v-btn v-btn--primary" data-yes="1">Buy</button></div></div>`;
    }
    $('#decor').addEventListener('click', (e) => {
        const t = e.target;
        if (t.closest('[data-close]')) return post('decorClose');
        const tb = t.closest('[data-tab]');
        if (tb) { tab = tb.dataset.tab; return renderDecor(); }
        const cp = t.closest('[data-cat-pick]');
        if (cp) { cat = cp.dataset.catPick; return renderDecor(); }
        const pick = t.closest('[data-pick]');
        if (pick) return post('decorPick', { category: pick.dataset.cat, index: Number(pick.dataset.pick) });
        const edit = t.closest('[data-edit]');
        if (edit) return post('decorEdit', { id: Number(edit.dataset.edit) });
        const rm = t.closest('[data-remove]');
        if (rm) return post('decorRemove', { id: Number(rm.dataset.remove) });
    });
    $('#confirm').addEventListener('click', (e) => {
        const b = e.target.closest('[data-yes]');
        if (!b) return;
        $('#confirm').classList.add('is-hidden');
        post('decorConfirm', { yes: b.dataset.yes === '1' });
    });

    window.addEventListener('keydown', (e) => {
        if (e.key !== 'Escape') return;
        if (shown('#menu')) post('menuClose');
        else if (shown('#contract')) post('exit');
        else if (shown('#confirm')) { $('#confirm').classList.add('is-hidden'); post('decorConfirm', { yes: false }); }
        else if (shown('#decor')) post('decorClose');
    });

    const handlers = { menu, contract, frontcam, decor, decorPlaced, decorBuy };
    window.addEventListener('message', (e) => {
        const d = e.data || {};
        if (handlers[d.action]) handlers[d.action](d.data || {});
    });

    // Accent colour from vanta-core
    if (IN_GAME) {
        fetch(`https://${GetParentResourceName()}/vantaAccent`, { method: 'POST', body: '{}' })
            .then((r) => r.json())
            .then((d) => { if (d && /^#[0-9a-f]{3,8}$/i.test(d.accent || '')) document.documentElement.style.setProperty('--v-accent', d.accent); })
            .catch(() => {});
    }

    // Outside the game: sample screens (?menu, ?contract, ?decor, ?cam)
    if (!IN_GAME) {
        document.body.style.background = 'linear-gradient(180deg, #4b5563, #1f2937)';
        const q = location.search.slice(1) || 'contract';
        if (q === 'menu') menu({ show: true, title: 'Grove Street 1', items: [{ label: 'Enter Your House' }, { label: 'Lock / Unlock', sub: 'Locked' }, { label: 'Give House Key' }] });
        if (q === 'contract') contract({ show: true, firstname: 'Jordan', lastname: 'Vale', street: 'Grove Street 1', houseprice: 250000, brokerfee: 12500, bankfee: 25000, taxes: 15000, totalprice: 302500 });
        if (q === 'cam') frontcam({ show: true, label: 'Grove Street 1' });
        if (q === 'decor') {
            decor({ show: true, categories: [{ key: 'sofas', label: 'Sofas', items: [{ label: 'Old couch', price: 300 }, { label: 'Corner sofa <b>', price: 3700 }] }, { key: 'beds', label: 'Beds', items: [{ label: 'Double bed', price: 1200 }] }] });
            decorPlaced({ items: [{ id: 1, label: 'Old couch' }, { id: 2, label: 'Lamp' }] });
            decorBuy({ label: 'Old couch', price: 300 });
        }
    }
})();
