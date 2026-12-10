-- Frame Turni · TOTALE STAMPE e CAMBI CARTA segnati durante il servizio
-- Da incollare UNA volta nel SQL editor di Supabase, PRIMA di mettere online le pagine nuove. Si può rieseguire senza danni.
-- Serve dopo sql-incassi-stampe.sql.
--
-- Cosa cambia:
--  · ogni postazione ha "stampe per rotolo" (di base 180, come la DNP): si cambia dalla scheda della postazione
--    se un giorno si usa un'altra stampante;
--  · totale stampe di una postazione = iniziali − finali + cambi carta × stampe per rotolo;
--    il valore "per rotolo" si fissa sul turno alla prima scrittura, così i turni passati non cambiano se poi si cambia stampante;
--  · lo stampatore segna ogni cambio carta nel momento in cui lo fa (tasto "+ Cambio carta"): resta salvato con l'ora
--    anche se il report non è ancora stato inviato, e a fine servizio li ritrova tutti;
--  · "Invia report" non cancella più le righe delle stampe: le aggiorna (così l'elenco delle ore dei cambi non si perde).

-- 1. colonne nuove
alter table public.tp_postazioni add column if not exists stampe_rotolo integer not null default 180;
alter table public.tp_stampe add column if not exists stampe_rotolo integer;
alter table public.tp_stampe add column if not exists cambi_ore timestamptz[] not null default '{}';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'tp_postazioni_stampe_rotolo_check') then
    alter table public.tp_postazioni add constraint tp_postazioni_stampe_rotolo_check check (stampe_rotolo between 1 and 100000);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'tp_stampe_stampe_rotolo_check') then
    alter table public.tp_stampe add constraint tp_stampe_stampe_rotolo_check check (stampe_rotolo between 1 and 100000);
  end if;
end $$;

-- 2. caselle del turno: come prima + stampe per rotolo e ore dei cambi carta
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
           'iniziali', s.iniziali, 'finali', s.finali, 'cambi_carta', s.cambi_carta,
           'stampe_rotolo', coalesce(s.stampe_rotolo, q.stampe_rotolo, 180),
           'cambi_ore', coalesce(s.cambi_ore, '{}'::timestamptz[]))
           order by l.ord, l.nome), '[]'::json)
    from tutto l
    left join tp_stampe s on s.turno_id = p_turno and s.postazione_id is not distinct from l.postazione_id
    left join tp_postazioni q on q.id = l.postazione_id
$function$;
revoke execute on function public.tp_inc_stampe_lista(uuid) from public, anon, authenticated;

-- 3. salva le stampe di UN turno: aggiorna le righe che ci sono, crea quelle nuove (non cancella più tutto)
create or replace function public.tp_pub_inc_stampe_salva(p_collab uuid, p_turno uuid, p_stampe json)
 returns json
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  r json;
  v_ok json;
  v_ini integer; v_fin integer; v_cam integer; v_rot integer;
  v_pid uuid;
  v_nome text;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  v_ok := tp_inc_stampe_lista(p_turno);
  for r in select * from json_array_elements(coalesce(p_stampe, '[]'::json)) loop
    v_pid := nullif(r->>'postazione_id', '')::uuid;
    v_nome := null; v_rot := null;
    select x->>'nome', (x->>'stampe_rotolo')::integer into v_nome, v_rot from json_array_elements(v_ok) x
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
    update tp_stampe
       set iniziali = v_ini, finali = v_fin, cambi_carta = v_cam,
           -- se il numero dei cambi scende, si tengono solo le prime ore
           cambi_ore = case when coalesce(v_cam, 0) < cardinality(cambi_ore) then cambi_ore[1:coalesce(v_cam, 0)] else cambi_ore end,
           stampe_rotolo = coalesce(stampe_rotolo, v_rot),
           nome_postazione = v_nome, aggiornato_il = now(), aggiornato_da = p_collab
     where turno_id = p_turno and postazione_id is not distinct from v_pid;
    if not found and (v_ini is not null or v_fin is not null or v_cam is not null) then
      insert into tp_stampe (turno_id, postazione_id, nome_postazione, iniziali, finali, cambi_carta, stampe_rotolo, aggiornato_il, aggiornato_da)
      values (p_turno, v_pid, v_nome, v_ini, v_fin, v_cam, v_rot, now(), p_collab);
    end if;
  end loop;
  return json_build_object('ok', true);
end
$function$;
revoke execute on function public.tp_pub_inc_stampe_salva(uuid, uuid, json) from public, anon, authenticated;

-- 4. segna (+1) o toglie (−1, per un tocco sbagliato) un cambio carta, subito, con l'ora
create or replace function public.tp_pub_inc_cambio(p_collab uuid, p_turno uuid, p_postazione uuid, p_delta integer)
 returns json
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_ok json;
  v_nome text; v_rot integer;
  v_s tp_stampe%rowtype;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  if p_delta is null or p_delta not in (1, -1) then raise exception 'Cambio carta non valido.'; end if;
  v_ok := tp_inc_stampe_lista(p_turno);
  select x->>'nome', (x->>'stampe_rotolo')::integer into v_nome, v_rot from json_array_elements(v_ok) x
   where (x->>'postazione_id') is not distinct from (p_postazione::text) limit 1;
  if v_nome is null then raise exception 'Questa postazione non è nel turno: esci e rientra.'; end if;

  for i in 1..2 loop   -- se due telefoni creano la riga nello stesso istante, al secondo giro la trova
    select * into v_s from tp_stampe where turno_id = p_turno and postazione_id is not distinct from p_postazione for update;
    if found then
      if p_delta = 1 and coalesce(v_s.cambi_carta, 0) >= 1000 then raise exception 'Troppi cambi carta.'; end if;
      update tp_stampe
         set cambi_carta = greatest(coalesce(cambi_carta, 0) + p_delta, 0),
             cambi_ore = case when p_delta = 1 then cambi_ore || now()
                              else cambi_ore[1:greatest(cardinality(cambi_ore) - 1, 0)] end,
             stampe_rotolo = coalesce(stampe_rotolo, v_rot),
             aggiornato_il = now(), aggiornato_da = p_collab
       where id = v_s.id
       returning * into v_s;
      return json_build_object('cambi_carta', v_s.cambi_carta, 'cambi_ore', v_s.cambi_ore);
    end if;
    if p_delta = -1 then return json_build_object('cambi_carta', 0, 'cambi_ore', '{}'::timestamptz[]); end if;
    begin
      insert into tp_stampe (turno_id, postazione_id, nome_postazione, cambi_carta, cambi_ore, stampe_rotolo, aggiornato_il, aggiornato_da)
      values (p_turno, p_postazione, v_nome, 1, array[now()], v_rot, now(), p_collab)
      returning * into v_s;
      return json_build_object('cambi_carta', v_s.cambi_carta, 'cambi_ore', v_s.cambi_ore);
    exception when unique_violation then
      null;   -- l'ha appena creata un altro: si riprova e si aggiorna quella
    end;
  end loop;
  raise exception 'Cambio carta non salvato, riprova.';
end
$function$;
revoke execute on function public.tp_pub_inc_cambio(uuid, uuid, uuid, integer) from public, anon, authenticated;

-- 5. la stessa, con il codice di sessione (quella che usa il calendario)
create or replace function public.tp_s_inc_cambio(p_sessione text, p_turno uuid, p_postazione uuid, p_delta integer)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_cambio(tp_sessione_collab(p_sessione), p_turno, p_postazione, p_delta); end $$;
grant execute on function public.tp_s_inc_cambio(text, uuid, uuid, integer) to anon, authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
