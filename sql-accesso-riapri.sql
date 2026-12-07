-- Frame Turni · accesso personale: TORNA INDIETRO (riapre la porta vecchia chiusa da sql-accesso-solo-link.sql)
-- Da usare solo in caso di problemi: il calendario torna a riconoscere chi scrive nome, telefono ed email.
-- I telefoni già collegati con il codice continuano a funzionare.

insert into public.tp_impostazioni (chiave, valore) values ('accesso_vecchio', 'si') on conflict (chiave) do update set valore = 'si';

grant execute on function public.tp_pub_calendario(uuid) to anon, authenticated;
grant execute on function public.tp_pub_squadre(uuid) to anon, authenticated;
grant execute on function public.tp_pub_inc_miei(uuid) to anon, authenticated;
grant execute on function public.tp_pub_profilo(uuid) to anon, authenticated;
grant execute on function public.tp_pub_salva_profilo(uuid, text, text, text, boolean) to anon, authenticated;
grant execute on function public.tp_pub_risposta(uuid, uuid, boolean) to anon, authenticated;
grant execute on function public.tp_pub_candidatura(uuid, uuid, boolean) to anon, authenticated;
grant execute on function public.tp_pub_candida_molti(uuid, uuid[]) to anon, authenticated;
grant execute on function public.tp_pub_inc_leggi(uuid, uuid) to anon, authenticated;
grant execute on function public.tp_pub_inc_salva(uuid, uuid, numeric, numeric, numeric, json, json) to anon, authenticated;
grant execute on function public.tp_pub_inc_salva(uuid, uuid, numeric, numeric, numeric, text, json, json) to anon, authenticated;
grant execute on function public.tp_pub_iscrivi(text, text, text, text, boolean) to anon, authenticated;
grant execute on function public.tp_pub_disp(uuid) to anon, authenticated;
grant execute on function public.tp_pub_set_disp(uuid, date, text, boolean) to anon, authenticated;
grant execute on function public.tp_s_passaggio(uuid) to anon, authenticated;

notify pgrst, 'reload schema';
