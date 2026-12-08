-- Frame Turni · gruppo chat collegato a un evento
-- Da incollare UNA volta nel SQL editor di Supabase, DOPO sql-chat.sql. Si può rieseguire senza danni.
--
-- Dalla scheda Eventi il tasto «Gruppo chat» crea il gruppo con dentro chi è in squadra e le informazioni dell'evento.
-- Questa colonna ricorda a quale evento appartiene il gruppo: ripremendo il tasto si aggiorna lo stesso gruppo, non se ne crea un altro.
-- Se l'evento viene eliminato, il gruppo resta (con i suoi messaggi) e smette solo di essere collegato.

alter table public.tp_chat_gruppi add column if not exists evento_id uuid references public.tp_eventi(id) on delete set null;
create index if not exists tp_chat_gruppi_evento on public.tp_chat_gruppi(evento_id);

notify pgrst, 'reload schema';
