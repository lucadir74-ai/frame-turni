-- Frame Turni · CORREZIONE UNA TANTUM (13/12/2026)
-- Il QR di Fay Live mandava 6 € di prezzo anche dalle sedi con i conti spenti (es. Physical del 12 dic).
-- Toglie il prezzo dalle letture di Fay Live che NON vengono dal Christmas (l'unica sede con i conti accesi).
-- I numeri delle stampe non cambiano. Si può rieseguire senza danni. Mostra le righe corrette.

update public.tp_fay
   set prezzo = null
 where prezzo is not null
   and coalesce(sede, '') not ilike '%christmas%'
returning sede, data_fay, stampe, vendute, letto_il;
