// Modo sin conexión: guarda en el aparato la página y sus librerías para poder abrir la app sin señal.
// Los datos no pasan por acá: los guarda index.html (sección SIN CONEXIÓN) en IndexedDB.
//
// Reglas:
//  - La página se pide siempre primero a internet; la guardada se usa solo si no contesta o tarda demasiado.
//  - Se apaga desde GitHub: sin-conexion.json con "activo": false. Si este archivo quedara roto, se reemplaza
//    por docs/sw-apagado.js.
//  - La copia de prueba (/prueba/) guarda todo aparte, y si se borra del sitio limpia lo suyo del aparato.
const PAGINA = self.registration.scope;
const RUTA = new URL(PAGINA).pathname;
const PRUEBA = RUTA.endsWith('/prueba/');
const SUFIJO = PRUEBA ? '-prueba' : '';          // el mismo SUFIJO que index.html
const CACHE = 'mant-app' + SUFIJO;
const BASE_COPIAS = 'mant-datos' + SUFIJO;       // la base de index.html; acá solo se borra
const ESPERA_RED_MS = 4000;                      // con señal muy lenta se abre la guardada
const MARCA = 'name="aplicacion" content="mantenimiento-naval"';   // para no guardar una página que no es la app
const SERVIDORES_LIBRERIAS = ['cdn.jsdelivr.net', 'fonts.googleapis.com', 'fonts.gstatic.com'];

self.addEventListener('install', e => {
  self.skipWaiting();
  e.waitUntil(pedirPagina().then(guardarPagina));
});
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

self.addEventListener('fetch', e => {
  if (e.request.method !== 'GET') return;
  const u = new URL(e.request.url);
  if (e.request.mode === 'navigate') {
    if (u.origin === location.origin && (u.pathname === RUTA || u.pathname === RUTA + 'index.html')) {
      e.respondWith(abrirPagina(e));
    }
  } else if (SERVIDORES_LIBRERIAS.includes(u.hostname)) {
    e.respondWith(libreria(e.request.url));
  } else if (u.origin === location.origin && (u.pathname.startsWith(RUTA + 'icons/') || u.pathname === RUTA + 'manifest.webmanifest')) {
    e.respondWith(fetch(e.request).catch(async () => (await caches.match(e.request.url, { cacheName: CACHE })) || Response.error()));
  }
});

// La página pregunta cuál es la última versión publicada (y de paso queda guardada)
self.addEventListener('message', e => {
  if (e.data !== 'version') return;
  e.waitUntil((async () => {
    try {
      const p = await pedirPagina();
      if (p.version) await guardarPagina(p);
      e.ports[0].postMessage(p.version || null);
    } catch (err) { e.ports[0].postMessage(null); }
  })());
});

// ---- Página ----
async function pedirPagina() {
  const r = await fetch(PAGINA, { cache: 'no-cache' });   // no-cache: pregunta siempre al sitio si cambió
  if (PRUEBA && (r.status === 404 || r.status === 410)) return { texto: DESPEDIDA, borrada: true };
  if (!r.ok) throw new Error('La página contestó ' + r.status);
  const texto = await r.text();
  return texto.includes(MARCA) ? { texto, version: await huella(texto) } : { texto };
}
async function huella(texto) {
  const b = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(texto));
  return [...new Uint8Array(b)].slice(0, 8).map(x => x.toString(16).padStart(2, '0')).join('');
}
// index.html lee data-version para saber si salió otra
function respuesta({ texto, version }) {
  return new Response(version ? texto.replace('<html', `<html data-version="${version}"`) : texto,
    { headers: { 'Content-Type': 'text/html; charset=utf-8' } });
}
async function paginaGuardada() {
  const r = await caches.match(PAGINA, { cacheName: CACHE });
  return r ? { texto: await r.text(), version: r.headers.get('X-Version') } : null;
}

async function abrirPagina(e) {
  const red = pedirPagina();
  e.waitUntil((async () => {
    if (await estaApagado()) { await apagar(); return; }
    const p = await red;
    if (p.borrada) await apagar(); else if (p.version) await guardarPagina(p);
  })().catch(() => {}));
  const guardada = await paginaGuardada();
  if (!guardada) return red.then(respuesta);
  const p = await Promise.race([red.catch(() => null), new Promise(ok => setTimeout(() => ok(null), ESPERA_RED_MS))]);
  return respuesta(p || guardada);
}

// Guarda la página solo cuando ya están sus librerías: nunca queda una versión a medias
async function guardarPagina({ texto, version }) {
  if (!version) return;
  const cache = await caches.open(CACHE);
  const cabeza = texto.slice(0, texto.indexOf('<style'));
  const urls = [];
  for (const [etiqueta] of cabeza.matchAll(/<(?:script|link)\b[^>]*>/g)) {
    if (/rel="preconnect"/.test(etiqueta)) continue;
    const m = etiqueta.match(/\b(?:src|href)="([^"]+)"/);
    if (m) urls.push({ url: new URL(m[1].replace(/&amp;/g, '&'), PAGINA).href, necesaria: etiqueta.startsWith('<script') });
  }
  const anterior = await cache.match(PAGINA);
  const cambio = !anterior || anterior.headers.get('X-Version') !== version;
  await Promise.all(urls.map(async ({ url, necesaria }) => {
    const propia = url.startsWith(location.origin);
    if (await cache.match(url) && !(propia && cambio)) return;
    try {
      const r = await fetch(url, propia ? { cache: 'no-cache' } : {});
      if (!r.ok) throw new Error(url + ' contestó ' + r.status);
      await cache.put(url, r);
    } catch (err) { if (necesaria) throw err; }
  }));
  if (!cambio) return;
  await cache.put(PAGINA, new Response(texto, { headers: { 'Content-Type': 'text/html; charset=utf-8', 'X-Version': version } }));
  // Librerías de versiones anteriores (las tipografías se dejan)
  const sirven = new Set([PAGINA, ...urls.map(x => x.url)]);
  for (const k of await cache.keys()) {
    if (!sirven.has(k.url) && new URL(k.url).hostname !== 'fonts.gstatic.com') await cache.delete(k);
  }
}

// Las librerías llevan la versión en la dirección: si están guardadas, son las correctas
async function libreria(url) {
  const g = await caches.match(url, { cacheName: CACHE });
  if (g) return g;
  const r = await fetch(url);
  if (r.ok && await caches.has(CACHE)) {
    const copia = r.clone();
    caches.open(CACHE).then(c => c.put(url, copia)).catch(() => {});
  }
  return r;
}

// ---- Apagado ----
// Solo cuenta si el archivo se pudo leer: sin señal, o si no está, sigue todo como estaba
async function estaApagado() {
  try {
    const r = await fetch(PAGINA + 'sin-conexion.json', { cache: 'no-store' });
    if (!r.ok) return false;
    try { return (await r.json()).activo !== true; } catch (err) { return true; }   // mal escrito = apagado
  } catch (err) { return false; }
}
async function apagar() {
  await caches.delete(CACHE);
  indexedDB.deleteDatabase(BASE_COPIAS);
  await self.registration.unregister();
}

// Lo que se ve al abrir /prueba/ cuando ya se borró del sitio
const DESPEDIDA = `<!DOCTYPE html><html lang="es"><head><meta charset="UTF-8"><title>Prueba terminada</title>
<meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
<body style="font-family:sans-serif;text-align:center;padding:48px 20px;color:#0c2340">
<h2>La prueba terminó</h2>
<p style="margin:14px 0">Los datos de la copia de prueba se borraron de este aparato. Ya podés desinstalar este ícono.</p>
<p><a href="../">Abrir la app de siempre</a></p>
<script>try { Object.keys(localStorage).filter(k => k.endsWith('-prueba')).forEach(k => localStorage.removeItem(k)); } catch (e) {}</script>
</body></html>`;
