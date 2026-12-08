// Frame Turni · funzione Supabase "chat-avvisi": manda sul telefono l'avviso «Nuovo messaggio in <gruppo>».
// La chiama il database a ogni messaggio nuovo della chat (sql-notifiche.sql, trigger tp_chat_avvisa).
//
// Su Supabase: Edge Functions → crea la funzione con nome  chat-avvisi  e incolla tutto questo file.
// Segreto da aggiungere (Edge Functions → Secrets):  VAPID_JWK  = la chiave privata (una riga che inizia con {"kty":"EC").
// SUPABASE_URL e SUPABASE_SERVICE_ROLE_KEY li mette Supabase da solo.
//
// Standard usati (nessuna libreria esterna): Web Push con cifratura aes128gcm (RFC 8291) e firma VAPID (RFC 8292).

const SOGGETTO = 'https://frame-turni.vercel.app';
// stesso elenco di tp_push_controlla: si scrive solo ai servizi di notifica veri
const SERVIZI = /^https:\/\/(fcm\.googleapis\.com|android\.googleapis\.com|([a-z0-9-]+\.)*push\.apple\.com|([a-z0-9-]+\.)*push\.services\.mozilla\.com|([a-z0-9-]+\.)*notify\.windows\.com)\//;

const enc = new TextEncoder();
const b64u = (b: ArrayBuffer | Uint8Array) => {
  const u = new Uint8Array(b as ArrayBuffer); let s = '';
  for (let i = 0; i < u.length; i++) s += String.fromCharCode(u[i]);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
const deb64u = (s: string) => {
  const t = atob(s.replace(/=+$/, '').replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.replace(/=+$/, '').length + 3) % 4));
  return Uint8Array.from(t, (c) => c.charCodeAt(0));
};
const unisci = (...parti: (Uint8Array | number[])[]) => {
  const n = parti.reduce((a, p) => a + p.length, 0), out = new Uint8Array(n); let i = 0;
  for (const p of parti) { out.set(p, i); i += p.length; }
  return out;
};
async function hmac(chiave: Uint8Array, dati: Uint8Array) {
  const k = await crypto.subtle.importKey('raw', chiave, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', k, dati));
}

// cifra il testo per un telefono (RFC 8291): solo quel telefono lo può leggere
export async function cifra(testo: string, p256dh: string, auth: string) {
  const uaPub = deb64u(p256dh), segreto = deb64u(auth);
  const mio = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']) as CryptoKeyPair;
  const mioPub = new Uint8Array(await crypto.subtle.exportKey('raw', mio.publicKey) as ArrayBuffer);
  const suo = await crypto.subtle.importKey('raw', uaPub, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const comune = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: suo } as EcdhKeyDeriveParams, mio.privateKey, 256));
  const prkKey = await hmac(segreto, comune);
  const ikm = await hmac(prkKey, unisci(enc.encode('WebPush: info\0'), uaPub, mioPub, [1]));
  const sale = crypto.getRandomValues(new Uint8Array(16));
  const prk = await hmac(sale, ikm);
  const cek = (await hmac(prk, unisci(enc.encode('Content-Encoding: aes128gcm\0'), [1]))).slice(0, 16);
  const nonce = (await hmac(prk, unisci(enc.encode('Content-Encoding: nonce\0'), [1]))).slice(0, 12);
  const k = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const cifrato = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, k, unisci(enc.encode(testo), [2])));
  const testa = new Uint8Array(21); testa.set(sale); new DataView(testa.buffer).setUint32(16, 4096); testa[20] = 65;
  return unisci(testa, mioPub, cifrato);
}

// firma VAPID (RFC 8292): dice al servizio di notifica che l'avviso arriva davvero da Frame Turni
export async function firma(endpoint: string, jwk: { x: string; y: string; d: string }) {
  const testa = b64u(enc.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
  const corpo = b64u(enc.encode(JSON.stringify({ aud: new URL(endpoint).origin, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: SOGGETTO })));
  const k = await crypto.subtle.importKey('jwk', { kty: 'EC', crv: 'P-256', x: jwk.x, y: jwk.y, d: jwk.d, ext: true },
    { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const f = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, k, enc.encode(testa + '.' + corpo));
  return `vapid t=${testa}.${corpo}.${b64u(f)}, k=${b64u(unisci([4], deb64u(jwk.x), deb64u(jwk.y)))}`;
}

type Amb = { url: string; chiave: string; vapid: string };
const risposta = (dati: unknown, stato = 200) => new Response(JSON.stringify(dati), { status: stato, headers: { 'Content-Type': 'application/json' } });

export async function gestisci(req: Request, amb: Amb, prendi: typeof fetch = fetch) {
  if (req.method !== 'POST') return risposta({ errore: 'solo POST' }, 405);
  let id = '';
  try { id = String((await req.json()).messaggio || ''); } catch (_) { /* corpo non valido */ }
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)) return risposta({ errore: 'messaggio mancante' }, 400);
  const rpc = (nome: string, args: unknown) => prendi(amb.url + '/rest/v1/rpc/' + nome, {
    method: 'POST', body: JSON.stringify(args),
    headers: { apikey: amb.chiave, Authorization: 'Bearer ' + amb.chiave, 'Content-Type': 'application/json' } });

  // a chi mandarlo: il database risponde una volta sola per messaggio (così niente doppioni)
  const r = await rpc('tp_push_da_mandare', { p_messaggio: id });
  if (!r.ok) return risposta({ errore: 'database ' + r.status + ' ' + (await r.text()).slice(0, 300) }, 500);
  const dati = await r.json() as null | { gruppo: string; gruppo_id: string; destinatari: { endpoint: string; p256dh: string; auth: string; tipo: string }[] };
  if (!dati || !dati.destinatari || !dati.destinatari.length) return risposta({ inviati: 0 });
  if (!amb.vapid) return risposta({ errore: 'manca il segreto VAPID_JWK' }, 500);
  const jwk = JSON.parse(amb.vapid);

  let inviati = 0; const scaduti: string[] = [], errori: string[] = [];
  await Promise.all(dati.destinatari.map(async (d) => {
    if (!SERVIZI.test(d.endpoint)) return;
    // sul telefono va solo il nome del gruppo, mai il testo del messaggio
    const avviso = JSON.stringify({
      titolo: 'Frame Turni', testo: 'Nuovo messaggio in ' + dati.gruppo, tag: 'chat-' + dati.gruppo_id,
      url: d.tipo === 'org' ? 'index.html?chat=' + dati.gruppo_id : 'calendario.html?vista=messaggi&chat=' + dati.gruppo_id });
    try {
      const x = await prendi(d.endpoint, {
        method: 'POST', body: await cifra(avviso, d.p256dh, d.auth),
        headers: { Authorization: await firma(d.endpoint, jwk), 'Content-Encoding': 'aes128gcm',
          'Content-Type': 'application/octet-stream', TTL: '86400', Urgency: 'high' } });
      if (x.ok) inviati++;
      else if (x.status === 404 || x.status === 410) scaduti.push(d.endpoint);   // telefono non più iscritto
      else errori.push(new URL(d.endpoint).host + ' ' + x.status + ' ' + (await x.text()).slice(0, 200));
    } catch (e) { errori.push(new URL(d.endpoint).host + ' ' + String(e)); }
  }));
  if (scaduti.length) await rpc('tp_push_scaduti', { p_endpoints: scaduti });
  if (errori.length) console.error('avvisi non partiti', errori);
  return risposta({ inviati, scaduti: scaduti.length, errori });
}

// @ts-ignore: Deno c'è solo su Supabase (nelle prove sul computer si usa Node)
if (typeof Deno !== 'undefined') Deno.serve((req: Request) => gestisci(req, {
  // @ts-ignore
  url: Deno.env.get('SUPABASE_URL'), chiave: Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'), vapid: Deno.env.get('VAPID_JWK') || '' }));
