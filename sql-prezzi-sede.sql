-- Frame Turni · PREZZI DELLE FOTO PER SEDE (13/12/2026)
-- Da incollare UNA volta nel SQL editor di Supabase. Si può rieseguire senza danni.
--
-- Cosa cambia: nella scheda di ogni sede (Sedi → Modifica) si possono scrivere
--   · il prezzo di una foto stampata
--   · il prezzo di un file digitale (facoltativo)
-- Il report incassi li usa per il «Confronto incasso» con i numeri di Fay Live.
-- Una sede senza prezzo: il confronto usa il prezzo del QR di Fay Live (solo sedi con i conti accesi, es. Christmas),
-- altrimenti non si fa.

alter table public.tp_piscine add column if not exists prezzo_foto numeric(8,2);
alter table public.tp_piscine add column if not exists prezzo_file numeric(8,2);

alter table public.tp_piscine drop constraint if exists tp_piscine_prezzo_foto_ok;
alter table public.tp_piscine add constraint tp_piscine_prezzo_foto_ok check (prezzo_foto is null or prezzo_foto between 0 and 10000);
alter table public.tp_piscine drop constraint if exists tp_piscine_prezzo_file_ok;
alter table public.tp_piscine add constraint tp_piscine_prezzo_file_ok check (prezzo_file is null or prezzo_file between 0 and 10000);
