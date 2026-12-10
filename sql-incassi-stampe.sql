-- Frame Turni · STAMPE per postazione nel report incassi
-- Da incollare UNA volta nel SQL editor di Supabase, PRIMA di mettere online le pagine nuove. Si può rieseguire senza danni.
-- Serve dopo sql-incassi-calendario.sql, sql-incassi-tutti-eventi.sql, sql-postazioni.sql e sql-accesso-personale.sql.
--
-- Cosa cambia:
--  · nel report incassi del calendario, per ogni postazione dell'evento ci sono 3 caselle:
--    stampe iniziali, stampe finali, cambi carta (solo numeri, nessun calcolo);
--  · se l'evento non ha postazioni assegnate compare una sola "Stampante";
--  · le funzioni incassi che ci sono già NON cambiano: le stampe si leggono e si salvano con funzioni nuove, a parte;
--  · i ragazzi passano solo dalle funzioni con il codice di sessione (tp_s_*), con le stesse regole degli incassi
--    (stampatore del turno, dal giorno del turno fino a 3 giorni dopo); gli organizzatori leggono e correggono dal gestionale.

-- 1. tabella: una riga per turno e postazione
create table if not exists public.tp_stampe (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null references public.tp_turni(id) on delete cascade,
  postazione_id uuid,                 -- null = evento senza postazioni ("Stampante")
  nome_postazione text,               -- il nome di quel momento: resta anche se la postazione viene rinominata o eliminata
  iniziali integer check (iniziali between 0 and 10000000),
  finali integer check (finali between 0 and 10000000),
  cambi_carta integer check (cambi_carta between 0 and 1000),
  aggiornato_il timestamptz not null default now(),
  aggiornato_da uuid
);
create unique index if not exists tp_stampe_turno_post on public.tp_stampe (turno_id, postazione_id) where postazione_id is not null;
create unique index if not exists tp_stampe_turno_senza on public.tp_stampe (turno_id) where postazione_id is null;

-- accesso diretto: solo gli organizzatori (come tp_postazioni)
alter table public.tp_stampe enable row level security;
drop policy if exists tp_stampe_org on public.tp_stampe;
create policy tp_stampe_org on public.tp_stampe
  for all to authenticated
  using (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore))
  with check (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore));
grant select, insert, update, delete on public.tp_stampe to authenticated;

-- 2. controllo interno: le caselle del turno = postazioni dell'evento (per nome) + righe già salvate di postazioni tolte dopo;
--    se non c'è nessuna delle due, una sola "Stampante"
create or replace function public.tp_inc_stampe_lista(p_turno uuid)
 returns json
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with post as (
    select q.id, q.nome
      from tp_turni t
      join tp_eventi e on e.id = t.evento_id
      join tp_postazioni q on q.id = any (e.postazioni)
     where t.id = p_turno
  ), lista as (
    select p.id as postazione_id, p.nome, 0 as ord from post p
    union all
    select s.postazione_id, coalesce(s.nome_postazione, 'Stampante'), 1
      from tp_stampe s
     where s.turno_id = p_turno and (s.postazione_id is null or s.postazione_id not in (select id from post))
  ), tutto as (
    select * from lista
    union all
    select null::uuid, 'Stampante', 2 where not exists (select 1 from lista)
  )
  select coalesce(json_agg(json_build_object(
           'postazione_id', l.postazione_id, 'nome', l.nome,
           'iniziali', s.iniziali, 'finali', s.finali, 'cambi_carta', s.cambi_carta)
           order by l.ord, l.nome), '[]'::json)
    from tutto l
    left join tp_stampe s on s.turno_id = p_turno and s.postazione_id is not distinct from l.postazione_id
$function$;
revoke execute on function public.tp_inc_stampe_lista(uuid) from public, anon, authenticated;

-- 3. legge le stampe di UN turno
create or replace function public.tp_pub_inc_stampe(p_collab uuid, p_turno uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  return tp_inc_stampe_lista(p_turno);
end
$function$;
revoke execute on function public.tp_pub_inc_stampe(uuid, uuid) from public, anon, authenticated;

-- 4. salva le stampe di UN turno (si riscrivono tutte; solo le caselle che il turno ha davvero)
create or replace function public.tp_pub_inc_stampe_salva(p_collab uuid, p_turno uuid, p_stampe json)
 returns json
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  r json;
  v_ok json;
  v_ini integer; v_fin integer; v_cam integer;
  v_pid uuid;
  v_nome text;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  v_ok := tp_inc_stampe_lista(p_turno);
  delete from tp_stampe where turno_id = p_turno;
  for r in select * from json_array_elements(coalesce(p_stampe, '[]'::json)) loop
    v_pid := nullif(r->>'postazione_id', '')::uuid;
    select x->>'nome' into v_nome from json_array_elements(v_ok) x
     where (x->>'postazione_id') is not distinct from (v_pid::text) limit 1;
    if v_nome is null then continue; end if;          -- postazione che non è di questo turno: si ignora
    begin
      v_ini := nullif(trim(r->>'iniziali'), '')::integer;
      v_fin := nullif(trim(r->>'finali'), '')::integer;
      v_cam := nullif(trim(r->>'cambi_carta'), '')::integer;
    exception when others then
      raise exception 'Controlla le stampe di "%": scrivi solo numeri interi.', v_nome;
    end;
    if coalesce(v_ini, 0) not between 0 and 10000000 or coalesce(v_fin, 0) not between 0 and 10000000
       or coalesce(v_cam, 0) not between 0 and 1000 then
      raise exception 'Controlla le stampe di "%".', v_nome;
    end if;
    if v_ini is null and v_fin is null and v_cam is null then continue; end if;
    insert into tp_stampe (turno_id, postazione_id, nome_postazione, iniziali, finali, cambi_carta, aggiornato_il, aggiornato_da)
    values (p_turno, v_pid, v_nome, v_ini, v_fin, v_cam, now(), p_collab);
  end loop;
  return json_build_object('ok', true);
end
$function$;
revoke execute on function public.tp_pub_inc_stampe_salva(uuid, uuid, json) from public, anon, authenticated;

-- 5. le stesse, con il codice di sessione (quelle che usa il calendario)
create or replace function public.tp_s_inc_stampe(p_sessione text, p_turno uuid)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_stampe(tp_sessione_collab(p_sessione), p_turno); end $$;

create or replace function public.tp_s_inc_stampe_salva(p_sessione text, p_turno uuid, p_stampe json)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_stampe_salva(tp_sessione_collab(p_sessione), p_turno, p_stampe); end $$;

grant execute on function public.tp_s_inc_stampe(text, uuid) to anon, authenticated;
grant execute on function public.tp_s_inc_stampe_salva(text, uuid, json) to anon, authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
