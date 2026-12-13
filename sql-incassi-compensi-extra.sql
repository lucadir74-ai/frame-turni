-- Frame Turni · COMPENSI per persone NON in squadra, aggiunte dallo stampatore nel report incassi
-- Da incollare UNA volta nel SQL editor di Supabase, PRIMA di mettere online le pagine nuove. Si può rieseguire senza danni.
-- Serve dopo sql-incassi-calendario.sql, sql-incassi-tutti-eventi.sql, sql-incassi-contanti-banca.sql e sql-accesso-personale.sql.
--
-- Cosa cambia:
--  · nella finestra "Inserisci incassi" del calendario, sotto i compensi della squadra c'è "+ Aggiungi collaboratore":
--    si sceglie uno dei collaboratori (elenco dei nomi attivi, tolti quelli già in squadra) oppure si scrive il nome
--    di una persona nuova; per ognuno compenso (contanti o banca) e nota;
--  · la persona NON entra nella squadra del turno e, se è nuova, NON viene aggiunta ai collaboratori: resta solo il compenso;
--  · le funzioni incassi che ci sono già NON cambiano: questi compensi si leggono e si salvano con funzioni nuove, a parte;
--  · stesse regole degli incassi (stampatore del turno, dal giorno del turno fino a 3 giorni dopo);
--    gli organizzatori li vedono nel report Incassi e li correggono dal gestionale.

-- 1. tabella: una riga per persona aggiunta in un turno
create table if not exists public.tp_compensi_extra (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null references public.tp_turni(id) on delete cascade,
  collaboratore_id uuid references public.tp_collaboratori(id) on delete set null,   -- null = persona nuova (solo il nome)
  nome text not null check (length(trim(nome)) between 1 and 80),
  importo numeric check (importo between 0 and 100000),
  nota text check (length(nota) <= 200),
  metodo text not null default 'contanti' check (metodo in ('contanti','banca')),
  aggiornato_il timestamptz not null default now(),
  aggiornato_da uuid
);
create index if not exists tp_compensi_extra_turno on public.tp_compensi_extra (turno_id);

-- accesso diretto: solo gli organizzatori (come tp_stampe)
alter table public.tp_compensi_extra enable row level security;
drop policy if exists tp_compensi_extra_org on public.tp_compensi_extra;
create policy tp_compensi_extra_org on public.tp_compensi_extra
  for all to authenticated
  using (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore))
  with check (exists (select 1 from public.tp_collaboratori c
                  where lower(c.email) = lower((select auth.jwt()) ->> 'email') and c.attivo and c.organizzatore));
grant select, insert, update, delete on public.tp_compensi_extra to authenticated;

-- 2. legge i compensi aggiunti di UN turno + i nomi dei collaboratori attivi che non sono in squadra (per l'elenco)
create or replace function public.tp_pub_inc_extra(p_collab uuid, p_turno uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  return json_build_object(
    'extra', coalesce((select json_agg(json_build_object(
                         'collaboratore_id', x.collaboratore_id, 'nome', x.nome,
                         'importo', x.importo, 'nota', x.nota, 'metodo', x.metodo) order by x.nome)
                         from tp_compensi_extra x where x.turno_id = p_turno), '[]'::json),
    'collaboratori', coalesce((select json_agg(json_build_object('id', c.id, 'nome', c.nome) order by c.nome)
                         from tp_collaboratori c
                        where c.attivo
                          and not exists (select 1 from tp_assegnazioni a where a.turno_id = p_turno and a.collaboratore_id = c.id)), '[]'::json)
  );
end
$function$;
revoke execute on function public.tp_pub_inc_extra(uuid, uuid) from public, anon, authenticated;

-- 3. salva i compensi aggiunti di UN turno (si riscrivono tutti)
create or replace function public.tp_pub_inc_extra_salva(p_collab uuid, p_turno uuid, p_extra json)
 returns json
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  r json;
  v_cid uuid;
  v_nome text;
  v_imp numeric;
  v_nota text;
  v_met text;
  v_n integer := 0;
begin
  if not tp_inc_puo(p_collab, p_turno) then
    raise exception 'Gli incassi di questo turno non sono più modificabili: per correzioni scrivi agli organizzatori.';
  end if;
  if json_array_length(coalesce(p_extra, '[]'::json)) > 30 then raise exception 'Troppe persone aggiunte.'; end if;
  delete from tp_compensi_extra where turno_id = p_turno;
  for r in select * from json_array_elements(coalesce(p_extra, '[]'::json)) loop
    v_nome := left(regexp_replace(trim(coalesce(r->>'nome', '')), '\s+', ' ', 'g'), 80);
    v_cid := null;
    -- collaboratore scelto dall'elenco: deve esistere, essere attivo e non essere già in squadra; il nome è quello registrato
    if nullif(r->>'collaboratore_id', '') is not null then
      select c.id, c.nome into v_cid, v_nome from tp_collaboratori c
       where c.id::text = r->>'collaboratore_id' and c.attivo
         and not exists (select 1 from tp_assegnazioni a where a.turno_id = p_turno and a.collaboratore_id = c.id);
      if not found then raise exception 'Controlla le persone aggiunte ai compensi.'; end if;
    end if;
    if v_nome = '' then continue; end if;
    begin
      v_imp := nullif(trim(r->>'importo'), '')::numeric;
    exception when others then
      raise exception 'Controlla il compenso di %.', v_nome;
    end;
    if v_imp is not null and (v_imp < 0 or v_imp > 100000) then raise exception 'Controlla il compenso di %.', v_nome; end if;
    v_nota := nullif(left(trim(coalesce(r->>'nota', '')), 200), '');
    if v_imp is null and v_nota is null then continue; end if;
    v_met := case when r->>'metodo' = 'banca' then 'banca' else 'contanti' end;
    insert into tp_compensi_extra (turno_id, collaboratore_id, nome, importo, nota, metodo, aggiornato_il, aggiornato_da)
    values (p_turno, v_cid, v_nome, v_imp, v_nota, v_met, now(), p_collab);
    v_n := v_n + 1;
  end loop;
  return json_build_object('ok', true, 'righe', v_n);
end
$function$;
revoke execute on function public.tp_pub_inc_extra_salva(uuid, uuid, json) from public, anon, authenticated;

-- 4. le stesse, con il codice di sessione (quelle che usa il calendario)
create or replace function public.tp_s_inc_extra(p_sessione text, p_turno uuid)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_extra(tp_sessione_collab(p_sessione), p_turno); end $$;

create or replace function public.tp_s_inc_extra_salva(p_sessione text, p_turno uuid, p_extra json)
 returns json language plpgsql volatile security definer set search_path to 'public'
as $$ begin return tp_pub_inc_extra_salva(tp_sessione_collab(p_sessione), p_turno, p_extra); end $$;

grant execute on function public.tp_s_inc_extra(text, uuid) to anon, authenticated;
grant execute on function public.tp_s_inc_extra_salva(text, uuid, json) to anon, authenticated;

-- fa rileggere subito lo schema all'API
notify pgrst, 'reload schema';
