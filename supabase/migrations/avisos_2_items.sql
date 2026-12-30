-- Paso 2 de avisos por mail: la función que arma la lista de lo que hay que avisar. Solo lee.
-- Copia las reglas de index.html (si cambian allá, cambiarlas acá también):
--   Tareas: calcularEstado() / estadoPorHoras() / estadoPorFecha(), umbralProximoHrs/Dias() y las
--     constantes PROXIMO_* (10% del intervalo; mínimo 30 hrs / 7 días; sin intervalo 100 hrs / 30 días).
--     Solo activas y de equipos activos (las de equipos dados de baja están en pausa). 'ambos': manda el peor.
--     Por fecha, el día del vencimiento ya es VENCIDO (diasEntre <= 0).
--   Certificados: estadoCert(). Activos, sin los documentos de tripulantes dados de baja. VENCIDO si la fecha
--     es anterior a hoy; PROXIMO si faltan dias_aviso días o menos. Sin fecha: no entra.
--   Deficiencias: abiertas. VENCIDO si la fecha límite es anterior a hoy (defVencida); PROXIMO si vence
--     en los próximos 30 días (pedido para los mails; la app no tiene "por vencer" de deficiencias).
--   Postergadas (estaPostergada: postergada_hasta >= hoy): salen con postergada = true, sea cual sea su estado,
--     igual que renderPostergadasDashboard(), para la línea "N postergadas". Las deficiencias no se postergan.
--   Departamento: tareas y deficiencias, el de su equipo; certificados, el suyo. NULL = sin departamento.
--   "Hoy" es la fecha de Uruguay.
-- critico = lo que dispara el aviso inmediato: tarea de prioridad ALTA vencida, certificado vencido,
--   deficiencia crítica vencida (nunca si está postergada).
-- clave = qué cosa y qué vencimiento: si se registra/renueva y vuelve a vencer, es un aviso nuevo.
-- Solo la puede ejecutar la función de avisos (service_role): ni la app ni nadie de afuera.

CREATE FUNCTION public.mant_avisos_items()
RETURNS TABLE (
  empresa_id INTEGER, barco_id INTEGER, barco TEXT, departamento TEXT,
  tipo TEXT, item_id BIGINT, estado TEXT, postergada BOOLEAN, postergada_hasta DATE,
  critico BOOLEAN, clave TEXT,
  titulo TEXT, detalle TEXT, prioridad TEXT,
  vence_fecha DATE, dias INTEGER, hrs NUMERIC
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
WITH hoy AS (SELECT (now() AT TIME ZONE 'America/Montevideo')::date AS fecha),

tareas AS (
  SELECT t.*, e.departamento AS depto, e.nombre AS equipo_nombre,
         -- cadaHrs() / cadaMeses(), con el respaldo de periodicidad para tareas viejas
         coalesce(t.cada_hrs::numeric,
                  CASE WHEN t.unidad = 'hrs' THEN substring(t.periodicidad from '^\s*(\d+(?:\.\d+)?)')::numeric END) AS c_hrs,
         coalesce(t.cada_meses::numeric,
                  CASE WHEN t.unidad = 'fecha' THEN
                    CASE lower(btrim(regexp_replace(t.periodicidad, '\s+', ' ', 'g')))
                      WHEN 'mensual' THEN 1 WHEN 'anual' THEN 12
                      ELSE substring(lower(btrim(t.periodicidad)) from '^(\d+)\s*mes(?:es)?$')::numeric END
                  END) AS c_meses
    FROM public.mant_tareas t
    JOIN public.mant_equipos e ON e.barco_id = t.barco_id AND e.id = t.equipo_id
   WHERE t.activa AND e.activo
),
tareas_lados AS (
  SELECT t.*,
    CASE WHEN t.unidad IN ('hrs', 'ambos') AND t.proxima_hrs IS NOT NULL AND t.hrs_totales IS NOT NULL THEN
      CASE WHEN t.proxima_hrs - t.hrs_totales <= 0 THEN 0
           WHEN t.proxima_hrs - t.hrs_totales <= CASE WHEN t.c_hrs > 0 THEN greatest(t.c_hrs * 0.10, 30) ELSE 100 END THEN 1
           ELSE 2 END
    END AS est_h,
    CASE WHEN t.unidad IN ('fecha', 'ambos') AND t.proxima_fecha IS NOT NULL THEN
      CASE WHEN t.proxima_fecha - (SELECT fecha FROM hoy) <= 0 THEN 0
           WHEN t.proxima_fecha - (SELECT fecha FROM hoy) <= CASE WHEN t.c_meses > 0 THEN greatest(t.c_meses * 30 * 0.10, 7) ELSE 30 END THEN 1
           ELSE 2 END
    END AS est_f
  FROM tareas t
),
tareas_estado AS (
  SELECT t.*, least(t.est_h, t.est_f) AS est,   -- least ignora NULL: si un lado falta, manda el otro
         t.postergada_hasta IS NOT NULL AND t.postergada_hasta >= (SELECT fecha FROM hoy) AS post
    FROM tareas_lados t
),

certs AS (
  SELECT c.*,
         CASE WHEN c.fecha_vencimiento < (SELECT fecha FROM hoy) THEN 0
              WHEN c.fecha_vencimiento - (SELECT fecha FROM hoy) <= coalesce(c.dias_aviso, 0) THEN 1
              ELSE 2 END AS est,
         c.postergada_hasta IS NOT NULL AND c.postergada_hasta >= (SELECT fecha FROM hoy) AS post,
         tr.nombre AS trip_nombre
    FROM public.mant_certificados c
    LEFT JOIN public.mant_tripulantes tr ON tr.id = c.tripulante_id
   WHERE c.activo AND c.fecha_vencimiento IS NOT NULL
     AND (c.tripulante_id IS NULL OR tr.activo)
),

defs AS (
  SELECT d.*, e.departamento AS depto, e.nombre AS equipo_nombre,
         CASE WHEN d.fecha_limite < (SELECT fecha FROM hoy) THEN 0
              WHEN d.fecha_limite - (SELECT fecha FROM hoy) <= 30 THEN 1
              ELSE 2 END AS est
    FROM public.mant_deficiencias d
    LEFT JOIN public.mant_equipos e ON e.barco_id = d.barco_id AND e.id = d.equipo_id
   WHERE d.estado = 'abierta'
),

items AS (
  SELECT t.barco_id, t.depto AS departamento, 'tarea'::text AS tipo, t.id::bigint AS item_id,
         t.est, t.post, t.postergada_hasta,
         (t.est = 0 AND NOT t.post AND t.prioridad = 'ALTA') AS critico,
         'tarea:' || t.id || ':' || coalesce(t.proxima_fecha::text, '-') || ':' || coalesce(t.proxima_hrs::text, '-') AS clave,
         t.tarea AS titulo, t.equipo_nombre AS detalle, t.prioridad,
         t.proxima_fecha AS vence_fecha,
         CASE WHEN t.proxima_fecha IS NOT NULL AND t.unidad IN ('fecha', 'ambos') THEN t.proxima_fecha - (SELECT fecha FROM hoy) END AS dias,
         CASE WHEN t.unidad IN ('hrs', 'ambos') AND t.proxima_hrs IS NOT NULL AND t.hrs_totales IS NOT NULL
              THEN (t.proxima_hrs - t.hrs_totales)::numeric END AS hrs
    FROM tareas_estado t
   WHERE t.est < 2 OR t.post
  UNION ALL
  SELECT c.barco_id, c.departamento, 'certificado', c.id::bigint,
         c.est, c.post, c.postergada_hasta,
         (c.est = 0 AND NOT c.post),
         'cert:' || c.id || ':' || c.fecha_vencimiento,
         c.nombre, coalesce(c.trip_nombre, c.categoria), NULL,
         c.fecha_vencimiento, c.fecha_vencimiento - (SELECT fecha FROM hoy), NULL
    FROM certs c
   WHERE c.est < 2 OR c.post
  UNION ALL
  SELECT d.barco_id, d.depto, 'deficiencia', d.id::bigint,
         d.est, false, NULL,
         (d.est = 0 AND d.critica),
         'def:' || d.id || ':' || d.fecha_limite,
         d.anio || '-' || lpad(d.numero::text, 3, '0') || ' ' || d.descripcion, d.equipo_nombre,
         CASE WHEN d.critica THEN 'CRÍTICA' END,
         d.fecha_limite, d.fecha_limite - (SELECT fecha FROM hoy), NULL
    FROM defs d
   WHERE d.est < 2
)
SELECT b.empresa_id, i.barco_id, b.nombre, i.departamento,
       i.tipo, i.item_id,
       CASE i.est WHEN 0 THEN 'VENCIDO' WHEN 1 THEN 'PROXIMO' ELSE 'OK' END,
       i.post, i.postergada_hasta, i.critico, i.clave,
       i.titulo, i.detalle, i.prioridad, i.vence_fecha, i.dias, i.hrs
  FROM items i
  JOIN public.mant_buque b ON b.id = i.barco_id
 ORDER BY b.empresa_id, i.barco_id, i.departamento, i.est, i.vence_fecha NULLS LAST;
$$;

REVOKE ALL ON FUNCTION public.mant_avisos_items() FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mant_avisos_items() TO service_role;
