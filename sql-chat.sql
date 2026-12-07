-- Frame Turni · chat interna (gruppi di collaboratori, solo testo e link)
-- Da incollare UNA volta nel SQL editor di Supabase, DOPO sql-accesso-personale.sql. Si può rieseguire senza danni.
--
-- · Gli organizzatori creano i gruppi dal pannello (scheda Messaggi), scelgono chi c'è dentro e scrivono.
--   Leggono e scrivono direttamente sulle tabelle (regole di accesso: solo organizzatori).
-- · I collaboratori usano la scheda Messaggi del calendario: vedono SOLO i gruppi in cui sono,
--   passando dalle funzioni tp_s_chat_*, che controllano il codice di sessione del telefono.
-- · Un gruppo può essere "solo avvisi": lì scrivono solo gli organizzatori (es. info sulle piscine).
-- · Dei colleghi si vede solo il nome: niente telefoni né email.

-- ---------- tabelle ----------
create table if not exists public.tp_chat_gruppi (
  id uuid primary key default gen_random_uuid(),
  nome text not null check (length(btrim(nome)) between 1 and 60),
  descrizione text check (descrizione is null or length(descrizione) <= 500),
  solo_org boolean not null default false,
  archiviato boolean not null default false,
  creato timestamptz not null default now(),
  creato_da uuid
);

create table if not exists public.tp_chat_membri (
  gruppo_id uuid not null references public.tp_chat_gruppi(id) on delete cascade,
  collaboratore_id uuid not null references public.tp_collaboratori(id) on delete cascade,
  aggiunto timestamptz not null default now(),
  letto_il timestamptz not null default now(),
  primary key (gruppo_id, collaboratore_id)
);
create index if not exists tp_chat_membri_collab on public.tp_chat_membri(collaboratore_id);

create table if not exists public.tp_chat_messaggi (
  id uuid primary key default gen_random_uuid(),
  gruppo_id uuid not null references public.tp_chat_gruppi(id) on delete cascade,
  autore_id uuid references public.tp_collaboratori(id) on delete set null,
  testo text not null check (length(btrim(testo)) between 1 and 2000),
  creato timestamptz not null default now(),
  cancellato boolean not null default false
);
create index if not exists tp_chat_messaggi_gruppo on public.tp_chat_messaggi(gruppo_id, creato desc);

-- chi scrive dal pannello firma con il proprio nome (non si può scrivere a nome di un altro); l'ora la mette il database
create or replace function public.tp_chat_firma()
 returns trigger language plpgsql security definer
 set search_path to 'public'
as $$
begin
  if tg_op = 'INSERT' then
    new.autore_id := coalesce(tp_mio_id(), new.autore_id);
    new.creato := now();
  else
    -- in modifica si può solo cancellare: testo, autore e ora restano quelli
    new.testo := old.testo; new.autore_id := old.autore_id; new.creato := old.creato; new.gruppo_id := old.gruppo_id;
  end if;
  return new;
end $$;
drop trigger if exists tp_chat_firma on public.tp_chat_messaggi;
create trigger tp_chat_firma before insert or update on public.tp_chat_messaggi for each row execute function public.tp_chat_firma();
revoke execute on function public.tp_chat_firma() from public, anon, authenticated;

-- solo gli organizzatori, dal pannello
alter table public.tp_chat_gruppi enable row level security;
alter table public.tp_chat_membri enable row level security;
alter table public.tp_chat_messaggi enable row level security;
drop policy if exists tp_chat_gruppi_org on public.tp_chat_gruppi;
create policy tp_chat_gruppi_org on public.tp_chat_gruppi for all to authenticated using (tp_sono_org()) with check (tp_sono_org());
drop policy if exists tp_chat_membri_org on public.tp_chat_membri;
create policy tp_chat_membri_org on public.tp_chat_membri for all to authenticated using (tp_sono_org()) with check (tp_sono_org());
drop policy if exists tp_chat_messaggi_org on public.tp_chat_messaggi;
create policy tp_chat_messaggi_org on public.tp_chat_messaggi for all to authenticated using (tp_sono_org()) with check (tp_sono_org());

-- ---------- per i collaboratori (calendario) ----------
-- un messaggio come lo vede il calendario: il testo dei cancellati non esce
create or replace function public.tp_chat_json(m public.tp_chat_messaggi, p_io uuid)
 returns json language sql stable security definer
 set search_path to 'public'
as $$
  select json_build_object('id', m.id, 'creato', m.creato, 'cancellato', m.cancellato,
    'testo', case when m.cancellato then null else m.testo end,
    'autore', coalesce((select c.nome from tp_collaboratori c where c.id = m.autore_id), 'Organizzatori'),
    'org', coalesce((select c.organizzatore from tp_collaboratori c where c.id = m.autore_id), true),
    'mio', m.autore_id = p_io)
$$;
revoke execute on function public.tp_chat_json(public.tp_chat_messaggi, uuid) from public, anon, authenticated;

create or replace function public.tp_chat_membro(p_io uuid, p_gruppo uuid)
 returns boolean language sql stable security definer
 set search_path to 'public'
as $$
  select exists (select 1 from tp_chat_membri m join tp_chat_gruppi g on g.id = m.gruppo_id
                  where m.gruppo_id = p_gruppo and m.collaboratore_id = p_io and not g.archiviato)
$$;
revoke execute on function public.tp_chat_membro(uuid, uuid) from public, anon, authenticated;

-- i miei gruppi, con l'ultimo messaggio e quanti non ho ancora letto
create or replace function public.tp_s_chat_gruppi(p_sessione text)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione);
begin
  return coalesce((select json_agg(x.j order by x.ultimo desc nulls last, x.nome) from (
    select g.nome, (select max(k.creato) from tp_chat_messaggi k where k.gruppo_id = g.id) as ultimo,
      json_build_object('id', g.id, 'nome', g.nome, 'descrizione', g.descrizione, 'solo_org', g.solo_org,
        'non_letti', (select count(*) from tp_chat_messaggi k where k.gruppo_id = g.id and not k.cancellato
                         and k.creato > m.letto_il and k.autore_id is distinct from v_io),
        'ultimo', (select tp_chat_json(k, v_io) from tp_chat_messaggi k where k.gruppo_id = g.id order by k.creato desc limit 1)) as j
      from tp_chat_membri m join tp_chat_gruppi g on g.id = m.gruppo_id
     where m.collaboratore_id = v_io and not g.archiviato) x), '[]'::json);
end $$;

-- quanti messaggi non letti in tutto (per il numerino sulla scheda Messaggi)
create or replace function public.tp_s_chat_non_letti(p_sessione text)
 returns integer language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione);
begin
  return (select count(*) from tp_chat_membri m join tp_chat_gruppi g on g.id = m.gruppo_id and not g.archiviato
            join tp_chat_messaggi k on k.gruppo_id = m.gruppo_id and k.creato > m.letto_il and not k.cancellato
                                   and k.autore_id is distinct from v_io
           where m.collaboratore_id = v_io);
end $$;

-- messaggi di un gruppo: gli ultimi 50 (p_prima = per caricare quelli più vecchi, p_dopo = solo i nuovi arrivati)
-- leggendo gli ultimi, il gruppo risulta letto
create or replace function public.tp_s_chat_messaggi(p_sessione text, p_gruppo uuid, p_prima timestamptz default null, p_dopo timestamptz default null)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione); v_g record;
begin
  if not tp_chat_membro(v_io, p_gruppo) then raise exception 'Non fai parte di questo gruppo.'; end if;
  select id, nome, descrizione, solo_org into v_g from tp_chat_gruppi where id = p_gruppo;
  if p_prima is null then update tp_chat_membri set letto_il = now() where gruppo_id = p_gruppo and collaboratore_id = v_io; end if;
  return json_build_object(
    'gruppo', json_build_object('id', v_g.id, 'nome', v_g.nome, 'descrizione', v_g.descrizione, 'solo_org', v_g.solo_org,
      'puoi_scrivere', not v_g.solo_org or coalesce((select organizzatore from tp_collaboratori where id = v_io), false),
      'membri', (select json_agg(c.nome order by c.nome) from tp_chat_membri m join tp_collaboratori c on c.id = m.collaboratore_id
                  where m.gruppo_id = p_gruppo and c.attivo)),
    'messaggi', coalesce((select json_agg(tp_chat_json(x.m, v_io) order by x.creato) from (
        select k as m, k.creato from tp_chat_messaggi k
         where k.gruppo_id = p_gruppo
           and (p_prima is null or k.creato < p_prima)
           and (p_dopo is null or k.creato > p_dopo)
         order by k.creato desc limit 50) x), '[]'::json),
    'altri', (select count(*) > 50 from (select 1 from tp_chat_messaggi k where k.gruppo_id = p_gruppo
                and (p_prima is null or k.creato < p_prima) and (p_dopo is null or k.creato > p_dopo) limit 51) y));
end $$;

create or replace function public.tp_s_chat_scrivi(p_sessione text, p_gruppo uuid, p_testo text)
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
  insert into tp_chat_messaggi (gruppo_id, autore_id, testo) values (p_gruppo, v_io, v_t) returning * into m;
  update tp_chat_membri set letto_il = now() where gruppo_id = p_gruppo and collaboratore_id = v_io;
  return tp_chat_json(m, v_io);
end $$;

-- si possono cancellare solo i propri messaggi
create or replace function public.tp_s_chat_cancella(p_sessione text, p_messaggio uuid)
 returns void language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v_io uuid := tp_sessione_collab(p_sessione);
begin
  update tp_chat_messaggi set cancellato = true where id = p_messaggio and autore_id = v_io;
  if not found then raise exception 'Puoi cancellare solo i tuoi messaggi.'; end if;
end $$;

grant execute on function public.tp_s_chat_gruppi(text) to anon, authenticated;
grant execute on function public.tp_s_chat_non_letti(text) to anon, authenticated;
grant execute on function public.tp_s_chat_messaggi(text, uuid, timestamptz, timestamptz) to anon, authenticated;
grant execute on function public.tp_s_chat_scrivi(text, uuid, text) to anon, authenticated;
grant execute on function public.tp_s_chat_cancella(text, uuid) to anon, authenticated;

notify pgrst, 'reload schema';
