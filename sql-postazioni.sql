-- Frame Turni · scheda Postazioni
-- Da incollare nel SQL editor di Supabase. Si può rieseguire senza danni
-- (anche se avevi già eseguito una versione precedente: sposta i dati vecchi nelle colonne nuove).
--
-- Una postazione = 1 PC, 1 monitor, 1 stampante e una sacca di cavi.
-- Le postazioni si assegnano all'EVENTO (una o più). Se una postazione è la centrale si segna nella sua scheda.
-- Non cambia nulla nel calendario dei ragazzi.

create table if not exists public.tp_postazioni (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  pc_modello text,
  monitor text,
  stampante text,
  cavo_lan boolean not null default false,        -- contenuto della sacca cavi
  adattatore_lan boolean not null default false,
  switch_lan boolean not null default false,
  condizione smallint not null default 4 check (condizione between 1 and 5),  -- pallini come l'importanza delle sedi: 5 ottima … 1 da riparare
  note text,
  centrale boolean not null default false,
  attiva boolean not null default true,
  creato timestamptz not null default now()
);

alter table public.tp_postazioni add column if not exists pc_modello text;
alter table public.tp_postazioni add column if not exists monitor text;
alter table public.tp_postazioni add column if not exists condizione smallint not null default 4;
alter table public.tp_postazioni alter column stampante set default 'DNP-DS620';   -- stampante di base, si può cambiare

-- "centrale" è una caratteristica della postazione (il suo PC fa da centrale)
alter table public.tp_postazioni add column if not exists centrale boolean not null default false;

-- postazioni dell'evento
alter table public.tp_eventi add column if not exists postazioni uuid[] not null default '{}';

-- dalle versioni precedenti: sposta i dati e toglie le colonne che non servono più
do $$
begin
  -- la centrale si sceglieva sull'evento: ora la spunta va sulla postazione
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_eventi' and column_name='postazione_centrale') then
    execute $q$update public.tp_postazioni set centrale = true
               where id in (select postazione_centrale from public.tp_eventi where postazione_centrale is not null)$q$;
    execute 'alter table public.tp_eventi drop column postazione_centrale';
  end if;
  -- PC: era un elenco, ora uno solo (si tiene il centrale, o il primo)
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_postazioni' and column_name='pc' and data_type='jsonb') then
    execute $q$update public.tp_postazioni set pc_modello = coalesce(
                 (select x->>'marca' from jsonb_array_elements(pc) x where (x->>'centrale')::boolean limit 1),
                 pc->0->>'marca')
               where pc_modello is null and jsonb_typeof(pc)='array' and jsonb_array_length(pc) > 0$q$;
    execute 'alter table public.tp_postazioni drop column pc';
  end if;
  -- monitor: era un elenco, ora uno solo (il primo)
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_postazioni' and column_name='monitors') then
    execute $q$update public.tp_postazioni set monitor = monitors->0->>'modello'
               where monitor is null and jsonb_typeof(monitors)='array' and jsonb_array_length(monitors) > 0$q$;
    execute 'alter table public.tp_postazioni drop column monitors';
  end if;
  -- usura (prima versione) -> condizione
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_postazioni' and column_name='usura') then
    execute 'update public.tp_postazioni set condizione = 6 - usura';
    execute 'alter table public.tp_postazioni drop column usura';
  end if;
  if not exists (select 1 from pg_constraint where conname = 'tp_postazioni_condizione_check') then
    execute 'alter table public.tp_postazioni add constraint tp_postazioni_condizione_check check (condizione between 1 and 5)';
  end if;
  -- postazioni messe sui singoli turni (versione precedente) -> sull'evento
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_turni' and column_name='postazioni') then
    execute $q$update public.tp_eventi e set postazioni = s.ids
               from (select t.evento_id, array_agg(distinct p) as ids
                       from public.tp_turni t, unnest(t.postazioni) p
                      where t.evento_id is not null group by t.evento_id) s
              where s.evento_id = e.id and e.postazioni = '{}'$q$;
    execute 'alter table public.tp_turni drop column postazioni';
  end if;
end $$;

-- una postazione non può stare in due eventi con turni che si accavallano.
-- Va bene lo stesso giorno se uno finisce prima che inizi l'altro (es. un evento di mattina e uno di pomeriggio).
-- Il database rifiuta il salvataggio anche se due persone assegnano la stessa postazione nello stesso momento,
-- e anche quando si cambiano gli orari di un turno (o se ne aggiunge uno) facendolo accavallare.

-- restituisce il messaggio di errore se l'evento p_evento, con le postazioni p_post, si accavalla con un altro; altrimenti null
create or replace function public.tp_conflitto_postazioni(p_evento uuid, p_post uuid[])
 returns text
 language sql
 stable
 set search_path to 'public'
as $function$
  select format('La postazione "%s" è già a %s il %s dalle %s alle %s: non può andare anche a questo evento alla stessa ora.',
                q.nome, coalesce(nullif(e.nome, ''), p.nome), to_char(b.data, 'DD/MM'),
                left(b.ora_inizio::text, 5), left(b.ora_fine::text, 5))
    from tp_turni a
    join tp_turni b on b.data = a.data and b.evento_id <> a.evento_id and not b.annullato
                   and a.ora_inizio < b.ora_fine and b.ora_inizio < a.ora_fine
    join tp_eventi e on e.id = b.evento_id
    join tp_piscine p on p.id = e.piscina_id
    join tp_postazioni q on q.id = any (e.postazioni) and q.id = any (p_post)
   where a.evento_id = p_evento and not a.annullato
   limit 1
$function$;

-- sull'evento: quando cambiano le sue postazioni
create or replace function public.tp_postazioni_libere()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
declare
  msg text;
begin
  if coalesce(cardinality(new.postazioni), 0) = 0 then return new; end if;
  msg := tp_conflitto_postazioni(new.id, new.postazioni);
  if msg is not null then raise exception '%', msg; end if;
  return new;
end
$function$;

drop trigger if exists tp_postazioni_libere on public.tp_eventi;
create trigger tp_postazioni_libere
  before insert or update of postazioni on public.tp_eventi
  for each row execute function public.tp_postazioni_libere();

-- sui turni: quando si aggiunge un turno o se ne cambiano giorno/orari, o si ripristina un turno annullato
create or replace function public.tp_postazioni_libere_turno()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
declare
  post uuid[];
  msg text;
begin
  if new.evento_id is null or new.annullato then return new; end if;
  select e.postazioni into post from tp_eventi e where e.id = new.evento_id;
  if coalesce(cardinality(post), 0) = 0 then return new; end if;
  msg := tp_conflitto_postazioni(new.evento_id, post);
  if msg is not null then raise exception '%', msg; end if;
  return new;
end
$function$;

drop trigger if exists tp_postazioni_libere_turno on public.tp_turni;
create trigger tp_postazioni_libere_turno
  after insert or update of data, ora_inizio, ora_fine, annullato, evento_id on public.tp_turni
  for each row execute function public.tp_postazioni_libere_turno();

-- accesso: solo gli organizzatori (stessa email di un collaboratore attivo con la spunta organizzatore)
alter table public.tp_postazioni enable row level security;

drop policy if exists tp_postazioni_org on public.tp_postazioni;
create policy tp_postazioni_org on public.tp_postazioni
  for all to authenticated
  using (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore))
  with check (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore));

grant select, insert, update, delete on public.tp_postazioni to authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
