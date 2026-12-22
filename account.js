(async function () {
  'use strict';
  const { $, $$, esc, fmt, fmtDate, STATUS, card } = A;
  A.layout('account');
  const acct = $('#acct');
  if (A.needConfig(acct)) return;
  const sb = A.sb;

  const msgBox = (el, text, type) => { el.innerHTML = text ? `<div class="msg ${type || 'err'}">${esc(text)}</div>` : ''; };

  // ---------- دخول / تسجيل ----------
  function viewAuth(initialMsg) {
    acct.innerHTML = `<div class="auth-box">
      <div class="tabs"><button class="tab on" data-t="login">تسجيل الدخول</button><button class="tab" data-t="register">حساب جديد</button></div>
      <div id="auth-msg">${initialMsg ? `<div class="msg info">${esc(initialMsg)}</div>` : ''}</div>
      <form id="login-form">
        <div class="field"><label class="lbl" for="l-email">البريد الإلكتروني</label><input id="l-email" class="input" type="email" autocomplete="email" dir="ltr" required></div>
        <div class="field"><label class="lbl" for="l-pass">كلمة المرور</label><input id="l-pass" class="input" type="password" autocomplete="current-password" dir="ltr" required></div>
        <button class="btn btn-block" type="submit">دخول</button>
        <p class="center" style="margin:12px 0 0"><a href="#" id="forgot" class="gold" style="font-size:14px">نسيت كلمة المرور؟</a></p>
      </form>
      <form id="reg-form" class="hidden">
        <div class="grid2">
          <div class="field"><label class="lbl" for="r-first">الاسم</label><input id="r-first" class="input" required maxlength="80"></div>
          <div class="field"><label class="lbl" for="r-last">اللقب</label><input id="r-last" class="input" required maxlength="80"></div>
        </div>
        <div class="field"><label class="lbl" for="r-phone">رقم الهاتف</label><input id="r-phone" class="input" type="tel" dir="ltr" maxlength="30"></div>
        <div class="field"><label class="lbl" for="r-address">العنوان</label><input id="r-address" class="input" maxlength="400"></div>
        <div class="grid2">
          <div class="field"><label class="lbl" for="r-bdate">تاريخ الازدياد</label><input id="r-bdate" class="input" type="date" dir="ltr" min="1920-01-01" max="${new Date().toISOString().slice(0, 10)}"></div>
          <div class="field"><label class="lbl" for="r-bplace">مكان الازدياد</label><input id="r-bplace" class="input" maxlength="120"></div>
        </div>
        <div class="field"><label class="lbl" for="r-email">البريد الإلكتروني</label><input id="r-email" class="input" type="email" dir="ltr" required></div>
        <div class="field"><label class="lbl" for="r-pass">كلمة المرور (6 أحرف على الأقل)</label><input id="r-pass" class="input" type="password" minlength="6" dir="ltr" required></div>
        <button class="btn btn-block" type="submit">إنشاء الحساب</button>
      </form>
      <p class="muted center" style="font-size:13px;margin:16px 0 0">التسجيل اختياري — يمكنك الشراء بدون حساب.</p></div>`;

    const m = $('#auth-msg');
    $$('.tab', acct).forEach((t) => t.addEventListener('click', () => {
      $$('.tab', acct).forEach((x) => x.classList.toggle('on', x === t));
      $('#login-form').classList.toggle('hidden', t.dataset.t !== 'login');
      $('#reg-form').classList.toggle('hidden', t.dataset.t !== 'register');
      m.innerHTML = '';
    }));

    $('#login-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const { error } = await sb.auth.signInWithPassword({ email: $('#l-email').value.trim(), password: $('#l-pass').value });
      if (error) return msgBox(m, error.message.includes('Invalid login') ? 'البريد أو كلمة المرور غير صحيحة.' : error.message);
      render();
    });
    $('#forgot').addEventListener('click', async (e) => {
      e.preventDefault();
      const email = $('#l-email').value.trim();
      if (!email) return msgBox(m, 'اكتب بريدك الإلكتروني أولاً ثم اضغط «نسيت كلمة المرور».');
      const { error } = await sb.auth.resetPasswordForEmail(email, { redirectTo: location.origin + location.pathname });
      msgBox(m, error ? error.message : 'أرسلنا رابط استعادة كلمة المرور إلى بريدك.', error ? 'err' : 'ok');
    });
    $('#reg-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const { data, error } = await sb.auth.signUp({
        email: $('#r-email').value.trim(), password: $('#r-pass').value,
        options: {
          emailRedirectTo: location.origin + location.pathname,
          data: {
            first_name: $('#r-first').value.trim(), last_name: $('#r-last').value.trim(),
            phone: $('#r-phone').value.trim(), address: $('#r-address').value.trim(),
            birth_date: $('#r-bdate').value || '', birth_place: $('#r-bplace').value.trim()
          }
        }
      });
      if (error) return msgBox(m, error.message);
      if (data.session) return render();
      msgBox(m, 'تم إنشاء الحساب. تحقق من بريدك الإلكتروني لتفعيله ثم سجّل الدخول.', 'ok');
    });
  }

  function viewRecovery() {
    acct.innerHTML = `<div class="auth-box"><h3>كلمة مرور جديدة</h3><div id="rec-msg"></div>
      <form id="rec-form"><div class="field"><input id="rec-pass" class="input" type="password" minlength="6" dir="ltr" placeholder="كلمة المرور الجديدة" required></div>
      <button class="btn btn-block" type="submit">حفظ</button></form></div>`;
    $('#rec-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const { error } = await sb.auth.updateUser({ password: $('#rec-pass').value });
      if (error) return msgBox($('#rec-msg'), error.message);
      render();
    });
  }

  // ---------- لوحة العميل ----------
  async function viewDashboard(user) {
    const [{ data: prof }, admin] = await Promise.all([
      sb.from('profiles').select('*').eq('id', user.id).maybeSingle(), A.isAdmin()
    ]);
    const p = prof || { first_name: '', last_name: '', phone: '', address: '', birth_date: null, birth_place: '' };
    let loyalty = null;
    try { const lr = await sb.rpc('my_loyalty'); if (!lr.error) loyalty = lr.data; } catch (e) { /* نظام الولاء غير مفعّل بعد */ }
    acct.innerHTML = `<div class="page-head" style="display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap;align-items:center">
        <div><h1>مرحباً ${esc(p.first_name || '')}</h1><div class="muted" dir="ltr" style="text-align:start">${esc(user.email)}</div></div>
        <div style="display:flex;gap:8px">${admin ? '<a class="btn btn-sm" href="admin.html">لوحة التحكم</a>' : ''}<button class="btn btn-ghost btn-sm" id="logout">خروج</button></div>
      </div>
      <div id="reward-note"></div>
      <div class="tabs">${loyalty ? '<button class="tab on" data-v="loyalty">بطاقة الولاء</button>' : ''}<button class="tab${loyalty ? '' : ' on'}" data-v="profile">بياناتي</button><button class="tab" data-v="favs">المفضلة</button><button class="tab" data-v="orders">طلباتي</button></div>
      <div id="tab-body" style="padding-bottom:40px"></div>`;
    $('#logout').addEventListener('click', async () => { await sb.auth.signOut(); location.reload(); });
    const body = $('#tab-body');

    const MODE = { free: 'عطر مجاني', discount: 'خصم على عطر' };
    const RSTATUS = { pending: 'قيد التجهيز', available: 'متاحة', used: 'مستعملة' };

    // إشعار عند اكتمال البطاقة: شريط دائم ما دامت هناك مكافأة غير مستعملة + تنبيه مرة واحدة لكل مكافأة
    function rewardNotice(L) {
      const open = (L.rewards || []).filter((r) => r.status === 'available');
      $('#reward-note').innerHTML = open.length
        ? `<div class="reward-banner"><div><b>🎉 مبروك! اكتملت بطاقة الولاء</b><div class="muted">لديك ${open.length > 1 ? open.length + ' مكافآت' : 'مكافأة'} بقيمة ${open.map((r) => esc(fmt(r.value))).join(' و ')} — أحضر حسابك إلى المحل لاستعمالها.</div></div>
           ${loyalty ? '<button class="btn btn-sm" id="go-loyalty" type="button">عرض البطاقة</button>' : ''}</div>` : '';
      const go = $('#go-loyalty');
      if (go) go.addEventListener('click', () => { const t = $('.tab[data-v=loyalty]', acct); if (t) t.click(); });
      open.forEach((r) => {
        const k = 'ach_reward_seen_' + r.id;
        try { if (!localStorage.getItem(k)) { localStorage.setItem(k, '1'); A.toast('🎉 اكتملت بطاقة الولاء! مكافأتك ' + fmt(r.value)); } } catch (e) { /* تجاهل */ }
      });
    }
    if (loyalty) rewardNotice(loyalty);

    const views = {
      async loyalty() {
        body.innerHTML = '<div class="loader"></div>';
        const { data: L, error } = await sb.rpc('my_loyalty');
        if (error) return A.showError(body, error);
        loyalty = L; rewardNotice(L);
        const n = L.slots, f = Math.min(L.filled, n);
        const slots = Array.from({ length: n }, (_, i) => `<div class="slot${i < f ? ' on' : ''}">${i < f ? '✓' : i + 1}</div>`).join('');
        const open = L.rewards.filter((r) => r.status !== 'used');
        const used = L.rewards.filter((r) => r.status === 'used');
        body.innerHTML = `<div class="loyalty-card">
            <div class="lc-head"><span class="lc-brand">ACH PARFUM</span><span class="lc-title">بطاقة الولاء</span></div>
            <div class="slots">${slots}</div>
            <div class="lc-foot"><div><b>${f}</b> <span class="muted">من ${n} خانات</span></div>
              <div class="muted">${f >= n ? 'اكتملت' : `باقي ${n - f} ${n - f === 1 ? 'عملية شراء' : 'عمليات شراء'}`}</div></div>
            <div class="progress"><i style="width:${Math.round(f / n * 100)}%"></i></div>
          </div>
          <p class="muted" style="max-width:620px">كل عملية شراء بقيمة <b class="gold">${esc(fmt(L.min_amount))}</b> أو أكثر تمنحك خانة واحدة (خانة واحدة كحد أقصى لكل عملية).
            عند اكتمال الخانات تحصل على مكافأة بقيمة متوسط مشترياتك، وتبدأ بطاقة جديدة تلقائياً.</p>
          ${L.completed_cards ? `<p class="muted">بطاقات مكتملة سابقاً: <b class="gold">${L.completed_cards}</b></p>` : ''}
          ${open.map((r) => `<div class="reward-box">
              <div class="muted">${r.status === 'pending' ? 'مكافأتك قيد التجهيز' : '🎁 مكافأتك متاحة'}</div>
              <div class="rv">${esc(fmt(r.value))}</div>
              <p style="margin:8px 0 0" class="muted">اختر عند الاستعمال في المحل: عطراً مجانياً بقيمة المكافأة أو أقل، أو خصماً من سعر عطر أغلى (مثال: مكافأة 450 على عطر 1000 تدفع 550). لا تُحوَّل إلى مال نقدي.</p>
              <span class="status ${r.status === 'available' ? 'completed' : 'new'}" style="margin-top:10px">${esc(RSTATUS[r.status])}</span></div>`).join('')}
          ${used.length ? `<h3 style="margin-top:26px">المكافآت السابقة</h3>
            <div class="table-wrap" style="max-width:620px"><table class="t" style="min-width:0"><thead><tr><th>القيمة</th><th>الاستعمال</th><th>التاريخ</th><th>الحالة</th></tr></thead><tbody>
            ${used.map((r) => `<tr><td>${esc(fmt(r.value))}</td><td>${esc(MODE[r.used_mode] || '—')}</td><td>${esc(fmtDate(r.used_at))}</td><td><span class="status cancelled" style="color:var(--muted);border-color:var(--line2)">${esc(RSTATUS.used)}</span></td></tr>`).join('')}
            </tbody></table></div>` : ''}`;
      },
      profile() {
        body.innerHTML = `<div class="panel-box" style="max-width:560px">
          <h3>بياناتي</h3><div id="p-msg"></div>
          <form id="p-form">
            <div class="grid2">
              <div class="field"><label class="lbl">الاسم</label><input id="p-first" class="input" value="${esc(p.first_name)}" maxlength="80"></div>
              <div class="field"><label class="lbl">اللقب</label><input id="p-last" class="input" value="${esc(p.last_name)}" maxlength="80"></div>
            </div>
            <div class="field"><label class="lbl">رقم الهاتف</label><input id="p-phone" class="input" type="tel" dir="ltr" value="${esc(p.phone)}" maxlength="30"></div>
            <div class="field"><label class="lbl">العنوان</label><textarea id="p-address" class="input" maxlength="400">${esc(p.address)}</textarea></div>
            <div class="grid2">
              <div class="field"><label class="lbl">تاريخ الازدياد</label><input id="p-bdate" class="input" type="date" dir="ltr" value="${esc(p.birth_date || '')}" min="1920-01-01" max="${new Date().toISOString().slice(0, 10)}"></div>
              <div class="field"><label class="lbl">مكان الازدياد</label><input id="p-bplace" class="input" value="${esc(p.birth_place || '')}" maxlength="120"></div>
            </div>
            <button class="btn" type="submit">حفظ البيانات</button>
          </form>
          <hr style="border:0;border-top:1px solid var(--line);margin:24px 0">
          <h3>تغيير كلمة المرور</h3><div id="pw-msg"></div>
          <form id="pw-form"><div class="field"><input id="pw" class="input" type="password" minlength="6" dir="ltr" placeholder="كلمة المرور الجديدة"></div>
          <button class="btn btn-ghost" type="submit">تغيير</button></form></div>`;
        $('#p-form').addEventListener('submit', async (e) => {
          e.preventDefault();
          const row = {
            id: user.id, email: user.email || '',
            first_name: $('#p-first').value.trim(), last_name: $('#p-last').value.trim(),
            phone: $('#p-phone').value.trim(), address: $('#p-address').value.trim(),
            birth_date: $('#p-bdate').value || null, birth_place: $('#p-bplace').value.trim()
          };
          const { error } = await sb.from('profiles').upsert(row);
          Object.assign(p, row);
          msgBox($('#p-msg'), error ? A.errMsg(error) : 'تم حفظ بياناتك.', error ? 'err' : 'ok');
        });
        $('#pw-form').addEventListener('submit', async (e) => {
          e.preventDefault();
          const pw = $('#pw').value;
          if (pw.length < 6) return msgBox($('#pw-msg'), 'كلمة المرور 6 أحرف على الأقل.');
          const { error } = await sb.auth.updateUser({ password: pw });
          msgBox($('#pw-msg'), error ? error.message : 'تم تغيير كلمة المرور.', error ? 'err' : 'ok');
          if (!error) $('#pw').value = '';
        });
      },
      async favs() {
        body.innerHTML = '<div class="loader"></div>';
        try {
          const [catalog, favs] = await Promise.all([A.loadCatalog(), A.getFavs()]);
          const list = catalog.filter((x) => favs.has(x.id));
          body.innerHTML = list.length
            ? `<div class="grid">${list.map((x) => card(x, { favs })).join('')}</div>`
            : '<div class="empty">لم تضف أي عطر إلى المفضلة بعد.</div>';
          A.bindFavs(body);
        } catch (e) { A.showError(body, e); }
      },
      async orders() {
        body.innerHTML = '<div class="loader"></div>';
        const { data, error } = await sb.from('orders').select('*,order_items(*)').order('created_at', { ascending: false });
        if (error) return A.showError(body, error);
        body.innerHTML = data.length ? data.map((o) => `<div class="order">
          <div class="order-head"><b>طلب #${o.id}</b><span class="muted">${esc(fmtDate(o.created_at))}</span>
            <span class="status ${esc(o.status)}">${esc(STATUS[o.status] || o.status)}</span></div>
          ${(o.order_items || []).map((i) => `<div style="display:flex;justify-content:space-between;gap:10px;font-size:14px;padding:4px 0">
            <span><span dir="ltr">${esc(i.perfume_name)}</span> <span class="muted">— ${esc(i.concentration)} · ${esc(i.size)} × ${i.qty}</span></span>
            <span>${esc(fmt(i.unit_price * i.qty))}</span></div>`).join('')}
          <div class="total-line" style="font-size:16px"><span>المجموع</span><span>${esc(fmt(o.total))}</span></div></div>`).join('')
          : '<div class="empty">لا توجد طلبات بعد.</div>';
      }
    };
    $$('.tab', acct).forEach((t) => t.addEventListener('click', () => {
      $$('.tab', acct).forEach((x) => x.classList.toggle('on', x === t));
      views[t.dataset.v]();
    }));
    (loyalty ? views.loyalty : views.profile)();
  }

  async function render() {
    const u = await A.getUser();
    if (u) await viewDashboard(u); else viewAuth();
  }

  sb.auth.onAuthStateChange((ev) => { if (ev === 'PASSWORD_RECOVERY') viewRecovery(); });
  if (/type=recovery/.test(location.hash)) { viewRecovery(); return; }
  render();
})();
