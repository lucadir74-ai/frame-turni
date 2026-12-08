// Frame Turni · notifiche dei messaggi (usato da calendario.html e index.html)
// Il telefono/computer si iscrive al servizio di notifica del browser (Apple, Google, Microsoft, Mozilla) con la chiave
// pubblica qui sotto; l'iscrizione si salva nel database (tp_push) e la funzione Supabase "chat-avvisi" manda gli avvisi.
// La chiave privata che va con questa sta SOLO su Supabase (segreto VAPID_JWK).
const Notifiche = (() => {
  const CHIAVE = 'BOZVN0G-Zd-Z2hxalu59rnb3Yt8P16ub3t5jK3ryjBarjSFi5d-ZZ4y6VW0z--3Z6EDYQH5GCWyy_2o49xxl_Q0';
  const ios = () => /iPhone|iPad|iPod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  const supportate = () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  const byte = s => { const b = atob(s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4)); return Uint8Array.from(b, c => c.charCodeAt(0)); };
  let reg = null;
  async function registra() {
    if (!('serviceWorker' in navigator)) return null;
    if (reg) return reg;
    try { reg = await navigator.serviceWorker.register('sw.js'); return reg; } catch (e) { console.warn('sw', e); return null; }
  }
  // Calendario e pannello aperti nello stesso browser condividono UNA iscrizione (stesso sito): per questo ogni pagina
  // ricorda per conto suo se le notifiche le ha attivate lei (ruolo 'cal' o 'org'), e nel database ha la sua riga.
  const segno = (ruolo, v) => { const k = 'ft_notifiche_' + ruolo; try { if (v === true) localStorage.setItem(k, '1'); else if (v === false) localStorage.removeItem(k); return localStorage.getItem(k) === '1'; } catch (_) { return false; } };
  // 'attive' | 'spente' | 'bloccate' | 'iphone' (serve l'icona sulla Home) | 'no' (browser senza notifiche)
  async function stato(ruolo) {
    if (!supportate()) return ios() ? 'iphone' : 'no';
    if (Notification.permission === 'denied') return 'bloccate';
    const r = await registra(); if (!r) return 'no';
    const sub = await r.pushManager.getSubscription();
    return sub && Notification.permission === 'granted' && segno(ruolo) ? 'attive' : 'spente';
  }
  const dati = sub => { const j = sub.toJSON(); return [j.endpoint, j.keys.p256dh, j.keys.auth]; };
  // salva(endpoint, p256dh, auth) → risposta di supabase ({ error })
  async function attiva(ruolo, salva) {
    // il permesso va chiesto subito, dentro il tocco (iPhone lo pretende)
    const p = await Notification.requestPermission();
    if (p !== 'granted') return p === 'denied' ? 'bloccate' : 'spente';
    const r = await registra(); if (!r) throw new Error('Questo browser non riesce ad attivare le notifiche.');
    await navigator.serviceWorker.ready;
    let sub = await r.pushManager.getSubscription();
    if (!sub) sub = await r.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: byte(CHIAVE) });
    const x = await salva(...dati(sub));
    // il database non l'ha salvata: si toglie anche dal browser, così il riquadro non dice "attive" per finta
    // (se l'iscrizione serve anche all'altra pagina, dal browser non si toglie)
    if (x && x.error) { if (!segno(ruolo === 'cal' ? 'org' : 'cal')) await sub.unsubscribe().catch(() => {}); throw x.error; }
    segno(ruolo, true);
    return 'attive';
  }
  async function disattiva(ruolo, togli) {
    segno(ruolo, false);
    const r = await registra(); const sub = r && await r.pushManager.getSubscription();
    if (!sub) return 'spente';
    const [endpoint] = dati(sub);
    await togli(endpoint);
    // l'altra pagina (pannello o calendario) le usa ancora su questo browser: l'iscrizione resta
    if (!segno(ruolo === 'cal' ? 'org' : 'cal')) await sub.unsubscribe().catch(() => {});
    return 'spente';
  }
  // a ogni apertura: se questa pagina ha le notifiche attive, ricorda al database che questo telefono c'è ancora
  // (serve se l'iscrizione era stata tolta, o se il browser l'ha cambiata da solo)
  async function riallinea(ruolo, salva) {
    try {
      if (!supportate() || Notification.permission !== 'granted' || !segno(ruolo)) return;
      const r = await registra(); const sub = r && await r.pushManager.getSubscription();
      if (sub) await salva(...dati(sub));
    } catch (e) { console.warn('notifiche', e); }
  }
  // toccando un avviso con la pagina già aperta, il service worker chiede di aprire quella chat
  function ascolta(apri) {
    if ('serviceWorker' in navigator) navigator.serviceWorker.addEventListener('message', e => { if (e.data && e.data.tipo === 'apri-chat' && e.data.chat) apri(e.data.chat); });
  }
  // aprendo una chat si tolgono i suoi avvisi rimasti sul telefono
  async function pulisci(gruppo) {
    try { const r = await registra(); if (!r || !r.getNotifications) return; (await r.getNotifications({ tag: 'chat-' + gruppo })).forEach(n => n.close()); } catch (_) {}
  }

  // riquadro «Attiva le notifiche» dentro l'elemento el. op = { ruolo: 'cal' | 'org', salva, togli, dove: 'telefono' | 'dispositivo', app: 'il calendario' | 'il pannello' }
  async function riquadro(el, op) {
    if (!el) return;
    const s = await stato(op.ruolo);
    const stile = 'border-radius:10px;padding:10px 12px;margin:0 0 12px;font-size:.9rem;line-height:1.4;';
    const giallo = stile + 'border:1px solid #e6cf7a;background:#fff8dc;color:#5c4a00';
    const verde = stile + 'border:1px solid #9bd3a8;background:#eefaf1;color:#1d5e2c';
    const btn = 'margin-left:8px;border:0;border-radius:999px;padding:6px 14px;font:inherit;font-weight:700;cursor:pointer;';
    if (s === 'no') { el.innerHTML = ''; return; }
    if (s === 'iphone') el.innerHTML = `<div style="${giallo}">🔔 Per ricevere le notifiche dei messaggi su iPhone apri ${op.app} dall'<b>icona sulla schermata Home</b> (Safari → tasto Condividi → «Aggiungi alla schermata Home»). Serve iOS 16.4 o più recente.</div>`;
    else if (s === 'bloccate') el.innerHTML = `<div style="${giallo}">🔕 Le notifiche sono <b>bloccate</b> su questo ${op.dove}. Per riceverle riattivale dalle impostazioni (Notifiche → ${op.dove === 'telefono' ? 'Calendario o il browser' : 'il browser'}).</div>`;
    else if (s === 'attive') el.innerHTML = `<div style="${verde}">🔔 <b>Notifiche attive</b> su questo ${op.dove}: ti avvisiamo quando arriva un messaggio.<button type="button" style="${btn}background:transparent;color:inherit;text-decoration:underline;font-weight:400">Disattiva</button></div>`;
    else el.innerHTML = `<div style="${giallo}">🔔 <b>Attiva le notifiche</b>: ti avvisiamo quando arriva un messaggio, anche con ${op.app} chiuso.<button type="button" style="${btn}background:#EB0089;color:#fff">Attiva</button></div>`;
    const b = el.querySelector('button'); if (!b) return;
    b.onclick = async () => {
      b.disabled = true;
      try {
        const nuovo = s === 'attive' ? await disattiva(op.ruolo, op.togli) : await attiva(op.ruolo, op.salva);
        if (nuovo === 'spente' && s !== 'attive') op.avviso && op.avviso('Notifiche non attivate.');
      } catch (e) { op.avviso && op.avviso((e && e.message) || 'Non riesco ad attivare le notifiche, riprova.', true); }
      riquadro(el, op);
    };
  }
  return { stato, attiva, disattiva, riallinea, ascolta, pulisci, riquadro, registra };
})();
