-- Avisos por mail: pg_net va en el esquema extensions, no en public (aviso "Extension in Public" de Supabase).
-- Sus funciones siguen en el esquema net (net.http_post), así que mant_priv.avisos_disparar() no cambia.
drop extension if exists pg_net;
create extension pg_net with schema extensions;
