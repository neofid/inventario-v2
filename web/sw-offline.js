/* Diservenca: permite abrir la app sin internet (el vendedor en zona sin señal).
 * Solo guarda los archivos propios de la app (programa, fuentes, motor gráfico). Los datos (pedidos, clientes, precios)
 * los guarda la propia app en el teléfono; las llamadas a Supabase no pasan por aquí.
 * Con internet siempre se pide primero lo nuevo, así que una publicación nueva se ve igual que antes (Ctrl+Shift+R). */
const CACHE = 'diservenca-app-v1';
const ENTRY = ['/', '/index.html', '/flutter_bootstrap.js', '/manifest.json'];

self.addEventListener('install', (e) => {
  self.skipWaiting();
  e.waitUntil(caches.open(CACHE).then((c) => Promise.all(ENTRY.map((u) => c.add(new Request(u, { cache: 'reload' })).catch(() => {})))));
});

self.addEventListener('activate', (e) => {
  e.waitUntil((async () => {
    for (const k of await caches.keys()) if (k !== CACHE) await caches.delete(k);
    await self.clients.claim();
  })());
});

function isEntry(url) {
  return ENTRY.includes(url.pathname);
}

function isStatic(url) {
  return /^\/(main\.[0-9a-f]+\.js|canvaskit\/|assets\/|icons\/|sqlite3\.wasm|zxing-library\.min\.js|logo|favicon)/.test(url.pathname);
}

async function put(cache, req, res) {
  if (!res || (!res.ok && res.type !== 'opaque')) return;
  await cache.put(req, res.clone());
  // al llegar un programa nuevo se borra el anterior (cada publicación cambia el nombre de main.XXXX.js)
  const u = new URL(req.url);
  if (/^\/main\.[0-9a-f]+\.js$/.test(u.pathname)) {
    for (const k of await cache.keys()) {
      const ku = new URL(k.url);
      if (/^\/main\.[0-9a-f]+\.js$/.test(ku.pathname) && ku.pathname !== u.pathname) await cache.delete(k);
    }
  }
}

self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET' || req.headers.has('range')) return;
  const url = new URL(req.url);
  const isPhoto = url.hostname.endsWith('.supabase.co') && url.pathname.startsWith('/storage/v1/object/public/');
  if (url.origin === 'https://fonts.gstatic.com' || isPhoto) {
    // tipografía de respaldo de Flutter y fotos de productos: guardadas para que se vean sin internet
    e.respondWith((async () => {
      const cache = await caches.open(CACHE);
      const hit = await cache.match(req);
      if (hit) return hit;
      const res = await fetch(req);
      e.waitUntil(put(cache, req, res));
      return res;
    })());
    return;
  }
  if (url.origin !== self.location.origin) return; // Supabase y demás servicios: sin tocar

  const entryNav = (req.mode === 'navigate' && (url.pathname === '/' || url.pathname === '/index.html')) || isEntry(url);
  if (entryNav) {
    // con internet: lo nuevo; si no responde en 4 s o no hay internet: lo guardado
    e.respondWith((async () => {
      const cache = await caches.open(CACHE);
      const key = req.mode === 'navigate' ? '/index.html' : req;
      try {
        const ctrl = new AbortController();
        const t = setTimeout(() => ctrl.abort(), 4000);
        const res = await fetch(req, { signal: ctrl.signal });
        clearTimeout(t);
        if (res && res.ok) { await cache.put(req.mode === 'navigate' ? new Request('/index.html') : req, res.clone()); return res; }
        throw new Error('bad');
      } catch (_) {
        return (await cache.match(key, { ignoreSearch: true })) || (await cache.match('/index.html')) || Response.error();
      }
    })());
    return;
  }
  if (isStatic(url)) {
    // lo guardado primero; si no está, se pide y se guarda
    e.respondWith((async () => {
      const cache = await caches.open(CACHE);
      const hit = await cache.match(req);
      if (hit) return hit;
      const res = await fetch(req);
      e.waitUntil(put(cache, req, res));
      return res;
    })());
  }
});

// La página manda la lista de archivos que ya cargó para dejarlos guardados desde la primera visita.
self.addEventListener('message', (e) => {
  const d = e.data || {};
  if (d.type !== 'warm' || !Array.isArray(d.urls)) return;
  e.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    for (const u of d.urls) {
      try {
        const url = new URL(u, self.location.origin);
        if (url.origin !== self.location.origin || !isStatic(url)) continue;
        const req = new Request(url.href);
        if (await cache.match(req)) continue;
        await put(cache, req, await fetch(req));
      } catch (_) {}
    }
  })());
});
