// EMERGENCIA: apaga el modo sin conexión aunque sw.js esté roto.
// Uso: copiar todo este archivo y pegarlo en sw.js (en GitHub, con el lápiz), y poner "activo": false en
// sin-conexion.json. Cada aparato se limpia solo la próxima vez que abra la app con señal.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil((async () => {
  const sufijo = new URL(self.registration.scope).pathname.endsWith('/prueba/') ? '-prueba' : '';
  await caches.delete('mant-app' + sufijo);
  indexedDB.deleteDatabase('mant-datos' + sufijo);
  await self.registration.unregister();
  // Vuelve a abrir las pantallas que estaban usando la versión guardada
  for (const c of await self.clients.matchAll({ type: 'window' })) c.navigate(c.url).catch(() => {});
})()));
