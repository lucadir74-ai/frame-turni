-- Frame Turni · accesso personale dei collaboratori (FASE 1: si aggiunge, non si toglie niente)
-- Da incollare UNA volta nel SQL editor di Supabase. Si può rieseguire senza danni.
--
-- Perché: oggi il calendario riconosce un collaboratore solo da nome, telefono ed email.
-- Chi conosce i dati di un collega può entrare come lui.
-- Da qui in poi ogni telefono ha un suo "codice di sessione" segreto, che il database controlla a ogni richiesta:
--  · chi è già collegato oggi riceve il codice da solo all'apertura del calendario (periodo di passaggio);
--  · chi è nuovo lo riceve quando si iscrive;
--  · chi cambia telefono lo riceve aprendo il link personale che l'organizzatore gli manda su WhatsApp
--    (pannello → Collaboratori → Accesso). Il link vale 14 giorni e si può aprire al massimo 3 volte (es. Safari + icona sulla Home).
-- Le funzioni di sempre (tp_pub_*) restano come sono: le nuove (tp_s_*) controllano il codice e poi chiamano quelle.
-- Finché non si esegue sql-accesso-solo-link.sql il vecchio modo funziona ancora: niente si rompe.

-- ---------- tabelle ----------
create table if not exists public.tp_accessi (
  id uuid primary key default gen_random_uuid(),
  collaboratore_id uuid not null references public.tp_collaboratori(id) on delete cascade,
  codice_hash text not null unique,
  creato timestamptz not null default now(),
  creato_da uuid,
  usi integer not null default 0,
  ultimo_uso timestamptz,
  annullato boolean not null default false
);
create index if not exists tp_accessi_collab on public.tp_accessi(collaboratore_id);

create table if not exists public.tp_sessioni (
  id uuid primary key default gen_random_uuid(),
  collaboratore_id uuid not null references public.tp_collaboratori(id) on delete cascade,
  token_hash text not null unique,
  origine text not null,              -- 'link', 'iscrizione', 'passaggio'
  accesso_id uuid references public.tp_accessi(id) on delete set null,
  creata timestamptz not null default now(),
  ultimo_uso timestamptz not null default now(),
  annullata boolean not null default false
);
create index if not exists tp_sessioni_collab on public.tp_sessioni(collaboratore_id);

create table if not exists public.tp_impostazioni (
  chiave text primary key,
  valore text not null
);
insert into public.tp_impostazioni (chiave, valore) values ('accesso_vecchio', 'si') on conflict (chiave) do nothing;

-- nessuno le legge da fuori: solo gli organizzatori (per vedere chi è collegato), e solo in lettura
alter table public.tp_accessi enable row level security;
alter table public.tp_sessioni enable row level security;
alter table public.tp_impostazioni enable row level security;
drop policy if exists tp_accessi_org on public.tp_accessi;
create policy tp_accessi_org on public.tp_accessi for select to authenticated using (tp_sono_org());
drop policy if exists tp_sessioni_org on public.tp_sessioni;
create policy tp_sessioni_org on public.tp_sessioni for select to authenticated using (tp_sono_org());
drop policy if exists tp_impostazioni_org on public.tp_impostazioni;
create policy tp_impostazioni_org on public.tp_impostazioni for select to authenticated using (tp_sono_org());

-- ---------- funzioni interne (non chiamabili da fuori) ----------
create or replace function public.tp_hash(p text)
 returns text language sql immutable
 set search_path to 'public'
as $$ select encode(sha256(convert_to(coalesce(p, ''), 'UTF8')), 'hex') $$;

create or replace function public.tp_nuovo_segreto()
 returns text language sql volatile
 set search_path to 'public'
as $$ select replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '') $$;

create or replace function public.tp_accesso_vecchio()
 returns boolean language sql stable security definer
 set search_path to 'public'
as $$ select coalesce((select valore = 'si' from tp_impostazioni where chiave = 'accesso_vecchio'), true) $$;

create or replace function public.tp_crea_sessione(p_collab uuid, p_origine text, p_accesso uuid default null)
 returns text language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v text := tp_nuovo_segreto();
begin
  insert into tp_sessioni (collaboratore_id, token_hash, origine, accesso_id) values (p_collab, tp_hash(v), p_origine, p_accesso);
  return v;
end $$;

-- dal codice di sessione al collaboratore; se non vale più, errore che la pagina riconosce ("Accesso non valido…")
create or replace function public.tp_sessione_collab(p_sessione text)
 returns uuid language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v record;
begin
  if p_sessione is null or length(p_sessione) < 40 then
    raise exception 'Accesso non valido: chiedi agli organizzatori il tuo link personale.';
  end if;
  select s.id, s.collaboratore_id, s.ultimo_uso into v
    from tp_sessioni s join tp_collaboratori c on c.id = s.collaboratore_id and c.attivo
   where s.token_hash = tp_hash(p_sessione) and not s.annullata;
  if not found then
    raise exception 'Accesso non valido: chiedi agli organizzatori il tuo link personale.';
  end if;
  -- l'ora dell'ultimo uso serve agli organizzatori ("collegato, visto il …"): basta aggiornarla ogni tanto
  if v.ultimo_uso < now() - interval '10 minutes' then
    update tp_sessioni set ultimo_uso = now() where id = v.id;
  end if;
  return v.collaboratore_id;
end $$;

revoke execute on function public.tp_nuovo_segreto() from public, anon, authenticated;
revoke execute on function public.tp_crea_sessione(uuid, text, uuid) from public, anon, authenticated;
revoke execute on function public.tp_sessione_collab(text) from public, anon, authenticated;

-- ---------- entrare ----------
-- con il link personale (calendario.html#a=CODICE)
create or replace function public.tp_s_entra(p_codice text)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare a record;
begin
  select x.id, x.collaboratore_id, c.nome into a
    from tp_accessi x join tp_collaboratori c on c.id = x.collaboratore_id and c.attivo
   where x.codice_hash = tp_hash(p_codice) and length(coalesce(p_codice, '')) >= 40
     and not x.annullato and x.creato > now() - interval '14 days' and x.usi < 3
   for update of x;
  if not found then
    raise exception 'Questo link non è più valido: chiedi agli organizzatori quello nuovo.';
  end if;
  update tp_accessi set usi = usi + 1, ultimo_uso = now() where id = a.id;
  return json_build_object('sessione', tp_crea_sessione(a.collaboratore_id, 'link', a.id), 'id', a.collaboratore_id, 'nome', a.nome);
end $$;

-- periodo di passaggio: chi ha già il calendario aperto su questo telefono riceve il codice da solo
create or replace function public.tp_s_passaggio(p_collab uuid)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare r record;
begin
  if not tp_accesso_vecchio() then
    raise exception 'Accesso non valido: chiedi agli organizzatori il tuo link personale.';
  end if;
  select id, nome into r from tp_collaboratori where id = p_collab and attivo;
  if not found then
    raise exception 'Accesso non valido: chiedi agli organizzatori il tuo link personale.';
  end if;
  return json_build_object('sessione', tp_crea_sessione(r.id, 'passaggio'), 'id', r.id, 'nome', r.nome);
end $$;

-- iscrizione: i nuovi entrano subito; chi è già in elenco entra così solo durante il passaggio
create or replace function public.tp_s_iscrivi(p_nome text, p_telefono text, p_email text, p_ruolo text, p_auto boolean)
 returns json language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v json; v_id uuid;
begin
  v := tp_pub_iscrivi(p_nome, p_telefono, p_email, p_ruolo, p_auto);
  v_id := (v->>'id')::uuid;
  if coalesce((v->>'esistente')::boolean, false) and not tp_accesso_vecchio() then
    raise exception 'Risulti già iscritto: per entrare chiedi agli organizzatori il tuo link personale.';
  end if;
  return json_build_object('sessione', tp_crea_sessione(v_id, 'iscrizione'), 'id', v_id, 'nome', v->>'nome',
                           'esistente', coalesce((v->>'esistente')::boolean, false));
end $$;

-- "Esci" sul telefono: il codice di quel telefono smette di valere
create or replace function public.tp_s_esci(p_sessione text)
 returns void language sql volatile security definer
 set search_path to 'public'
as $$ update tp_sessioni set annullata = true where token_hash = tp_hash(p_sessione) $$;

-- ---------- le funzioni di sempre, ma con il codice di sessione ----------
create or replace function public.tp_s_calendario(p_sessione text)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_calendario(tp_sessione_collab(p_sessione)); end $$;

create or replace function public.tp_s_squadre(p_sessione text)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_squadre(tp_sessione_collab(p_sessione)); end $$;

create or replace function public.tp_s_inc_miei(p_sessione text)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_miei(tp_sessione_collab(p_sessione)); end $$;

create or replace function public.tp_s_profilo(p_sessione text)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_profilo(tp_sessione_collab(p_sessione)); end $$;

create or replace function public.tp_s_salva_profilo(p_sessione text, p_telefono text, p_email text, p_ruolo text, p_auto boolean)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_salva_profilo(tp_sessione_collab(p_sessione), p_telefono, p_email, p_ruolo, p_auto); end $$;

create or replace function public.tp_s_risposta(p_sessione text, p_turno uuid, p_si boolean)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_risposta(tp_sessione_collab(p_sessione), p_turno, p_si); end $$;

create or replace function public.tp_s_candidatura(p_sessione text, p_turno uuid, p_si boolean)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_candidatura(tp_sessione_collab(p_sessione), p_turno, p_si); end $$;

create or replace function public.tp_s_candida_molti(p_sessione text, p_turni uuid[])
 returns integer language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_candida_molti(tp_sessione_collab(p_sessione), p_turni); end $$;

create or replace function public.tp_s_inc_leggi(p_sessione text, p_turno uuid)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_leggi(tp_sessione_collab(p_sessione), p_turno); end $$;

create or replace function public.tp_s_inc_salva(p_sessione text, p_turno uuid, p_cash numeric, p_pos numeric, p_perc numeric,
                                                 p_perc_metodo text, p_spese json, p_compensi json)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_salva(tp_sessione_collab(p_sessione), p_turno, p_cash, p_pos, p_perc, p_perc_metodo, p_spese, p_compensi); end $$;

grant execute on function public.tp_s_entra(text) to anon, authenticated;
grant execute on function public.tp_s_passaggio(uuid) to anon, authenticated;
grant execute on function public.tp_s_iscrivi(text, text, text, text, boolean) to anon, authenticated;
grant execute on function public.tp_s_esci(text) to anon, authenticated;
grant execute on function public.tp_s_calendario(text) to anon, authenticated;
grant execute on function public.tp_s_squadre(text) to anon, authenticated;
grant execute on function public.tp_s_inc_miei(text) to anon, authenticated;
grant execute on function public.tp_s_profilo(text) to anon, authenticated;
grant execute on function public.tp_s_salva_profilo(text, text, text, text, boolean) to anon, authenticated;
grant execute on function public.tp_s_risposta(text, uuid, boolean) to anon, authenticated;
grant execute on function public.tp_s_candidatura(text, uuid, boolean) to anon, authenticated;
grant execute on function public.tp_s_candida_molti(text, uuid[]) to anon, authenticated;
grant execute on function public.tp_s_inc_leggi(text, uuid) to anon, authenticated;
grant execute on function public.tp_s_inc_salva(text, uuid, numeric, numeric, numeric, text, json, json) to anon, authenticated;

-- ---------- per gli organizzatori (pannello) ----------
-- nuovo link personale: quello vecchio non ancora usato smette di valere. I telefoni già collegati restano collegati.
create or replace function public.tp_org_link_accesso(p_collab uuid)
 returns text language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare v text := tp_nuovo_segreto();
begin
  if not tp_sono_org() then raise exception 'Solo gli organizzatori possono creare i link di accesso.'; end if;
  if not exists (select 1 from tp_collaboratori where id = p_collab and attivo) then
    raise exception 'Il collaboratore non è attivo.';
  end if;
  update tp_accessi set annullato = true where collaboratore_id = p_collab and not annullato;
  insert into tp_accessi (collaboratore_id, codice_hash, creato_da) values (p_collab, tp_hash(v), tp_mio_id());
  return v;
end $$;

-- scollega tutti i telefoni (telefono perso, link inoltrato a qualcun altro…) e annulla il link
create or replace function public.tp_org_scollega(p_collab uuid)
 returns integer language plpgsql volatile security definer
 set search_path to 'public'
as $$
declare n integer;
begin
  if not tp_sono_org() then raise exception 'Solo gli organizzatori possono scollegare i telefoni.'; end if;
  update tp_accessi set annullato = true where collaboratore_id = p_collab and not annullato;
  update tp_sessioni set annullata = true where collaboratore_id = p_collab and not annullata;
  get diagnostics n = row_count;
  return n;
end $$;

revoke execute on function public.tp_org_link_accesso(uuid) from public, anon;
revoke execute on function public.tp_org_scollega(uuid) from public, anon;
grant execute on function public.tp_org_link_accesso(uuid) to authenticated;
grant execute on function public.tp_org_scollega(uuid) to authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
