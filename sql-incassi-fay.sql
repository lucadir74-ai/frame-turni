-- Frame Turni · NUMERI DI FAY LIVE nel report incassi (letti dal QR del Report giornata)
-- Da incollare UNA volta nel SQL editor di Supabase, PRIMA di mettere online le pagine nuove. Si può rieseguire senza danni.
-- Serve dopo sql-incassi-stampe.sql e sql-incassi-cambi-carta.sql.
--
-- Cosa cambia:
--  · nel Report giornata di Fay Live c'è «📱 QR per scheda incassi» con i totali della giornata
--    (stampe, omaggi, scarti, file, vendute, prezzo);
--  · lo stampatore lo legge dal telefono nella schermata Incassi del turno: i numeri si salvano subito sul turno
--    (una lettura per turno: quella nuova sostituisce la vecchia);
--  · gli organizzatori li confrontano nel gestionale con i contatori delle stampanti e con contanti + POS.

-- 1. tabella: una riga per turno
create table if not exists public.tp_fay (
  turno_id uuid primary key references public.tp_turni(id) on delete cascade,
  sede text,                         -- nome della sede in Fay Live
  data_fay date,                     -- giornata di Fay Live
  stampe integer check (stampe between 0 and 1000000),
  omaggi integer check (omaggi between 0 and 1000000),
  scarti integer check (scarti between 0 and 1000000),
  file integer check (file between 0 and 1000000),
  vendute integer check (vendute between 0 and 1000000),
  prezzo numeric(8,2) check (prezzo between 0 and 10000),
  generato_il text,                  -- ora scritta nel QR (ora del PC di Fay Live)
  testo text,                        -- il testo del QR così com'era
  letto_il timestamptz not null default now(),
  letto_da uuid
);

-- accesso diretto: solo gli organizzatori (come tp_stampe)
alter table public.tp_fay enable row level security;
drop policy if exists tp_fay_org on public.tp_fay;
create policy tp_fay_org on public.tp_fay
  for all to authenticated
  using (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore))
  with check (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore));
grant select, insert, update, delete on public.tp_fay to authenticated;

-- 2. legge i numeri di Fay Live di UN turno (null se non ancora letti)
create or replace function public.tp_pub_inc_fay(p_collab uuid, p_turno uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  return (select json_build_object('sede', f.sede, 'data_fay', f.data_fay, 'stampe', f.stampe, 'omaggi', f.omaggi,
            'scarti', f.scarti, 'file', f.file, 'vendute', f.vendute, 'prezzo', f.prezzo,
            'generato_il', f.generato_il, 'letto_il', f.letto_il)
            from tp_fay f where f.turno_id = p_turno);
end
$function$;
revoke execute on function public.tp_pub_inc_fay(uuid, uuid) from public, anon, authenticated;

-- 3. salva il testo del QR: si controlla qui (non ci si fida del telefono) e si riscrive la riga del turno
create or replace function public.tp_pub_inc_fay_salva(p_collab uuid, p_turno uuid, p_testo text)
 returns json
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v text; k text; x text;
  m jsonb := '{}'::jsonb;
  v_d date; v_pr numeric;
  n jsonb := '{}'::jsonb;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  if p_testo is null or length(p_testo) > 600 or split_part(p_testo, ';', 1) <> 'FAYLIVE1' then
    raise exception 'Questo non è il QR del Report giornata di Fay Live.';
  end if;
  foreach v in array (string_to_array(p_testo, ';'))[2:] loop
    k := split_part(v, '=', 1); x := substr(v, length(k) + 2);
    if k <> '' then m := m || jsonb_build_object(k, x); end if;
  end loop;
  begin
    v_d := (m->>'d')::date;
    v_pr := nullif(m->>'pr', '')::numeric;
    foreach k in array array['st','om','sc','fi','ve'] loop
      if coalesce(m->>k, '') !~ '^\d{1,7}$' then raise exception 'numero'; end if;
      n := n || jsonb_build_object(k, (m->>k)::integer);
    end loop;
  exception when others then
    raise exception 'Il QR di Fay Live non si legge bene: riprova inquadrandolo meglio.';
  end;
  if v_d is null then raise exception 'Il QR di Fay Live non si legge bene: riprova inquadrandolo meglio.'; end if;
  insert into tp_fay (turno_id, sede, data_fay, stampe, omaggi, scarti, file, vendute, prezzo, generato_il, testo, letto_il, letto_da)
  values (p_turno, left(coalesce(m->>'s', ''), 200), v_d, (n->>'st')::int, (n->>'om')::int, (n->>'sc')::int, (n->>'fi')::int, (n->>'ve')::int,
          v_pr, left(m->>'t', 20), p_testo, now(), p_collab)
  on conflict (turno_id) do update set
    sede = excluded.sede, data_fay = excluded.data_fay, stampe = excluded.stampe, omaggi = excluded.omaggi,
    scarti = excluded.scarti, file = excluded.file, vendute = excluded.vendute, prezzo = excluded.prezzo,
    generato_il = excluded.generato_il, testo = excluded.testo, letto_il = now(), letto_da = p_collab;
  return tp_pub_inc_fay(p_collab, p_turno);
end
$function$;
revoke execute on function public.tp_pub_inc_fay_salva(uuid, uuid, text) from public, anon, authenticated;

-- 4. le stesse, con il codice di sessione (quelle che usa il calendario)
create or replace function public.tp_s_inc_fay(p_sessione text, p_turno uuid)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_fay(tp_sessione_collab(p_sessione), p_turno); end $$;

create or replace function public.tp_s_inc_fay_salva(p_sessione text, p_turno uuid, p_testo text)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_fay_salva(tp_sessione_collab(p_sessione), p_turno, p_testo); end $$;

grant execute on function public.tp_s_inc_fay(text, uuid) to anon, authenticated;
grant execute on function public.tp_s_inc_fay_salva(text, uuid, text) to anon, authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
