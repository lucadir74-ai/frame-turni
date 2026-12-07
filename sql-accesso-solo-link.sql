-- Frame Turni · accesso personale (FASE 2: si chiude la porta vecchia)
-- Da eseguire SOLO dopo il periodo di passaggio, quando nel pannello (Collaboratori) quasi tutti risultano "collegato".
-- Si può rieseguire senza danni. Per tornare indietro: sql-accesso-riapri.sql.
--
-- Cosa cambia:
--  · per entrare non basta più scrivere nome, telefono ed email di chi è già in elenco: serve il link personale;
--  · i nuovi collaboratori possono ancora iscriversi da soli;
--  · le funzioni vecchie, che si fidavano del solo numero del collaboratore, non si possono più chiamare da fuori.
-- Chi non ha aperto il calendario durante il passaggio vedrà "chiedi agli organizzatori il tuo link personale".

update public.tp_impostazioni set valore = 'no' where chiave = 'accesso_vecchio';
insert into public.tp_impostazioni (chiave, valore) values ('accesso_vecchio', 'no') on conflict (chiave) do update set valore = 'no';

revoke execute on function public.tp_pub_calendario(uuid) from public, anon, authenticated;
revoke execute on function public.tp_pub_squadre(uuid) from public, anon, authenticated;
revoke execute on function public.tp_pub_inc_miei(uuid) from public, anon, authenticated;
revoke execute on function public.tp_pub_profilo(uuid) from public, anon, authenticated;
revoke execute on function public.tp_pub_salva_profilo(uuid, text, text, text, boolean) from public, anon, authenticated;
revoke execute on function public.tp_pub_risposta(uuid, uuid, boolean) from public, anon, authenticated;
revoke execute on function public.tp_pub_candidatura(uuid, uuid, boolean) from public, anon, authenticated;
revoke execute on function public.tp_pub_candida_molti(uuid, uuid[]) from public, anon, authenticated;
revoke execute on function public.tp_pub_inc_leggi(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.tp_pub_inc_salva(uuid, uuid, numeric, numeric, numeric, json, json) from public, anon, authenticated;
revoke execute on function public.tp_pub_inc_salva(uuid, uuid, numeric, numeric, numeric, text, json, json) from public, anon, authenticated;
revoke execute on function public.tp_pub_iscrivi(text, text, text, text, boolean) from public, anon, authenticated;
revoke execute on function public.tp_pub_disp(uuid) from public, anon, authenticated;
revoke execute on function public.tp_pub_set_disp(uuid, date, text, boolean) from public, anon, authenticated;
revoke execute on function public.tp_s_passaggio(uuid) from public, anon, authenticated;

notify pgrst, 'reload schema';
