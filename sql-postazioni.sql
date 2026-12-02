-- Frame Turni · scheda Postazioni
-- Da incollare nel SQL editor di Supabase. Si può rieseguire senza danni
-- (anche se avevi già eseguito la prima versione: sposta i dati vecchi nelle colonne nuove).
--
-- 1. tabella tp_postazioni: l'attrezzatura di ogni postazione (stampante, monitor, PC, rete) e la sua condizione;
-- 2. colonna tp_turni.postazioni: le postazioni assegnate alla squadra di quel turno
--    (così si sa dove si trova ogni postazione). Non cambia nulla nel calendario dei ragazzi.

create table if not exists public.tp_postazioni (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  stampante text,
  monitors jsonb not null default '[]'::jsonb,    -- [{ "modello": "Samsung 24\" touch" }, ...]
  pc jsonb not null default '[]'::jsonb,          -- [{ "marca": "Lenovo ThinkPad", "centrale": true }, ...]
  cavo_lan boolean not null default false,
  adattatore_lan boolean not null default false,
  switch_lan boolean not null default false,
  condizione smallint not null default 4 check (condizione between 1 and 5),  -- pallini come l'importanza delle sedi: 5 ottima … 1 da riparare
  note text,
  attiva boolean not null default true,
  creato timestamptz not null default now()
);

-- se la tabella c'era già (prima versione): colonne nuove e dati spostati
alter table public.tp_postazioni add column if not exists monitors jsonb not null default '[]'::jsonb;
alter table public.tp_postazioni add column if not exists condizione smallint not null default 4;

do $$
begin
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_postazioni' and column_name='monitor') then
    execute $q$update public.tp_postazioni set monitors = jsonb_build_array(jsonb_build_object('modello', monitor))
               where monitor is not null and monitor <> '' and monitors = '[]'::jsonb$q$;
    execute 'alter table public.tp_postazioni drop column monitor';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='tp_postazioni' and column_name='usura') then
    execute 'update public.tp_postazioni set condizione = 6 - usura';   -- usura 1 (nuova) = condizione 5
    execute 'alter table public.tp_postazioni drop column usura';
  end if;
  if not exists (select 1 from pg_constraint where conname = 'tp_postazioni_condizione_check') then
    execute 'alter table public.tp_postazioni add constraint tp_postazioni_condizione_check check (condizione between 1 and 5)';
  end if;
end $$;

alter table public.tp_turni
  add column if not exists postazioni uuid[] not null default '{}';

-- accesso: solo gli organizzatori (stessa email di un collaboratore attivo con la spunta organizzatore)
alter table public.tp_postazioni enable row level security;

drop policy if exists tp_postazioni_org on public.tp_postazioni;
create policy tp_postazioni_org on public.tp_postazioni
  for all to authenticated
  using (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower(auth.jwt() ->> 'email') and c.attivo and c.organizzatore))
  with check (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower(auth.jwt() ->> 'email') and c.attivo and c.organizzatore));

grant select, insert, update, delete on public.tp_postazioni to authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
