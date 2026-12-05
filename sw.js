// Roadcase — cache simples para abrir mais depressa e funcionar com rede fraca.
// Páginas e configuração: tenta sempre a rede primeiro; usa a cópia guardada se não houver rede.
const CACHE = 'roadcase-v1.1.0.1';
const SHELL = ['./', './index.html', './config.js', './manifest.webmanifest', './icons/icon-192.png', './icons/icon-512.png'];
// Peças externas necessárias para a app arrancar sem rede (iguais às do index.html).
const CDN = ['https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.min.js'];
const CDN_HOSTS = ['cdn.jsdelivr.net', 'cdnjs.cloudflare.com', 'fonts.googleapis.com', 'fonts.gstatic.com'];
self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(async c => {
    await c.addAll(SHELL);
    for (const u of CDN) { try { const r = await fetch(u, { mode: 'cors' }); if (r.ok) await c.put(u, r); } catch (_) {} }
  }).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener('fetch', e => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET') return;
  const own = u.origin === location.origin;
  if (!own && !CDN_HOSTS.includes(u.hostname)) return; // dados do Supabase vão sempre à rede
  const net = fetch(e.request).then(r => { if (r.ok && (r.type === 'basic' || r.type === 'cors')) { const c = r.clone(); caches.open(CACHE).then(x => x.put(e.request, c)); } return r; });
  const fallback = () => caches.match(e.request).then(r => r || (own ? caches.match('./index.html') : null));
  // Rede primeiro (para receber atualizações); se demorar mais de 2,5 s usa a cópia guardada, para a app abrir logo com rede fraca.
  e.respondWith(new Promise(res => {
    let done = false;
    const t = setTimeout(() => { fallback().then(c => { if (c && !done) { done = true; res(c); } }); }, 2500);
    net.then(r => { if (!done) { done = true; clearTimeout(t); res(r); } })
      .catch(() => { clearTimeout(t); fallback().then(c => { if (!done) { done = true; res(c || Response.error()); } }); });
  }));
});


// Notificações push: mostra o aviso e abre a data certa ao tocar.
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || 'Roadcase', {
    body: d.body || '', icon: './icons/icon-192.png', badge: './icons/favicon-32.png',
    tag: d.tag || undefined, renotify: !!d.tag, data: { url: d.url || '' }
  }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const hash = (e.notification.data && e.notification.data.url) || '';
  const target = self.registration.scope + hash;
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(cs => {
    for (const c of cs) {
      if (c.url.startsWith(self.registration.scope)) { c.focus(); return hash && 'navigate' in c ? c.navigate(target) : undefined; }
    }
    return self.clients.openWindow(target);
  }));
});
