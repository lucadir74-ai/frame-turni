-- Frame Turni · Fay Chat: rispondere a un messaggio e messaggi vocali
-- Da incollare UNA volta nel SQL editor di Supabase, DOPO sql-chat.sql (e sql-notifiche.sql, se c'è). Si può rieseguire senza danni.
--
-- · Rispondere: ogni messaggio può citare un messaggio precedente dello stesso gruppo (colonna risposta_a).
--   Se il messaggio citato viene cancellato, la citazione mostra "Messaggio cancellato".
-- · Vocali: si registrano dal telefono o dal computer, al massimo 2 minuti. L'audio sta in una tabella a parte
--   (tp_chat_audio) e si scarica solo quando qualcuno preme ▶: la lista dei messaggi resta leggera.
--   Lo ascolta solo chi è nel gruppo (e gli organizzatori). Cancellando il messaggio, l'audio si cancella davvero.
--   Il testo del messaggio vocale è "🎤 Messaggio vocale": così l'anteprima nella lista dei gruppi e gli avvisi funzionano come prima.

-- ---------- colonne e tabella ----------
alter table public.tp_chat_messaggi add column if not exists risposta_a uuid references public.tp_chat_messaggi(id) on delete set null;
alter table public.tp_chat_messaggi add column if not exists audio_sec integer check (audio_sec is null or audio_sec between 1 and 130);

create table if not exists public.tp_chat_audio (
  messaggio_id uuid primary key references public.tp_chat_messaggi(id) on delete cascade,
  tipo text not null check (tipo ~ '^audio/[a-z0-9.+-]+(;.*)?$' and length(tipo) <= 80),
  dati bytea not null check (octet_length(dati) between 100 and 1500000)
);

-- nessuno la legge da fuori: l'audio passa solo dalle funzioni qui sotto
alter table public.tp_chat_audio enable row level security;

-- firma: oltre a testo, autore e ora, in modifica non cambiano neanche risposta e durata;
-- la risposta deve essere a un messaggio dello stesso gruppo (altrimenti si toglie)
create or replace function public.tp_chat_firma()
 returns trigger language plpgsql security definer
 set search_path to 'public'
as $$
begin
  if tg_op = 'INSERT' then
    new.autore_id := coalesce(tp_mio_id(), new.autore_id);
    new.creato := now();
    if new.risposta_a is not null and not exists (select 1 from tp_chat_messaggi where id = new.risposta_a and gruppo_id = new.gruppo_id) then
      new.risposta_a := null;
    end if;
  else
    -- in modifica si può solo cancellare: testo, autore, ora, risposta e durata restano quelli
    new.testo := old.testo; new.autore_id := old.autore_id; new.creato := old.creato; new.gruppo_id := old.gruppo_id;
    new.risposta_a := old.risposta_a; new.audio_sec := old.audio_sec;
  end if;
  return new;
end $$;
revoke execute on function public.tp_chat_firma() from public, anon, authenticated;

-- messaggio cancellato: l'audio non serve più e si toglie (privacy e spazio)
create or replace function public.tp_chat_togli_audio()
 returns trigger language plpgsql security definer
 set search_path to 'public'
as $$
begin
  if new.cancellato and not old.cancellato then delete from tp_chat_audio where messaggio_id = new.id; end if;
  return null;
end $$;
revoke execute on function public.tp_chat_togli_audio() from public, anon, authenticated;
drop trigger if exists tp_chat_togli_audio on public.tp_chat_messaggi;
create trigger tp_chat_togli_audio after update of cancellato on public.tp_chat_messaggi for each row execute function public.tp_chat_togli_audio();

-- ---------- il messaggio come lo vede il calendario: ora con risposta e vocale ----------
create or replace function public.tp_chat_json(m public.tp_chat_messaggi, p_io uuid)
 returns json language sql stable security definer
 set search_path to 'public'
as $$
  select json_build_object('id', m.id, 'creato', m.creato, 'cancellato', m.cancellato,
    'testo', case when m.cancellato then null else m.testo end,
    'autore', coalesce((select c.nome from tp_collaboratori c where c.id = m.autore_id), 'Organizzatori'),
    'org', coalesce((select c.organizzatore from tp_collaboratori c where c.id = m.autore_id), true),
    'mio', m.autore_id = p_io,
    'audio_sec', case when m.cancellato then null else m.audio_sec end,
    'risposta', (select json_build_object('id', r.id, 'cancellato', r.cancellato,
                   'testo', case when r.cancellato then null else left(r.testo, 160) end,
                   'audio', r.audio_sec is not null,
                   'autore', coalesce((select c.nome from tp_collaboratori c where c.id = r.autore_id), 'Organizzatori'))
                   from tp_chat_messaggi r where r.id = m.risposta_a))
$$;
revoke execute on function public.tp_chat_json(public.tp_chat_messaggi, uuid) from public, anon, authenticated;

-- ---------- scrivere (calendario): come prima, più la risposta ----------
-- la vecchia versione a 3 campi si toglie, sennò il database non saprebbe quale usare
drop function if exists public.tp_s_chat_scrivi(text, uuid, text);
create or replace function public.tp_s_chat_scrivi(p_sessione text, p_gruppo uuid, p_testo text, p_risposta uuid default null)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione); v_t text := btrim(coalesce(p_testo, '')); m tp_chat_messaggi;
begin
  if not tp_chat_membro(v_io, p_gruppo) then raise exception 'Non fai parte di questo gruppo.'; end if;
  if (select solo_org from tp_chat_gruppi where id = p_gruppo)
     and not coalesce((select organizzatore from tp_collaboratori where id = v_io), false) then
    raise exception 'In questo gruppo scrivono solo gli organizzatori.';
  end if;
  if v_t = '' then raise exception 'Il messaggio è vuoto.'; end if;
  if length(v_t) > 2000 then raise exception 'Il messaggio è troppo lungo (massimo 2000 caratteri).'; end if;
  -- freno: al massimo 20 messaggi al minuto per persona
  if (select count(*) from tp_chat_messaggi where autore_id = v_io and creato > now() - interval '1 minute') >= 20 then
    raise exception 'Stai scrivendo troppo in fretta: aspetta un momento.';
  end if;
  insert into tp_chat_messaggi (gruppo_id, autore_id, testo, risposta_a) values (p_gruppo, v_io, v_t, p_risposta) returning * into m;
  update tp_chat_membri set letto_il = now() where gruppo_id = p_gruppo and collaboratore_id = v_io;
  return tp_chat_json(m, v_io);
end $$;

-- ---------- vocali ----------
-- parte comune (non chiamabile da fuori): controlla l'audio e salva messaggio + audio
create or replace function public.tp_chat_salva_vocale(p_io uuid, p_gruppo uuid, p_audio text, p_tipo text, p_sec integer, p_risposta uuid)
 returns public.tp_chat_messaggi language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_dati bytea; m tp_chat_messaggi;
begin
  if p_sec is null or p_sec < 1 then raise exception 'Il vocale è troppo corto.'; end if;
  if p_sec > 125 then raise exception 'Il vocale è troppo lungo (massimo 2 minuti).'; end if;
  begin
    v_dati := decode(coalesce(p_audio, ''), 'base64');
  exception when others then
    raise exception 'Il vocale non è arrivato bene: riprova.';
  end;
  if octet_length(v_dati) < 100 then raise exception 'Il vocale è vuoto: riprova.'; end if;
  if octet_length(v_dati) > 1500000 then raise exception 'Il vocale è troppo grande: registralo più corto.'; end if;
  if coalesce(p_tipo, '') !~ '^audio/[a-z0-9.+-]+(;.*)?$' or length(p_tipo) > 80 then raise exception 'Formato audio non riconosciuto.'; end if;
  if (select count(*) from tp_chat_messaggi where autore_id = p_io and creato > now() - interval '1 minute') >= 20 then
    raise exception 'Stai scrivendo troppo in fretta: aspetta un momento.';
  end if;
  insert into tp_chat_messaggi (gruppo_id, autore_id, testo, risposta_a, audio_sec)
  values (p_gruppo, p_io, '🎤 Messaggio vocale', p_risposta, least(p_sec, 120)) returning * into m;
  insert into tp_chat_audio (messaggio_id, tipo, dati) values (m.id, p_tipo, v_dati);
  return m;
end $$;
revoke execute on function public.tp_chat_salva_vocale(uuid, uuid, text, text, integer, uuid) from public, anon, authenticated;

-- vocale dal calendario (p_audio = file audio in base64)
create or replace function public.tp_s_chat_vocale(p_sessione text, p_gruppo uuid, p_audio text, p_tipo text, p_sec integer, p_risposta uuid default null)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione); m tp_chat_messaggi;
begin
  if not tp_chat_membro(v_io, p_gruppo) then raise exception 'Non fai parte di questo gruppo.'; end if;
  if (select solo_org from tp_chat_gruppi where id = p_gruppo)
     and not coalesce((select organizzatore from tp_collaboratori where id = v_io), false) then
    raise exception 'In questo gruppo scrivono solo gli organizzatori.';
  end if;
  m := tp_chat_salva_vocale(v_io, p_gruppo, p_audio, p_tipo, p_sec, p_risposta);
  update tp_chat_membri set letto_il = now() where gruppo_id = p_gruppo and collaboratore_id = v_io;
  return tp_chat_json(m, v_io);
end $$;

-- ascoltare un vocale dal calendario: solo se sei nel gruppo
create or replace function public.tp_s_chat_audio(p_sessione text, p_messaggio uuid)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione); a record;
begin
  select x.tipo, x.dati, k.gruppo_id into a
    from tp_chat_audio x join tp_chat_messaggi k on k.id = x.messaggio_id and not k.cancellato
   where x.messaggio_id = p_messaggio;
  if not found or not tp_chat_membro(v_io, a.gruppo_id) then raise exception 'Vocale non disponibile.'; end if;
  return json_build_object('tipo', a.tipo, 'audio', translate(encode(a.dati, 'base64'), E'\n', ''));
end $$;

-- vocale e ascolto dal pannello (organizzatori)
create or replace function public.tp_org_chat_vocale(p_gruppo uuid, p_audio text, p_tipo text, p_sec integer, p_risposta uuid default null)
 returns uuid language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare m tp_chat_messaggi;
begin
  if not tp_sono_org() then raise exception 'Solo gli organizzatori.'; end if;
  if not exists (select 1 from tp_chat_gruppi where id = p_gruppo) then raise exception 'Gruppo non trovato.'; end if;
  m := tp_chat_salva_vocale(tp_mio_id(), p_gruppo, p_audio, p_tipo, p_sec, p_risposta);
  return m.id;
end $$;

create or replace function public.tp_org_chat_audio(p_messaggio uuid)
 returns json language plpgsql stable security definer
 set search_path to 'public'
as $$
declare a record;
begin
  if not tp_sono_org() then raise exception 'Solo gli organizzatori.'; end if;
  select x.tipo, x.dati into a from tp_chat_audio x where x.messaggio_id = p_messaggio;
  if not found then raise exception 'Vocale non disponibile.'; end if;
  return json_build_object('tipo', a.tipo, 'audio', translate(encode(a.dati, 'base64'), E'\n', ''));
end $$;

grant execute on function public.tp_s_chat_scrivi(text, uuid, text, uuid) to anon, authenticated;
grant execute on function public.tp_s_chat_vocale(text, uuid, text, text, integer, uuid) to anon, authenticated;
grant execute on function public.tp_s_chat_audio(text, uuid) to anon, authenticated;
revoke execute on function public.tp_org_chat_vocale(uuid, text, text, integer, uuid) from public, anon;
revoke execute on function public.tp_org_chat_audio(uuid) from public, anon;
grant execute on function public.tp_org_chat_vocale(uuid, text, text, integer, uuid) to authenticated;
grant execute on function public.tp_org_chat_audio(uuid) to authenticated;

notify pgrst, 'reload schema';
