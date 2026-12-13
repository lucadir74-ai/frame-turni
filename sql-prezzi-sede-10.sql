-- Frame Turni · PREZZO FOTO 10 € A TUTTE LE SEDI TRANNE IL CHRISTMAS (13/12/2026)
-- Da incollare nel SQL editor di Supabase, DOPO sql-prezzi-sede.sql. Si può rieseguire senza danni.
--  · le sedi senza prezzo prendono 10 € (quelle che hanno già un prezzo scritto restano com'erano);
--  · il Christmas resta senza prezzo: usa quello del QR di Fay Live (6 €);
--  · le sedi nuove nascono con 10 €.
-- Alla fine mostra tutte le sedi con il loro prezzo.

alter table public.tp_piscine alter column prezzo_foto set default 10;

update public.tp_piscine
   set prezzo_foto = 10
 where prezzo_foto is null
   and nome not ilike '%christmas%';

select nome, prezzo_foto, prezzo_file, attiva from public.tp_piscine order by nome;
