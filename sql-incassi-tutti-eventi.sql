-- Frame Turni · incassi dal calendario per TUTTI gli eventi (non solo le piscine)
-- Da incollare UNA volta nel SQL editor di Supabase, DOPO sql-incassi-calendario.sql. Si può rieseguire senza danni.
--
-- Cosa cambia:
--  · il tasto "Inserisci incassi" in "I miei turni" compare per ogni evento (anche quelli con il nome visibile, es. Christmas),
--    senza che gli organizzatori mandino il link;
--  · restano le stesse regole: turno pubblicato e non annullato, dal giorno del turno fino a 3 giorni dopo,
--    solo per chi è in squadra come stampatore (se non c'è nessuno stampatore, tutta la squadra);
--  · la lettura del report manda anche il nome dell'evento, così il ragazzo vede "Evento · Sede".

-- 1. controllo interno: tolta la condizione "solo sedi con il nome nascosto"
create or replace function public.tp_inc_puo(p_collab uuid, p_turno uuid)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (
    select 1
      from tp_turni t
      join tp_assegnazioni a on a.turno_id = t.id and a.collaboratore_id = p_collab
      join tp_collaboratori c on c.id = p_collab and c.attivo
     where t.id = p_turno
       and t.pubblicato and not coalesce(t.annullato, false)
       and t.data <= (now() at time zone 'Europe/Rome')::date
       and t.data >= (now() at time zone 'Europe/Rome')::date - 3
       and (a.ruolo = 'S' or not exists (select 1 from tp_assegnazioni s where s.turno_id = t.id and s.ruolo = 'S'))
  )
$function$;

revoke execute on function public.tp_inc_puo(uuid, uuid) from public, anon, authenticated;

-- 2. legge il report di UN turno (uguale a prima + nome dell'evento)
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
                                         'aggiornato_il', i.aggiornato_il, 'inviato_il', i.inviato_il)
                  from tp_incassi i where i.turno_id = p_turno order by i.aggiornato_il desc nulls last limit 1),
    'spese', coalesce((select json_agg(json_build_object('descrizione', s.descrizione, 'importo', s.importo))
                         from tp_spese s where s.turno_id = p_turno), '[]'::json),
    'squadra', coalesce((select json_agg(json_build_object(
                           'assegnazione_id', a.id, 'nome', c.nome, 'ruolo', a.ruolo,
                           'importo', k.importo, 'nota', k.nota) order by a.ruolo desc, c.nome)
                           from tp_assegnazioni a
                           join tp_collaboratori c on c.id = a.collaboratore_id
                           left join tp_compensi k on k.assegnazione_id = a.id
                          where a.turno_id = p_turno), '[]'::json)
  );
end
$function$;

grant execute on function public.tp_pub_inc_leggi(uuid, uuid) to anon, authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
