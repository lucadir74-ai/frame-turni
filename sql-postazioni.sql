-- Frame Turni · scheda Postazioni
-- Da incollare nel SQL editor di Supabase. Si può rieseguire senza danni
-- (anche se avevi già eseguito una versione precedente: sposta i dati vecchi nelle colonne nuove).
--
-- Una postazione = 1 PC, 1 monitor, 1 stampante e una sacca di cavi.
-- Le postazioni si assegnano all'EVENTO (una o più), e tra quelle dell'evento se ne sceglie una centrale.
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
  attiva boolean not null default true,
  creato timestamptz not null default now()
);

alter table public.tp_postazioni add column if not exists pc_modello text;
alter table public.tp_postazioni add column if not exists monitor text;
alter table public.tp_postazioni add column if not exists condizione smallint not null default 4;

-- postazioni dell'evento e quale è la centrale
alter table public.tp_eventi add column if not exists postazioni uuid[] not null default '{}';
alter table public.tp_eventi add column if not exists postazione_centrale uuid references public.tp_postazioni(id) on delete set null;

-- dalle versioni precedenti: sposta i dati e toglie le colonne che non servono più
do $$
begin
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
