-- Frame Turni · uscite degli incassi pagate in CONTANTI o con BANCA
-- Da incollare UNA volta nel SQL editor di Supabase, PRIMA di mettere online le pagine nuove. Si può rieseguire senza danni.
-- Serve dopo sql-incassi-calendario.sql e sql-incassi-tutti-eventi.sql.
--
-- Cosa cambia:
--  · % sede, ogni spesa e ogni compenso hanno il modo di pagamento: 'contanti' (di base) o 'banca';
--  · i report già inviati restano validi: tutto quello che c'è oggi vale come contanti;
--  · "Contanti che restano" = contanti incassati − uscite pagate in contanti;
--  · tp_pub_inc_leggi manda anche il modo di pagamento; nasce tp_pub_inc_salva con un parametro in più (p_perc_metodo).
--    La versione vecchia (senza quel parametro) resta, così chi ha ancora la pagina vecchia aperta può inviare lo stesso.

-- 1. colonne nuove
alter table public.tp_incassi  add column if not exists perc_metodo text not null default 'contanti';
alter table public.tp_spese    add column if not exists metodo      text not null default 'contanti';
alter table public.tp_compensi add column if not exists metodo      text not null default 'contanti';

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'tp_incassi_perc_metodo_ck') then
    alter table public.tp_incassi add constraint tp_incassi_perc_metodo_ck check (perc_metodo in ('contanti','banca'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'tp_spese_metodo_ck') then
    alter table public.tp_spese add constraint tp_spese_metodo_ck check (metodo in ('contanti','banca'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'tp_compensi_metodo_ck') then
    alter table public.tp_compensi add constraint tp_compensi_metodo_ck check (metodo in ('contanti','banca'));
  end if;
end $$;

-- 2. legge il report di UN turno (uguale a prima + modo di pagamento delle uscite)
create or replace function public.tp_pub_inc_leggi(p_collab uuid, p_turno uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_t tp_turni%rowtype;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  select * into v_t from tp_turni where id = p_turno;
  return json_build_object(
    'turno_id', v_t.id,
    'piscina', (select p.nome from tp_piscine p where p.id = v_t.piscina_id),
    'evento', (select e.nome from tp_eventi e where e.id = v_t.evento_id),
    'data', v_t.data, 'ora_inizio', v_t.ora_inizio, 'ora_fine', v_t.ora_fine,
    'scade', v_t.data + 3,
    'incasso', (select json_build_object('cash', i.cash, 'pos', i.pos, 'percentuale_piscina', i.percentuale_piscina,
                                         'perc_metodo', i.perc_metodo,
                                         'aggiornato_il', i.aggiornato_il, 'inviato_il', i.inviato_il)
                  from tp_incassi i where i.turno_id = p_turno order by i.aggiornato_il desc nulls last limit 1),
    'spese', coalesce((select json_agg(json_build_object('descrizione', s.descrizione, 'importo', s.importo, 'metodo', s.metodo))
                         from tp_spese s where s.turno_id = p_turno), '[]'::json),
    'squadra', coalesce((select json_agg(json_build_object(
                           'assegnazione_id', a.id, 'nome', c.nome, 'ruolo', a.ruolo,
                           'importo', k.importo, 'nota', k.nota, 'metodo', k.metodo) order by a.ruolo desc, c.nome)
                           from tp_assegnazioni a
                           join tp_collaboratori c on c.id = a.collaboratore_id
                           left join tp_compensi k on k.assegnazione_id = a.id
                          where a.turno_id = p_turno), '[]'::json)
  );
end
$function$;

grant execute on function public.tp_pub_inc_leggi(uuid, uuid) to anon, authenticated;

-- 3. salva e invia il report di UN turno, con il modo di pagamento di ogni uscita
create or replace function public.tp_pub_inc_salva(p_collab uuid, p_turno uuid, p_cash numeric, p_pos numeric, p_perc numeric,
                                                   p_perc_metodo text, p_spese json, p_compensi json)
 returns json
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  r json;
  v_aid tp_assegnazioni.id%type;
  v_imp numeric;
  v_nota text;
  v_met text;
  v_pm text := case when p_perc_metodo = 'banca' then 'banca' else 'contanti' end;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  if coalesce(p_cash, 0) < 0 or coalesce(p_pos, 0) < 0 or coalesce(p_perc, 0) < 0
     or coalesce(p_cash, 0) > 100000 or coalesce(p_pos, 0) > 100000 or coalesce(p_perc, 0) > 100000 then
    raise exception 'Controlla gli importi.';
  end if;

  update tp_incassi set cash = p_cash, pos = p_pos, percentuale_piscina = p_perc, perc_metodo = v_pm,
                        aggiornato_il = now(), inviato_il = now(), inviato_da = p_collab
   where turno_id = p_turno;
  if not found then
    insert into tp_incassi (turno_id, cash, pos, percentuale_piscina, perc_metodo, aggiornato_il, inviato_il, inviato_da)
    values (p_turno, p_cash, p_pos, p_perc, v_pm, now(), now(), p_collab);
  end if;

  -- spese: si riscrivono tutte quelle del turno
  delete from tp_spese where turno_id = p_turno;
  for r in select * from json_array_elements(coalesce(p_spese, '[]'::json)) loop
    if trim(coalesce(r->>'descrizione', '')) = '' then continue; end if;
    v_imp := nullif(r->>'importo', '')::numeric;
    if v_imp is null or v_imp < 0 or v_imp > 100000 then raise exception 'Controlla l''importo della spesa "%".', r->>'descrizione'; end if;
    v_met := case when r->>'metodo' = 'banca' then 'banca' else 'contanti' end;
    insert into tp_spese (turno_id, descrizione, importo, metodo) values (p_turno, left(trim(r->>'descrizione'), 120), v_imp, v_met);
  end loop;

  -- compensi: solo per le persone in squadra in QUESTO turno
  for r in select * from json_array_elements(coalesce(p_compensi, '[]'::json)) loop
    select a.id into v_aid from tp_assegnazioni a where a.turno_id = p_turno and a.id::text = (r->>'assegnazione_id');
    if not found then continue; end if;
    v_imp := nullif(r->>'importo', '')::numeric;
    v_nota := nullif(left(trim(coalesce(r->>'nota', '')), 200), '');
    v_met := case when r->>'metodo' = 'banca' then 'banca' else 'contanti' end;
    if v_imp is not null and (v_imp < 0 or v_imp > 100000) then raise exception 'Controlla i compensi.'; end if;
    if v_imp is null and v_nota is null then
      delete from tp_compensi where assegnazione_id = v_aid;
      continue;
    end if;
    update tp_compensi set importo = v_imp, nota = v_nota, metodo = v_met, aggiornato_il = now() where assegnazione_id = v_aid;
    if not found then
      insert into tp_compensi (assegnazione_id, importo, nota, metodo, aggiornato_il) values (v_aid, v_imp, v_nota, v_met, now());
    end if;
  end loop;

  return json_build_object('ok', true, 'inviato_il', now());
end
$function$;

grant execute on function public.tp_pub_inc_salva(uuid, uuid, numeric, numeric, numeric, text, json, json) to anon, authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
