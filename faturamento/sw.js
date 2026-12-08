/* 4Sides Faturamento · service worker
   Deixa o app instalável e abrindo da tela inicial do celular.
   A página vem SEMPRE da rede quando há rede (nunca fica versão velha);
   a cópia guardada só é usada quando a rede falha.
   Dados (Supabase) e bibliotecas de outros sites nunca passam por aqui. */
const VERSAO = "faturamento-1";
const CASCA = ["./", "./index.html", "./manifest.webmanifest", "./icone-192.png", "./icone-512.png", "./icone-mascara.png", "./apple-touch-icon.png", "./logo-4sides.png", "./icone.svg"];

self.addEventListener("install", e => {
  e.waitUntil(caches.open(VERSAO).then(c => c.addAll(CASCA).catch(() => {})).then(() => self.skipWaiting()));
});

self.addEventListener("activate", e => {
  // Só apaga caches do faturamento (o Steel Port usa o mesmo site e tem os dele)
  e.waitUntil(caches.keys().then(n => Promise.all(n.filter(x => x.startsWith("faturamento-") && x !== VERSAO).map(x => caches.delete(x)))).then(() => self.clients.claim()));
});

self.addEventListener("fetch", e => {
  const req = e.request, url = new URL(req.url);
  if (req.method !== "GET" || url.origin !== location.origin || !url.pathname.startsWith(new URL("./", self.registration.scope).pathname)) return;
  e.respondWith(
    fetch(req).then(resp => {
      if (resp.ok && resp.type === "basic"){ const copia = resp.clone(); caches.open(VERSAO).then(c => c.put(req, copia)); }
      return resp;
    }).catch(() => caches.match(req, {ignoreSearch:true}).then(r => r || (req.mode === "navigate" ? caches.match("./index.html") : Response.error())))
  );
});
