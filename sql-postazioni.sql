-- Frame Turni · scheda Postazioni
-- Da incollare UNA volta nel SQL editor di Supabase. Si può rieseguire senza danni.
--
-- 1. tabella tp_postazioni: l'attrezzatura di ogni postazione (stampante, monitor, PC, rete) e quanto è usurata;
-- 2. colonna tp_turni.postazioni: le postazioni assegnate alla squadra di quel turno
--    (così si sa dove si trova ogni postazione). Non cambia nulla nel calendario dei ragazzi.

create table if not exists public.tp_postazioni (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  stampante text,
  monitor text,
  pc jsonb not null default '[]'::jsonb,          -- [{ "marca": "Lenovo ThinkPad", "centrale": true }, ...]
  cavo_lan boolean not null default false,
  adattatore_lan boolean not null default false,
  switch_lan boolean not null default false,
  usura smallint not null default 2 check (usura between 1 and 5),  -- 1 nuova · 2 buona · 3 usata · 4 usurata · 5 da riparare
  note text,
  attiva boolean not null default true,
  creato timestamptz not null default now()
);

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
