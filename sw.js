// Frame Turni · riceve le notifiche sul telefono/computer anche a pagina chiusa (calendario e pannello).
// Non tiene copie delle pagine: serve solo per gli avvisi della chat.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = {}; }
  // l'avviso va sempre mostrato (iPhone toglie le notifiche ai siti che ricevono senza mostrare niente)
  e.waitUntil(self.registration.showNotification(d.titolo || 'Frame Turni', {
    body: d.testo || 'Nuovo messaggio',
    tag: d.tag || 'chat',
    renotify: true,                        // più messaggi nello stesso gruppo: un avviso solo, ma suona ogni volta
    icon: 'notifica-icona.png',      // obiettivo Frame a colori, accanto al testo
    badge: 'notifica-badge.png',     // sagoma dell'obiettivo nella barra in alto (Android la vuole bianca su trasparente)
    data: { url: d.url || 'calendario.html?vista=messaggi' }
  }));
});

// toccando l'avviso: se la pagina è già aperta la porta davanti e apre la chat, sennò la apre
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = new URL(e.notification.data && e.notification.data.url || 'calendario.html', self.registration.scope);
  const pagina = p => (p.endsWith('/') ? p + 'index.html' : p);
  const chat = url.searchParams.get('chat');
  e.waitUntil((async () => {
    const aperte = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of aperte) {
      if (pagina(new URL(c.url).pathname) === pagina(url.pathname) && 'focus' in c) {
        await c.focus();
        c.postMessage({ tipo: 'apri-chat', chat });
        return;
      }
    }
    await self.clients.openWindow(url.href);
  })());
});
