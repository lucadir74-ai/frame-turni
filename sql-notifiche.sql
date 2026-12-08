-- Frame Turni · notifiche sul telefono per i messaggi della chat
-- Da incollare UNA volta nel SQL editor di Supabase, DOPO sql-chat.sql. Si può rieseguire senza danni.
--
-- Come funziona:
--  · chi tocca «Attiva le notifiche» (calendario o pannello) registra il proprio telefono/computer nella tabella tp_push;
--  · a ogni messaggio nuovo il database chiama la funzione Supabase "chat-avvisi" (cartella supabase/functions/chat-avvisi),
--    che manda l'avviso «Nuovo messaggio in <gruppo>» tramite i server di Apple, Google, Microsoft o Mozilla;
--  · ricevono l'avviso: i ragazzi del gruppo + tutti gli organizzatori, tranne chi ha scritto. Il testo del messaggio NON va sul telefono.
-- Se la funzione "chat-avvisi" non c'è ancora o non risponde, la chat funziona lo stesso: solo, niente avviso.

create extension if not exists pg_net;

-- ---------- tabelle ----------
create table if not exists public.tp_push (
  endpoint text not null,
  tipo text not null check (tipo in ('cal', 'org')),          -- cal = calendario dei ragazzi, org = pannello degli organizzatori
  collaboratore_id uuid not null references public.tp_collaboratori(id) on delete cascade,
  sessione_id uuid references public.tp_sessioni(id) on delete cascade,   -- solo per 'cal': telefono scollegato = niente avvisi
  p256dh text not null,
  auth text not null,
  creato timestamptz not null default now(),
  aggiornato timestamptz not null default now(),
  primary key (endpoint, tipo)
);
create index if not exists tp_push_collab on public.tp_push(collaboratore_id);

-- messaggi già avvisati: lo stesso messaggio non fa suonare due volte
create table if not exists public.tp_chat_avvisati (
  messaggio_id uuid primary key references public.tp_chat_messaggi(id) on delete cascade,
  creato timestamptz not null default now()
);

alter table public.tp_push enable row level security;
alter table public.tp_chat_avvisati enable row level security;
-- gli organizzatori vedono chi ha le notifiche attive (solo lettura); nessun altro legge niente
drop policy if exists tp_push_org on public.tp_push;
create policy tp_push_org on public.tp_push for select to authenticated using (tp_sono_org());

-- ---------- controlli comuni ----------
-- si accettano solo indirizzi dei servizi di notifica veri (così la funzione non manda niente a indirizzi qualsiasi)
create or replace function public.tp_push_controlla(p_endpoint text, p_p256dh text, p_auth text)
 returns void language plpgsql immutable
 set search_path to 'public'
as $$
begin
  if p_endpoint is null or length(p_endpoint) > 1000 or p_endpoint !~ '^https://(fcm\.googleapis\.com|android\.googleapis\.com|([a-z0-9-]+\.)*push\.apple\.com|([a-z0-9-]+\.)*push\.services\.mozilla\.com|([a-z0-9-]+\.)*notify\.windows\.com)/' then
    raise exception 'Questo browser usa un servizio di notifiche che non conosciamo.';
  end if;
  if coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{80,100}=*$' or coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{16,30}=*$' then
    raise exception 'Dati della notifica non validi.';
  end if;
end $$;
revoke execute on function public.tp_push_controlla(text, text, text) from public, anon, authenticated;

-- ---------- ragazzi (calendario, con il codice di sessione) ----------
create or replace function public.tp_s_push_salva(p_sessione text, p_endpoint text, p_p256dh text, p_auth text)
 returns void language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione); v_s uuid;
begin
  perform tp_push_controlla(p_endpoint, p_p256dh, p_auth);
  select id into v_s from tp_sessioni where token_hash = tp_hash(p_sessione);
  insert into tp_push (endpoint, tipo, collaboratore_id, sessione_id, p256dh, auth)
  values (p_endpoint, 'cal', v_io, v_s, p_p256dh, p_auth)
  on conflict (endpoint, tipo) do update set collaboratore_id = excluded.collaboratore_id, sessione_id = excluded.sessione_id,
    p256dh = excluded.p256dh, auth = excluded.auth, aggiornato = now();
  -- al massimo 5 telefoni/browser per persona: i più vecchi si tolgono
  delete from tp_push where tipo = 'cal' and collaboratore_id = v_io and endpoint not in
    (select endpoint from tp_push where tipo = 'cal' and collaboratore_id = v_io order by aggiornato desc limit 5);
end $$;

create or replace function public.tp_s_push_togli(p_sessione text, p_endpoint text)
 returns void language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione);
begin
  delete from tp_push where endpoint = p_endpoint and tipo = 'cal' and collaboratore_id = v_io;
end $$;

grant execute on function public.tp_s_push_salva(text, text, text, text) to anon, authenticated;
grant execute on function public.tp_s_push_togli(text, text) to anon, authenticated;

-- ---------- organizzatori (pannello) ----------
create or replace function public.tp_org_push_salva(p_endpoint text, p_p256dh text, p_auth text)
 returns void language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_mio_id();
begin
  if not tp_sono_org() or v_io is null then raise exception 'Solo gli organizzatori.'; end if;
  perform tp_push_controlla(p_endpoint, p_p256dh, p_auth);
  insert into tp_push (endpoint, tipo, collaboratore_id, p256dh, auth)
  values (p_endpoint, 'org', v_io, p_p256dh, p_auth)
  on conflict (endpoint, tipo) do update set collaboratore_id = excluded.collaboratore_id,
    p256dh = excluded.p256dh, auth = excluded.auth, aggiornato = now();
  delete from tp_push where tipo = 'org' and collaboratore_id = v_io and endpoint not in
    (select endpoint from tp_push where tipo = 'org' and collaboratore_id = v_io order by aggiornato desc limit 5);
end $$;

create or replace function public.tp_org_push_togli(p_endpoint text)
 returns void language plpgsql volatile security definer
 set search_path to 'public'
as $$
begin
  if not tp_sono_org() then raise exception 'Solo gli organizzatori.'; end if;
  delete from tp_push where endpoint = p_endpoint and tipo = 'org' and collaboratore_id = tp_mio_id();
end $$;

revoke execute on function public.tp_org_push_salva(text, text, text) from public, anon;
revoke execute on function public.tp_org_push_togli(text) from public, anon;
grant execute on function public.tp_org_push_salva(text, text, text) to authenticated;
grant execute on function public.tp_org_push_togli(text) to authenticated;

-- telefono scollegato (dagli organizzatori o con «Non sei tu?»): le sue notifiche si tolgono
create or replace function public.tp_push_sessione_chiusa()
 returns trigger language plpgsql security definer
 set search_path to 'public'
as $$
begin
  if new.annullata and not old.annullata then delete from tp_push where sessione_id = new.id; end if;
  return new;
end $$;
revoke execute on function public.tp_push_sessione_chiusa() from public, anon, authenticated;
drop trigger if exists tp_push_sessione_chiusa on public.tp_sessioni;
create trigger tp_push_sessione_chiusa after update of annullata on public.tp_sessioni for each row execute function public.tp_push_sessione_chiusa();

-- ---------- per la funzione "chat-avvisi" (solo con la chiave di servizio, mai dalle pagine) ----------
-- a chi mandare l'avviso per un messaggio. Risponde una volta sola per messaggio (le altre volte: null),
-- e solo per messaggi di meno di 15 minuti, non cancellati, in gruppi non archiviati.
create or replace function public.tp_push_da_mandare(p_messaggio uuid)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare m record; n integer;
begin
  select k.id, k.gruppo_id, k.autore_id, g.nome into m
    from tp_chat_messaggi k join tp_chat_gruppi g on g.id = k.gruppo_id
   where k.id = p_messaggio and not k.cancellato and not g.archiviato and k.creato > now() - interval '15 minutes';
  if not found then return null; end if;
  insert into tp_chat_avvisati (messaggio_id) values (p_messaggio) on conflict do nothing;
  get diagnostics n = row_count;
  if n = 0 then return null; end if;
  return json_build_object('gruppo', m.nome, 'gruppo_id', m.gruppo_id, 'destinatari', coalesce((
    select json_agg(json_build_object('endpoint', x.endpoint, 'p256dh', x.p256dh, 'auth', x.auth, 'tipo', x.tipo))
      from (select distinct on (p.endpoint) p.endpoint, p.p256dh, p.auth, p.tipo
              from tp_push p
              join tp_collaboratori c on c.id = p.collaboratore_id and c.attivo
              left join tp_sessioni s on s.id = p.sessione_id
             where p.collaboratore_id is distinct from m.autore_id
               and ((p.tipo = 'org' and c.organizzatore)
                 or (p.tipo = 'cal' and s.id is not null and not s.annullata
                     and exists (select 1 from tp_chat_membri mm where mm.gruppo_id = m.gruppo_id and mm.collaboratore_id = p.collaboratore_id)
                     -- un organizzatore che ha le notifiche del pannello le riceve già tutte da lì: niente doppioni dal calendario
                     and not (c.organizzatore and exists (select 1 from tp_push o where o.collaboratore_id = p.collaboratore_id and o.tipo = 'org'))))
             order by p.endpoint, (p.tipo = 'org') desc) x), '[]'::json));
end $$;

-- indirizzi che il servizio di notifica dice non più validi (app cancellata, notifiche tolte…)
create or replace function public.tp_push_scaduti(p_endpoints text[])
 returns void language sql volatile security definer
 set search_path to 'public'
as $$ delete from tp_push where endpoint = any(p_endpoints) $$;

revoke execute on function public.tp_push_da_mandare(uuid) from public, anon, authenticated;
revoke execute on function public.tp_push_scaduti(text[]) from public, anon, authenticated;
grant execute on function public.tp_push_da_mandare(uuid) to service_role;
grant execute on function public.tp_push_scaduti(text[]) to service_role;

-- ---------- a ogni messaggio nuovo, chiama la funzione "chat-avvisi" ----------
-- La chiamata parte dopo il salvataggio (pg_net) e non rallenta l'invio. Se qualcosa va storto, il messaggio si salva lo stesso.
-- La chiave qui sotto è quella pubblica "anon" (la stessa di config.js): serve solo a farsi aprire la porta della funzione.
create or replace function public.tp_chat_avvisa()
 returns trigger language plpgsql security definer
 set search_path to 'public'
as $$
begin
  begin
    perform net.http_post(
      url := 'https://uqaddhbayyhudbmqixic.supabase.co/functions/v1/chat-avvisi',
      body := jsonb_build_object('messaggio', new.id),
      headers := jsonb_build_object('Content-Type', 'application/json',
        'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InVxYWRkaGJheXlodWRibXFpeGljIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODUxODE5NDAsImV4cCI6MjEwMDc1Nzk0MH0.KNW8Wo6b3l87cZWEUncaFVgnHYS_RVWx0GwX8B1rY50'),
      timeout_milliseconds := 10000);
  exception when others then
    raise warning 'Avviso del messaggio % non partito: %', new.id, sqlerrm;
  end;
  return new;
end $$;
revoke execute on function public.tp_chat_avvisa() from public, anon, authenticated;
drop trigger if exists tp_chat_avvisa on public.tp_chat_messaggi;
create trigger tp_chat_avvisa after insert on public.tp_chat_messaggi for each row execute function public.tp_chat_avvisa();

notify pgrst, 'reload schema';
