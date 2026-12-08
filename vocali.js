// Frame Turni · messaggi vocali di Fay Chat (usato da calendario.html e index.html, sql-chat-risposte-vocali.sql)
// · Registrare: Vocali.avvia({ suTempo, suLimite }) chiede il microfono e registra (al massimo 2 minuti);
//   poi .ferma() dà { audio (base64), tipo, sec } da mandare al database, .annulla() butta via.
// · Ascoltare: un solo lettore per tutta la pagina, fuori dalla lista dei messaggi: così il vocale continua
//   anche quando arrivano messaggi nuovi e la lista si ridisegna. I bottoni ▶ si riconoscono da data-vocale="ID".
const Vocali = (() => {
  const MAX = 120;
  const supportato = () => !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia && window.MediaRecorder);
  // prima l'mp4 (si sente anche su iPhone), poi webm/ogg
  function tipoMigliore(){
    if(!MediaRecorder.isTypeSupported) return '';
    for(const t of ['audio/mp4;codecs=mp4a.40.2','audio/mp4','audio/webm;codecs=opus','audio/webm','audio/ogg;codecs=opus'])
      if(MediaRecorder.isTypeSupported(t)) return t;
    return '';
  }
  const durata = s => { s=Math.max(0,Math.round(s)); return Math.floor(s/60)+':'+String(s%60).padStart(2,'0'); };

  async function avvia({ suTempo, suLimite } = {}){
    let stream;
    try{ stream = await navigator.mediaDevices.getUserMedia({ audio:{ echoCancellation:true, noiseSuppression:true } }); }
    catch(e){ throw new Error(e && e.name==='NotAllowedError'
      ? 'Il microfono è bloccato: consentilo nelle impostazioni del browser (o del telefono) e riprova.'
      : 'Non riesco ad accendere il microfono.'); }
    const scelto = tipoMigliore();
    let rec;
    try{ rec = new MediaRecorder(stream, scelto ? { mimeType:scelto, audioBitsPerSecond:32000 } : { audioBitsPerSecond:32000 }); }
    catch(e){ rec = new MediaRecorder(stream); }
    const pezzi=[]; let fine; const finito=new Promise(r=>fine=r);
    rec.ondataavailable = e => { if(e.data && e.data.size) pezzi.push(e.data); };
    rec.onstop = () => { stream.getTracks().forEach(t=>t.stop()); fine(); };
    const t0=Date.now(); let tFine=null;
    const giro=setInterval(()=>{
      const s=(Date.now()-t0)/1000; if(suTempo) suTempo(durata(s));
      if(s>=MAX){ clearInterval(giro); if(suLimite) suLimite(); }
    }, 250);
    rec.start(1000);
    const chiudi = async () => { clearInterval(giro); if(tFine===null) tFine=Date.now(); if(rec.state!=='inactive') rec.stop(); await finito; };
    return {
      async ferma(){
        await chiudi();
        const sec=Math.min(MAX, Math.max(1, Math.round((tFine-t0)/1000)));
        const tipo=String(rec.mimeType || scelto || (pezzi[0]&&pezzi[0].type) || 'audio/webm').toLowerCase().replace(/\s+/g,'');
        const blob=new Blob(pezzi, { type:tipo });
        if(blob.size<100) throw new Error('Il vocale è vuoto: tieni il telefono vicino e riprova.');
        if((tFine-t0)<800) throw new Error('Il vocale è troppo corto.');
        const audio = await new Promise((ok,ko)=>{ const r=new FileReader(); r.onload=()=>ok(String(r.result).split(',')[1]||''); r.onerror=ko; r.readAsDataURL(blob); });
        return { audio, tipo, sec };
      },
      annulla(){ chiudi(); }
    };
  }

  // ---------- ascolto ----------
  // mezzo secondo di silenzio: suonato subito al tocco "sblocca" il lettore su iPhone, che sennò rifiuta il play dopo l'attesa del download
  const MUTO='data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=';
  let el=null, attivo=null; const cache={};
  function lettore(){
    if(el) return el;
    el=new Audio(); el.preload='auto';
    el.addEventListener('timeupdate', aggiornaBottoni);
    el.addEventListener('ended', ()=>{ attivo=null; aggiornaBottoni(); });
    el.addEventListener('pause', aggiornaBottoni);
    el.addEventListener('play', aggiornaBottoni);
    return el;
  }
  const inCorso = id => attivo===id && el && !el.paused;
  // il testo del bottone: ▶ 0:12 a riposo, ⏸ 0:05 mentre suona (tempo che manca)
  function etichetta(id, sec){
    if(attivo===id && el){
      const tot = isFinite(el.duration) && el.duration>0 ? el.duration : sec;
      return (el.paused ? '▶ ' : '⏸ ') + durata(Math.max(0, tot-el.currentTime));
    }
    return '▶ '+durata(sec);
  }
  function aggiornaBottoni(){
    document.querySelectorAll('[data-vocale]').forEach(b=>{
      b.textContent = (b.dataset.carico==='1' && attivo!==b.dataset.vocale) ? '…' : etichetta(b.dataset.vocale, Number(b.dataset.sec)||0);
      b.classList.toggle('suona', inCorso(b.dataset.vocale));
    });
  }
  // bottone da mettere nel messaggio
  const bottone = (id, sec) => `<button type="button" class="vocale" data-vocale="${id}" data-sec="${sec||0}" onclick="Vocali.tocca(this)">${etichetta(id, sec||0)}</button>`;
  // carica(id) → Promise<{ tipo, audio }> dal database; avviso(testo) per gli errori
  let carica=null, avviso=null;
  function imposta(c, a){ carica=c; avviso=a; }
  async function tocca(b){
    const id=b.dataset.vocale, a=lettore();
    if(attivo===id){ if(a.paused) a.play().catch(()=>{}); else a.pause(); return; }
    a.pause(); attivo=null;
    if(!cache[id]){
      a.src=MUTO; a.play().catch(()=>{});          // sblocco per iPhone, dentro il tocco
      b.dataset.carico='1'; aggiornaBottoni();
      try{
        const r = await carica(id);
        const bin=atob(r.audio), u=new Uint8Array(bin.length); for(let i=0;i<bin.length;i++) u[i]=bin.charCodeAt(i);
        cache[id]=URL.createObjectURL(new Blob([u], { type:r.tipo }));
      }catch(e){ delete b.dataset.carico; aggiornaBottoni(); if(avviso) avviso((e&&e.message)||'Non riesco a scaricare il vocale.', true); return; }
      delete b.dataset.carico;
    }
    attivo=id; a.src=cache[id];
    try{ await a.play(); }
    catch(e){ attivo=null; if(avviso) avviso('Questo dispositivo non riesce a riprodurre il vocale.', true); }
    aggiornaBottoni();
  }
  // icona del microfono disegnata (uguale su tutti i telefoni, prende il colore del testo intorno)
  const icona = (px=22) => `<svg class="icona-mic" width="${px}" height="${px}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="display:block"><rect x="8.5" y="2.5" width="7" height="12" rx="3.5" fill="currentColor" stroke="none"/><path d="M5 11a7 7 0 0 0 14 0"/><path d="M12 18v3.5"/><path d="M8.5 21.5h7"/></svg>`;
  return { supportato, avvia, bottone, tocca, imposta, durata, icona, MAX };
})();
