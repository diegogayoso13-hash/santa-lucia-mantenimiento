-- Esquema de la base de datos en Supabase (varios barcos)
-- Proyecto: "Mantenimiento Naval" (ncughlkgdgigwkggnxri), usado por la app (index.html).
-- Desde la mudanza del 2026-11-01 es la base real. El proyecto viejo (zfoetyauhauztkkltjaz) quedó como respaldo y no se toca.
-- Todas las tablas usan prefijo mant_ y tienen RLS activado
-- Refleja la base al 2026-11-06. Si hay dudas, la fuente de verdad es el proyecto en Supabase.
--
-- VARIOS BARCOS:
-- - mant_buque es la tabla de barcos: una fila por barco (id 1 = B/M Santa Lucía).
-- - Todas las demás tablas mant_* tienen barco_id NOT NULL -> mant_buque(id), sin valor por defecto:
--   la app filtra todo por el barco elegido y manda siempre su barco_id al guardar.
-- - Las tablas que tienen hijas tienen UNIQUE (barco_id, id) y las hijas las referencian por (barco_id, x_id),
--   así la base rechaza mezclar barcos (p. ej. una tarea de un barco con un equipo de otro).
--
-- EMPRESAS, USUARIOS Y PERMISOS:
-- - Cada barco pertenece a una empresa (mant_empresas). Los datos de una empresa nunca se ven desde otra.
-- - mant_accesos dice qué usuario (auth.users) tiene qué rol: admin_empresa (toda su empresa, sin barco)
--   o jefe / operador / lectura (por barco). Los usuarios se dan de alta desde el panel (no hay registro libre).
-- - Las reglas RLS de todas las tablas usan funciones de mant_priv (esquema que la API no expone).
-- - Quién hizo cada cosa (creado_por, cerrada_por) lo pone la base con auth.uid(); la app no lo puede falsear.
-- - Administración (admin_empresa): mant_barco_crear crea barcos (copiando de otro de la empresa, todo o nada) y
--   mant_accesos_guardar cambia rol y barcos de un usuario. Las altas de usuarios, las contraseñas temporales y
--   "cambiar mi contraseña" las hace la Edge Function mant-usuarios (supabase/functions/mant-usuarios/index.ts),
--   que usa la service role y escribe mant_perfiles.
--
-- DEPARTAMENTOS (Máquinas / Cubierta), desde el 2026-11-06:
-- - Cada equipo tiene departamento; tareas, historial, lecturas de horas y deficiencias son del de su equipo.
--   Certificados y tripulantes tienen el suyo. Un certificado puede tener un equipo (opcional, de cualquier departamento).
-- - Un acceso puede tener departamento (mant_accesos.departamento; NULL = todo el barco). Con departamento,
--   el usuario ve todo el barco y edita solo lo de su departamento (p. ej. capitán = jefe de Cubierta).
-- - Pañol y Consumos son de Máquinas. Mi Barco, Herramientas y la foto del barco: solo accesos de todo el barco.

-- =============== EMPRESAS ===============
-- Se crean desde la base (al sumar un cliente); el admin de la empresa solo puede renombrarla.
CREATE TABLE public.mant_empresas (
  id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL,
  creado_en TIMESTAMPTZ DEFAULT now()
);

-- =============== BARCOS (mant_buque: una fila por barco) ===============
CREATE TABLE public.mant_buque (
  id SERIAL PRIMARY KEY,
  empresa_id INTEGER NOT NULL REFERENCES public.mant_empresas(id),  -- no se puede cambiar desde la app (trigger)
  nombre TEXT NOT NULL,
  tipo TEXT,
  astillero TEXT,
  pais_origen TEXT,
  anio_construccion INTEGER,
  fecha_botadura TEXT,
  casco_nro TEXT,
  registro_nro TEXT,
  matricula TEXT,
  senal_distintiva TEXT,
  bandera TEXT DEFAULT 'Uruguay',
  eslora_m NUMERIC,
  eslora_total_m NUMERIC,
  eslora_zdl_m NUMERIC,
  manga_m NUMERIC,
  puntal_m NUMERIC,
  calado_min_m NUMERIC,
  calado_max_m NUMERIC,
  capacidad_dw_t NUMERIC,
  velocidad_nudos NUMERIC,
  sobre_estacas_t NUMERIC,
  tonelaje_total_t NUMERIC,
  desplazamiento_tm NUMERIC,
  trb NUMERIC,
  trn NUMERIC,
  rango_accion_millas NUMERIC,
  capacidad_combustible_litros NUMERIC CONSTRAINT mant_buque_capacidad_combustible_check
    CHECK (capacidad_combustible_litros >= 0),   -- suma de los tanques; % de la tarjeta "Combustible a bordo"
  material_casco TEXT,
  tipo_navegacion TEXT,
  clase_buque TEXT,
  clase_maquina TEXT,
  notas TEXT,
  creado_en TIMESTAMPTZ DEFAULT now(),
  actualizado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_buque_empresa_id_id_key UNIQUE (empresa_id, id)
);

-- =============== ACCESOS (usuario -> empresa/barco, con rol) ===============
-- admin_empresa: sin barco, cubre todos los barcos de su empresa (también los que se agreguen).
-- jefe / operador / lectura: por barco. Un solo rol por usuario y barco.
CREATE TABLE public.mant_accesos (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  empresa_id INTEGER NOT NULL REFERENCES public.mant_empresas(id),
  barco_id INTEGER,
  rol TEXT NOT NULL CONSTRAINT mant_accesos_rol_check
    CHECK (rol IN ('admin_empresa', 'jefe', 'operador', 'lectura')),
  -- NULL = todo el barco; con departamento, ve todo y edita solo ese departamento (el admin siempre es de todo)
  departamento TEXT CONSTRAINT mant_accesos_departamento_check CHECK (departamento IN ('Máquinas', 'Cubierta')),
  creado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_accesos_barco_rol_check CHECK ((rol = 'admin_empresa') = (barco_id IS NULL)),
  CONSTRAINT mant_accesos_departamento_admin_check CHECK (rol <> 'admin_empresa' OR departamento IS NULL),
  -- el barco tiene que ser de esa empresa
  CONSTRAINT mant_accesos_barco_id_fkey FOREIGN KEY (empresa_id, barco_id)
    REFERENCES public.mant_buque(empresa_id, id) ON DELETE CASCADE,
  CONSTRAINT mant_accesos_unico UNIQUE NULLS NOT DISTINCT (user_id, empresa_id, barco_id)
);

-- =============== PERFILES ===============
-- Email de cada usuario (la app no puede leer auth.users) y si tiene que cambiar la contraseña
-- (entró con una temporal). Solo los escribe la Edge Function mant-usuarios; la app los lee.
CREATE TABLE public.mant_perfiles (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  debe_cambiar_clave BOOLEAN NOT NULL DEFAULT false,
  creado_en TIMESTAMPTZ DEFAULT now()
);

-- =============== EQUIPOS (fichas) ===============
-- Los equipos no se borran: se marcan activo = false.
CREATE TABLE public.mant_equipos (
  id SERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL,
  categoria TEXT,
  cantidad INTEGER DEFAULT 1,
  ubicacion_abordo TEXT,
  fabricante TEXT,
  modelo TEXT,
  numero_serie TEXT,
  anio_fab INTEGER,
  anio_instalacion INTEGER,
  datos_tecnicos TEXT,
  potencia_kw NUMERIC,
  potencia_hp NUMERIC,
  consumo_lh NUMERIC,
  rpm_nominal INTEGER,
  voltaje TEXT,
  amperaje TEXT,
  combustible TEXT,
  tipo_refrigeracion TEXT,
  aceite_tipo TEXT,
  capacidad_aceite_l NUMERIC,
  proveedor_local TEXT,
  estado TEXT DEFAULT 'Operativo',
  notas TEXT,
  activo BOOLEAN DEFAULT true,
  critico BOOLEAN NOT NULL DEFAULT false,   -- su falla genera riesgo de seguridad
  departamento TEXT NOT NULL DEFAULT 'Máquinas'
    CONSTRAINT mant_equipos_departamento_check CHECK (departamento IN ('Máquinas', 'Cubierta')),
  mmsi TEXT,                                -- electrónica de Cubierta (opcional)
  id_hex TEXT,                              -- ID HEX de la EPIRB (opcional)
  -- "Toma las horas de": equipo sin horómetro propio (p. ej. una caja reductora) que recibe las mismas horas
  -- que otro del mismo barco cuando se cargan las horas de ese. Sin círculos (trigger mant_equipos_horas_sin_circulo).
  horas_de_id INTEGER,
  creado_en TIMESTAMPTZ DEFAULT now(),
  actualizado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_equipos_barco_id_id_key UNIQUE (barco_id, id),
  CONSTRAINT mant_equipos_horas_de_fkey FOREIGN KEY (barco_id, horas_de_id)
    REFERENCES public.mant_equipos(barco_id, id) ON DELETE SET NULL (horas_de_id),  -- solo del mismo barco
  CONSTRAINT mant_equipos_horas_de_propio_check CHECK (horas_de_id IS NULL OR horas_de_id <> id)
);

-- =============== TAREAS DE MANTENIMIENTO ===============
CREATE TABLE public.mant_tareas (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  equipo TEXT NOT NULL,                     -- nombre del equipo (la app guarda el de la ficha; filtros y exportes usan esto)
  equipo_id INTEGER NOT NULL,               -- equipo del mismo barco (FK compuesta abajo); la ficha y la carga de horas usan esto
  tarea TEXT NOT NULL,
  periodicidad TEXT,                        -- solo para mostrar ("250 hrs", "Mensual", "250 hrs o 6 meses")
  -- Control: 'hrs' (cada_hrs), 'fecha' (cada_meses), 'ambos' (lo que ocurra primero), 'ninguna'
  unidad TEXT CONSTRAINT mant_tareas_unidad_check
    CHECK (unidad IN ('hrs', 'fecha', 'ambos', 'ninguna')) DEFAULT 'hrs',
  cada_hrs NUMERIC CHECK (cada_hrs > 0),    -- intervalo en horas (lo usa el cálculo)
  cada_meses INTEGER CHECK (cada_meses > 0), -- intervalo en meses (lo usa el cálculo)
  hrs_totales NUMERIC DEFAULT 0,
  ult_hrs NUMERIC,
  fecha_ult DATE,
  proxima_hrs NUMERIC,
  proxima_fecha DATE,
  prioridad TEXT CHECK (prioridad IN ('ALTA', 'MEDIA', 'BAJA')) DEFAULT 'MEDIA',
  -- Tipo de trabajo del plan de mantenimiento (descripciones en TIPOS_TRABAJO en index.html):
  -- I Inspección, IL Inspección con toma de luces, O Overhauling, OH Overhaul completo, L Limpieza,
  -- T Chequeo/Test, R Reemplazo, A Análisis, MT Chequeo con Megger, E Engrase/Lubricación
  tipo_trabajo TEXT CONSTRAINT mant_tareas_tipo_trabajo_check
    CHECK (tipo_trabajo IN ('I', 'IL', 'O', 'OH', 'L', 'T', 'R', 'A', 'MT', 'E')),
  -- La tarea es un cambio de aceite del equipo: su último registro cuenta como último cambio en Rellenos
  cambio_aceite BOOLEAN NOT NULL DEFAULT false,
  realizado_por TEXT,
  estado_op TEXT DEFAULT 'Operativo',
  observaciones TEXT,
  activa BOOLEAN DEFAULT true,
  -- Postergación: mientras postergada_hasta sea hoy o futura, la tarea no cuenta en las alertas del Dashboard
  postergada_hasta DATE,
  motivo_postergacion TEXT,
  creada_en TIMESTAMPTZ DEFAULT now(),
  actualizada_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_tareas_postergacion_check
    CHECK ((postergada_hasta IS NULL) = (motivo_postergacion IS NULL)),
  -- Cada tipo de control tiene su intervalo
  CONSTRAINT mant_tareas_control_check CHECK (
    (unidad NOT IN ('hrs', 'ambos') OR cada_hrs IS NOT NULL) AND
    (unidad NOT IN ('fecha', 'ambos') OR cada_meses IS NOT NULL)),
  CONSTRAINT mant_tareas_barco_id_id_key UNIQUE (barco_id, id),
  -- Un equipo con tareas no se puede borrar (se da de baja con activo = false)
  CONSTRAINT mant_tareas_equipo_id_fkey FOREIGN KEY (barco_id, equipo_id)
    REFERENCES public.mant_equipos(barco_id, id)
);

-- =============== HISTORIAL ===============
CREATE TABLE public.mant_historial (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  tarea_id BIGINT NOT NULL,
  fecha_realizado DATE NOT NULL,
  hrs_equipo NUMERIC,
  realizado_por TEXT,
  notas TEXT,
  creado_por UUID REFERENCES auth.users(id) ON DELETE SET NULL,  -- lo pone la base (auth.uid())
  creado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_historial_tarea_id_fkey FOREIGN KEY (barco_id, tarea_id)
    REFERENCES public.mant_tareas(barco_id, id) ON DELETE CASCADE
);

-- =============== REPUESTOS ===============
-- Grupos de repuestos equivalentes (distinta marca, misma función): en Stock se ven como un ítem con la
-- suma de sus miembros y este mínimo (NULL = sin mínimo, no da alerta). mant_barco_crear no los copia.
CREATE TABLE public.mant_grupos_repuestos (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL CHECK (btrim(nombre) <> ''),
  minimo NUMERIC CHECK (minimo >= 0),
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT mant_grupos_repuestos_barco_id_id_key UNIQUE (barco_id, id)
);
CREATE UNIQUE INDEX mant_grupos_repuestos_nombre_unico
  ON public.mant_grupos_repuestos (barco_id, lower(btrim(nombre)));

CREATE TABLE public.mant_repuestos (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL,
  codigo TEXT,
  categoria TEXT,
  subcategoria TEXT,
  cantidad NUMERIC NOT NULL DEFAULT 0,
  minimo NUMERIC NOT NULL DEFAULT 0,
  unidad TEXT DEFAULT 'unidad',
  proveedor TEXT,
  ubicacion TEXT,
  notas TEXT,
  creado_en TIMESTAMPTZ DEFAULT now(),
  actualizado_en TIMESTAMPTZ DEFAULT now(),
  grupo_id BIGINT,  -- grupo de equivalentes; su mínimo reemplaza al de este repuesto
  CONSTRAINT mant_repuestos_barco_id_id_key UNIQUE (barco_id, id),
  CONSTRAINT mant_repuestos_grupo_id_fkey FOREIGN KEY (barco_id, grupo_id)
    REFERENCES public.mant_grupos_repuestos(barco_id, id) ON DELETE SET NULL (grupo_id)
);
CREATE INDEX idx_mant_repuestos_barco_grupo ON public.mant_repuestos (barco_id, grupo_id);

-- =============== MOVIMIENTOS DE STOCK ===============
CREATE TABLE public.mant_movimientos (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  repuesto_id BIGINT NOT NULL,
  tipo TEXT NOT NULL CHECK (tipo IN ('entrada', 'salida', 'ajuste')),
  cantidad NUMERIC NOT NULL,
  motivo TEXT,
  tarea_id BIGINT,
  creado_por UUID REFERENCES auth.users(id) ON DELETE SET NULL,  -- lo pone la base (auth.uid())
  fecha TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_movimientos_repuesto_id_fkey FOREIGN KEY (barco_id, repuesto_id)
    REFERENCES public.mant_repuestos(barco_id, id) ON DELETE CASCADE,
  CONSTRAINT mant_movimientos_tarea_id_fkey FOREIGN KEY (barco_id, tarea_id)
    REFERENCES public.mant_tareas(barco_id, id) ON DELETE SET NULL (tarea_id)
);

-- =============== VÍNCULO TAREA-REPUESTOS ===============
CREATE TABLE public.mant_tarea_repuestos (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  tarea_id BIGINT NOT NULL,
  repuesto_id BIGINT NOT NULL,
  cantidad_usada NUMERIC NOT NULL DEFAULT 1,
  UNIQUE(tarea_id, repuesto_id),            -- la tarea ya es de un barco
  CONSTRAINT mant_tarea_repuestos_tarea_id_fkey FOREIGN KEY (barco_id, tarea_id)
    REFERENCES public.mant_tareas(barco_id, id) ON DELETE CASCADE,
  CONSTRAINT mant_tarea_repuestos_repuesto_id_fkey FOREIGN KEY (barco_id, repuesto_id)
    REFERENCES public.mant_repuestos(barco_id, id) ON DELETE CASCADE
);

-- =============== HERRAMIENTAS ===============
CREATE TABLE public.mant_herramientas (
  id BIGSERIAL PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL,
  marca TEXT,
  cantidad NUMERIC NOT NULL DEFAULT 1,
  ubicacion TEXT,
  notas TEXT,
  creado_en TIMESTAMPTZ DEFAULT now(),
  actualizado_en TIMESTAMPTZ DEFAULT now()
);

-- =============== LECTURAS DE HORAS (histórico mensual) ===============
-- Una fila por equipo cada vez que se guardan las horas del mes (pestaña Cargar Horas).
-- Se identifica el equipo por NOMBRE, no por id.
CREATE TABLE public.mant_lecturas_horas (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  equipo TEXT NOT NULL,
  fecha DATE NOT NULL,
  horas_mes NUMERIC,                        -- horas sumadas en el mes
  hrs_total NUMERIC,                        -- horas acumuladas del equipo
  creado_por UUID REFERENCES auth.users(id) ON DELETE SET NULL,  -- lo pone la base (auth.uid())
  creado_en TIMESTAMPTZ DEFAULT now()
);

-- =============== DEFICIENCIAS ===============
-- Averías o fallas detectadas fuera del mantenimiento planificado.
-- Número consecutivo por barco y por año (2026-001, 2026-002...), asignado por el trigger mant_deficiencias_numerar.
CREATE TABLE public.mant_deficiencias (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  anio INT NOT NULL,                        -- lo completa el trigger (año de fecha_detectada)
  numero INT NOT NULL,                      -- lo completa el trigger (último del barco y del año + 1)
  equipo_id INT NOT NULL,                   -- equipo del mismo barco (FK compuesta abajo)
  descripcion TEXT NOT NULL,
  fecha_detectada DATE NOT NULL DEFAULT current_date,
  detectada_por TEXT,
  critica BOOLEAN NOT NULL DEFAULT false,
  fecha_limite DATE NOT NULL,               -- la app propone +7 días si es crítica, +60 si no
  estado TEXT NOT NULL DEFAULT 'abierta' CHECK (estado IN ('abierta', 'cerrada')),
  fecha_cierre DATE,
  accion_realizada TEXT,
  creado_por UUID REFERENCES auth.users(id) ON DELETE SET NULL,  -- lo pone la base (auth.uid())
  cerrada_por UUID REFERENCES auth.users(id) ON DELETE SET NULL,  -- quién la cerró (lo pone la base)
  creado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_deficiencias_barco_anio_numero_key UNIQUE (barco_id, anio, numero),
  CONSTRAINT mant_deficiencias_equipo_id_fkey FOREIGN KEY (barco_id, equipo_id)
    REFERENCES public.mant_equipos(barco_id, id),
  CHECK (estado = 'abierta' OR (fecha_cierre IS NOT NULL AND accion_realizada IS NOT NULL))
);

-- =============== TRIPULANTES ===============
-- Tripulación del barco. No se borran: se marcan activo = false (la app oculta sus documentos).
CREATE TABLE public.mant_tripulantes (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL,
  cargo TEXT,
  departamento TEXT NOT NULL CHECK (departamento IN ('Cubierta', 'Máquinas')),  -- lo heredan sus documentos
  activo BOOLEAN NOT NULL DEFAULT true,
  creado_en TIMESTAMPTZ DEFAULT now(),
  actualizado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_tripulantes_barco_id_id_key UNIQUE (barco_id, id)
);

-- =============== CERTIFICADOS ===============
-- Certificados del barco y documentos personales de la tripulación, con sus vencimientos.
-- No se borran: se marcan activo = false.
-- Las categorías también están en la constante CATEGORIAS_CERT de index.html.
-- Con tripulante_id es un documento personal (categoría 'Tripulación'); sin él, es del barco.
CREATE TABLE public.mant_certificados (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL,
  categoria TEXT NOT NULL CONSTRAINT mant_certificados_categoria_check
    CHECK (categoria IN ('Seguridad contra incendios', 'Navegabilidad', 'Comunicaciones', 'Salvavidas', 'Pirotecnia', 'Otros', 'Tripulación')),
  tripulante_id BIGINT,                     -- tripulante del mismo barco (FK compuesta abajo)
  departamento TEXT NOT NULL CHECK (departamento IN ('Cubierta', 'Máquinas')),  -- en documentos personales, el del tripulante (trigger)
  -- Equipo opcional del mismo barco (se ve en su ficha). Puede ser de otro departamento que el certificado
  -- (p. ej. la inspección de la grúa, de Máquinas, la lleva Cubierta). Los documentos personales no tienen.
  equipo_id INTEGER,
  fecha_vencimiento DATE,                  -- NULL = falta cargarlo (certificados copiados al crear un barco)
  dias_aviso INTEGER NOT NULL DEFAULT 30 CHECK (dias_aviso >= 0),
  observaciones TEXT,
  activo BOOLEAN NOT NULL DEFAULT true,
  -- Postergación: mientras postergada_hasta sea hoy o futura, no cuenta en las alertas del Dashboard
  postergada_hasta DATE,
  motivo_postergacion TEXT,
  creado_en TIMESTAMPTZ DEFAULT now(),
  actualizado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_certificados_tripulante_check
    CHECK ((tripulante_id IS NOT NULL) = (categoria = 'Tripulación')),
  CONSTRAINT mant_certificados_postergacion_check
    CHECK ((postergada_hasta IS NULL) = (motivo_postergacion IS NULL)),
  CONSTRAINT mant_certificados_barco_id_id_key UNIQUE (barco_id, id),
  CONSTRAINT mant_certificados_tripulante_id_fkey FOREIGN KEY (barco_id, tripulante_id)
    REFERENCES public.mant_tripulantes(barco_id, id),
  CONSTRAINT mant_certificados_equipo_id_fkey FOREIGN KEY (barco_id, equipo_id)
    REFERENCES public.mant_equipos(barco_id, id) ON DELETE SET NULL (equipo_id),
  CONSTRAINT mant_certificados_equipo_check CHECK (equipo_id IS NULL OR tripulante_id IS NULL)
);

-- Una fila por renovación; la escribe la función mant_certificados_renovar
CREATE TABLE public.mant_certificados_historial (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  certificado_id BIGINT NOT NULL,
  fecha_renovacion DATE NOT NULL,
  vencimiento_anterior DATE NOT NULL,
  vencimiento_nuevo DATE NOT NULL,
  notas TEXT,
  creado_en TIMESTAMPTZ DEFAULT now(),
  CONSTRAINT mant_certificados_historial_certificado_id_fkey FOREIGN KEY (barco_id, certificado_id)
    REFERENCES public.mant_certificados(barco_id, id)
);

-- =============== ÍNDICES ===============
CREATE INDEX idx_mant_cert_hist_certificado ON public.mant_certificados_historial (certificado_id);
CREATE INDEX idx_mant_certificados_tripulante ON public.mant_certificados (tripulante_id);
CREATE INDEX idx_mant_certificados_equipo ON public.mant_certificados (barco_id, equipo_id);
CREATE INDEX idx_mant_equipos_categoria ON public.mant_equipos (categoria);
CREATE INDEX idx_mant_equipos_nombre ON public.mant_equipos (nombre);
-- Nombre único por barco, sin mayúsculas ni espacios de más y contando los dados de baja
-- (las lecturas de horas van por nombre y se mezclarían)
CREATE UNIQUE INDEX mant_equipos_nombre_unico ON public.mant_equipos (barco_id, lower(btrim(nombre)));
CREATE INDEX idx_mant_equipos_barco_horas_de ON public.mant_equipos (barco_id, horas_de_id);
CREATE INDEX idx_mant_tareas_activa ON public.mant_tareas (activa);
CREATE INDEX idx_mant_tareas_equipo ON public.mant_tareas (equipo);
CREATE INDEX idx_mant_tareas_equipo_id ON public.mant_tareas (equipo_id);
CREATE INDEX idx_mant_historial_fecha ON public.mant_historial (fecha_realizado DESC);
CREATE INDEX idx_mant_historial_tarea ON public.mant_historial (tarea_id);
CREATE INDEX idx_mant_repuestos_categoria ON public.mant_repuestos (categoria);
CREATE INDEX idx_mant_repuestos_subcategoria ON public.mant_repuestos (subcategoria);
CREATE INDEX idx_mant_mov_fecha ON public.mant_movimientos (fecha DESC);
CREATE INDEX idx_mant_mov_repuesto ON public.mant_movimientos (repuesto_id);
CREATE INDEX idx_mant_tarea_rep_repuesto ON public.mant_tarea_repuestos (repuesto_id);
CREATE INDEX idx_mant_tarea_rep_tarea ON public.mant_tarea_repuestos (tarea_id);
CREATE INDEX idx_mant_herr_ubicacion ON public.mant_herramientas (ubicacion);
CREATE INDEX idx_mant_deficiencias_equipo ON public.mant_deficiencias (equipo_id);
CREATE INDEX idx_mant_mov_tarea ON public.mant_movimientos (tarea_id);
-- Por barco (en mant_equipos, mant_tareas, mant_repuestos, mant_tripulantes, mant_certificados y
-- mant_deficiencias también sirven los UNIQUE que empiezan por barco_id)
CREATE INDEX idx_mant_tareas_barco_equipo ON public.mant_tareas (barco_id, equipo_id);
CREATE INDEX idx_mant_historial_barco_tarea ON public.mant_historial (barco_id, tarea_id);
CREATE INDEX idx_mant_mov_barco_repuesto ON public.mant_movimientos (barco_id, repuesto_id);
CREATE INDEX idx_mant_mov_barco_tarea ON public.mant_movimientos (barco_id, tarea_id);
CREATE INDEX idx_mant_tarea_rep_barco_tarea ON public.mant_tarea_repuestos (barco_id, tarea_id);
CREATE INDEX idx_mant_tarea_rep_barco_repuesto ON public.mant_tarea_repuestos (barco_id, repuesto_id);
CREATE INDEX idx_mant_herr_barco ON public.mant_herramientas (barco_id);
CREATE INDEX idx_mant_lecturas_barco ON public.mant_lecturas_horas (barco_id);
CREATE INDEX idx_mant_deficiencias_barco_equipo ON public.mant_deficiencias (barco_id, equipo_id);
CREATE INDEX idx_mant_certificados_barco_trip ON public.mant_certificados (barco_id, tripulante_id);
CREATE INDEX idx_mant_cert_hist_barco_cert ON public.mant_certificados_historial (barco_id, certificado_id);
-- Accesos (user_id ya está cubierto por mant_accesos_unico) y autores
CREATE INDEX idx_mant_accesos_empresa_barco ON public.mant_accesos (empresa_id, barco_id);
CREATE INDEX idx_mant_historial_creado_por ON public.mant_historial (creado_por);
CREATE INDEX idx_mant_lecturas_creado_por ON public.mant_lecturas_horas (creado_por);
CREATE INDEX idx_mant_mov_creado_por ON public.mant_movimientos (creado_por);
CREATE INDEX idx_mant_deficiencias_creado_por ON public.mant_deficiencias (creado_por);
CREATE INDEX idx_mant_deficiencias_cerrada_por ON public.mant_deficiencias (cerrada_por);

-- =============== FUNCIONES Y TRIGGERS ===============
-- Fecha de última modificación (mant_tareas usa "actualizada_en"; el resto "actualizado_en")
CREATE OR REPLACE FUNCTION public.mant_update_timestamp()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.actualizada_en = now();
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.mant_update_timestamp_masc()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.actualizado_en = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER mant_tareas_update_timestamp BEFORE UPDATE ON public.mant_tareas
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp();
CREATE TRIGGER trg_mant_buque_upd BEFORE UPDATE ON public.mant_buque
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp_masc();
CREATE TRIGGER trg_mant_equipos_upd BEFORE UPDATE ON public.mant_equipos
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp_masc();
CREATE TRIGGER mant_herramientas_update_timestamp BEFORE UPDATE ON public.mant_herramientas
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp_masc();
CREATE TRIGGER mant_repuestos_update_timestamp BEFORE UPDATE ON public.mant_repuestos
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp_masc();
CREATE TRIGGER trg_mant_certificados_upd BEFORE UPDATE ON public.mant_certificados
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp_masc();
CREATE TRIGGER trg_mant_tripulantes_upd BEFORE UPDATE ON public.mant_tripulantes
  FOR EACH ROW EXECUTE FUNCTION public.mant_update_timestamp_masc();

-- El departamento de un documento personal es siempre el de su tripulante
-- (la FK compuesta garantiza que el tripulante es del mismo barco que el documento)
CREATE OR REPLACE FUNCTION public.mant_certificados_depto_tripulante()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.tripulante_id IS NOT NULL THEN
    SELECT departamento INTO NEW.departamento
      FROM public.mant_tripulantes WHERE id = NEW.tripulante_id;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER mant_certificados_depto_tripulante
  BEFORE INSERT OR UPDATE OF tripulante_id, departamento ON public.mant_certificados
  FOR EACH ROW EXECUTE FUNCTION public.mant_certificados_depto_tripulante();

-- Si cambia el departamento de un tripulante, se copia a sus documentos (del mismo barco)
CREATE OR REPLACE FUNCTION public.mant_tripulantes_propagar_depto()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.mant_certificados
     SET departamento = NEW.departamento
   WHERE barco_id = NEW.barco_id AND tripulante_id = NEW.id
     AND departamento IS DISTINCT FROM NEW.departamento;
  RETURN NEW;
END;
$$;

CREATE TRIGGER mant_tripulantes_propagar_depto
  AFTER UPDATE OF departamento ON public.mant_tripulantes
  FOR EACH ROW EXECUTE FUNCTION public.mant_tripulantes_propagar_depto();

REVOKE EXECUTE ON FUNCTION public.mant_certificados_depto_tripulante() FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.mant_tripulantes_propagar_depto() FROM public, anon;

-- Renovación atómica de un certificado: guarda el historial y actualiza el vencimiento en la misma
-- transacción. El vencimiento anterior se toma de la fila guardada. SECURITY INVOKER: RLS aplica.
-- Si tenía postergación, la borra y deja el motivo en las notas del historial.
-- El historial se guarda con el barco del certificado (no con el DEFAULT de barco_id).
CREATE OR REPLACE FUNCTION public.mant_certificados_renovar(
  p_id BIGINT,
  p_fecha_renovacion DATE,
  p_vencimiento_nuevo DATE,
  p_notas TEXT DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_barco INTEGER;
  v_anterior DATE;
  v_post_hasta DATE;
  v_post_motivo TEXT;
  v_notas TEXT;
BEGIN
  SELECT barco_id, fecha_vencimiento, postergada_hasta, motivo_postergacion
    INTO v_barco, v_anterior, v_post_hasta, v_post_motivo
    FROM public.mant_certificados
   WHERE id = p_id AND activo
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Certificado no encontrado';
  END IF;
  IF v_anterior IS NULL THEN
    RAISE EXCEPTION 'El certificado no tiene vencimiento: cargalo primero con Editar' USING ERRCODE = '22023';
  END IF;
  IF p_fecha_renovacion IS NULL OR p_vencimiento_nuevo IS NULL THEN
    RAISE EXCEPTION 'Faltan la fecha de renovación o el nuevo vencimiento';
  END IF;
  -- current_date es UTC (adelantado respecto de Uruguay): nunca rechaza el "hoy" local; el chequeo exacto lo hace la app
  IF p_fecha_renovacion > current_date THEN
    RAISE EXCEPTION 'La fecha de renovación no puede ser posterior a hoy';
  END IF;
  IF p_vencimiento_nuevo <= v_anterior THEN
    RAISE EXCEPTION 'El nuevo vencimiento debe ser posterior al actual (%)', v_anterior;
  END IF;
  v_notas := nullif(trim(p_notas), '');
  IF v_post_hasta IS NOT NULL THEN
    v_notas := concat_ws(' — ', v_notas,
      'Estuvo postergado hasta ' || to_char(v_post_hasta, 'DD/MM/YYYY') || ': ' || v_post_motivo);
  END IF;
  INSERT INTO public.mant_certificados_historial
    (barco_id, certificado_id, fecha_renovacion, vencimiento_anterior, vencimiento_nuevo, notas)
  VALUES (v_barco, p_id, p_fecha_renovacion, v_anterior, p_vencimiento_nuevo, v_notas);
  UPDATE public.mant_certificados
     SET fecha_vencimiento = p_vencimiento_nuevo,
         postergada_hasta = NULL,
         motivo_postergacion = NULL
   WHERE id = p_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.mant_certificados_renovar(BIGINT, DATE, DATE, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.mant_certificados_renovar(BIGINT, DATE, DATE, TEXT) TO authenticated;

-- Numeración consecutiva de deficiencias por barco y por año (según fecha_detectada)
CREATE OR REPLACE FUNCTION public.mant_deficiencias_numerar()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.anio := extract(year FROM NEW.fecha_detectada)::int;
  PERFORM pg_advisory_xact_lock(hashtext('mant_deficiencias:' || NEW.barco_id), NEW.anio);
  SELECT coalesce(max(numero), 0) + 1 INTO NEW.numero
    FROM public.mant_deficiencias WHERE barco_id = NEW.barco_id AND anio = NEW.anio;
  RETURN NEW;
END;
$$;

CREATE TRIGGER mant_deficiencias_numerar BEFORE INSERT ON public.mant_deficiencias
  FOR EACH ROW EXECUTE FUNCTION public.mant_deficiencias_numerar();

-- =============== PERMISOS: FUNCIONES AUXILIARES (esquema mant_priv) ===============
-- mant_priv no está expuesto por la API. Las funciones son SECURITY DEFINER: leen mant_accesos sin pasar por RLS.
-- Niveles: 1 lectura, 2 operador, 3 jefe, 4 admin_empresa (admin_empresa cubre todos los barcos de su empresa).
CREATE SCHEMA mant_priv;
REVOKE ALL ON SCHEMA mant_priv FROM public;
GRANT USAGE ON SCHEMA mant_priv TO authenticated, service_role;

CREATE FUNCTION mant_priv.nivel_rol(p_rol TEXT) RETURNS INTEGER
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_rol WHEN 'admin_empresa' THEN 4 WHEN 'jefe' THEN 3 WHEN 'operador' THEN 2 WHEN 'lectura' THEN 1 ELSE 0 END;
$$;

-- Barcos donde el usuario actual tiene al menos ese nivel en TODO el barco.
-- Ver (nivel 1): cualquier acceso. Más: solo accesos sin departamento (o admin).
CREATE FUNCTION mant_priv.barcos(p_nivel INTEGER) RETURNS INTEGER[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT x.id), '{}') FROM (
    SELECT a.barco_id AS id
      FROM public.mant_accesos a
     WHERE a.user_id = auth.uid() AND a.barco_id IS NOT NULL
       AND mant_priv.nivel_rol(a.rol) >= p_nivel
       AND (a.departamento IS NULL OR p_nivel <= 1)
    UNION
    SELECT b.id
      FROM public.mant_accesos a
      JOIN public.mant_buque b ON b.empresa_id = a.empresa_id
     WHERE a.user_id = auth.uid() AND a.rol = 'admin_empresa'
  ) x;
$$;

-- Barcos donde el usuario tiene ese nivel en un departamento (accesos de todo el barco o de ese departamento).
-- Pañol y Consumos usan barcos_depto(n, 'Máquinas').
CREATE FUNCTION mant_priv.barcos_depto(p_nivel INTEGER, p_depto TEXT) RETURNS INTEGER[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT x.id), '{}') FROM (
    SELECT a.barco_id AS id
      FROM public.mant_accesos a
     WHERE a.user_id = auth.uid() AND a.barco_id IS NOT NULL
       AND mant_priv.nivel_rol(a.rol) >= p_nivel
       AND (a.departamento IS NULL OR a.departamento = p_depto)
    UNION
    SELECT b.id
      FROM public.mant_accesos a
      JOIN public.mant_buque b ON b.empresa_id = a.empresa_id
     WHERE a.user_id = auth.uid() AND a.rol = 'admin_empresa'
  ) x;
$$;

-- Barcos donde el usuario tiene ese nivel en algún departamento (para lo que no se sabe de qué departamento es)
CREATE FUNCTION mant_priv.barcos_alguno(p_nivel INTEGER) RETURNS INTEGER[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT x.id), '{}') FROM (
    SELECT a.barco_id AS id
      FROM public.mant_accesos a
     WHERE a.user_id = auth.uid() AND a.barco_id IS NOT NULL
       AND mant_priv.nivel_rol(a.rol) >= p_nivel
    UNION
    SELECT b.id
      FROM public.mant_accesos a
      JOIN public.mant_buque b ON b.empresa_id = a.empresa_id
     WHERE a.user_id = auth.uid() AND a.rol = 'admin_empresa'
  ) x;
$$;

-- Empresas donde el usuario tiene algún acceso / donde es admin
CREATE FUNCTION mant_priv.empresas() RETURNS INTEGER[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT a.empresa_id), '{}') FROM public.mant_accesos a WHERE a.user_id = auth.uid();
$$;
CREATE FUNCTION mant_priv.empresas_admin() RETURNS INTEGER[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT a.empresa_id), '{}') FROM public.mant_accesos a
   WHERE a.user_id = auth.uid() AND a.rol = 'admin_empresa';
$$;

-- Usuarios con algún acceso en las empresas donde el usuario actual es admin (para ver sus perfiles)
CREATE FUNCTION mant_priv.usuarios_admin() RETURNS UUID[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT a.user_id), '{}') FROM public.mant_accesos a
   WHERE a.empresa_id = ANY (mant_priv.empresas_admin());
$$;

-- Nivel del usuario actual en un barco para un departamento: cuentan los accesos de todo el barco y los de
-- ese departamento. Con p_depto NULL (fila sin departamento conocido), solo los de todo el barco.
CREATE FUNCTION mant_priv.nivel_depto(p_barco INTEGER, p_depto TEXT) RETURNS INTEGER
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(max(mant_priv.nivel_rol(a.rol)), 0)
    FROM public.mant_accesos a
   WHERE a.user_id = auth.uid()
     AND (a.departamento IS NULL OR a.departamento = p_depto)
     AND (a.barco_id = p_barco
          OR (a.rol = 'admin_empresa'
              AND a.empresa_id = (SELECT b.empresa_id FROM public.mant_buque b WHERE b.id = p_barco)));
$$;
CREATE FUNCTION mant_priv.puede(p_barco INTEGER, p_depto TEXT, p_nivel INTEGER) RETURNS BOOLEAN
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT mant_priv.nivel_depto(p_barco, p_depto) >= p_nivel;
$$;
-- Nivel en todo el barco
CREATE FUNCTION mant_priv.nivel(p_barco INTEGER) RETURNS INTEGER
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT mant_priv.nivel_depto(p_barco, NULL);
$$;

-- Departamento de una fila según su equipo (NULL si no se encuentra: entonces hace falta acceso de todo el barco).
-- Las políticas de escritura las llaman por fila: mant_priv.puede(barco_id, mant_priv.depto_x(barco_id, x_id), nivel).
CREATE FUNCTION mant_priv.depto_equipo(p_barco INTEGER, p_equipo BIGINT) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.departamento FROM public.mant_equipos e WHERE e.barco_id = p_barco AND e.id = p_equipo;
$$;
-- Las lecturas de horas van por nombre (único por barco, sin mayúsculas ni espacios de más)
CREATE FUNCTION mant_priv.depto_equipo_nombre(p_barco INTEGER, p_nombre TEXT) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.departamento FROM public.mant_equipos e
   WHERE e.barco_id = p_barco AND lower(btrim(e.nombre)) = lower(btrim(p_nombre));
$$;
CREATE FUNCTION mant_priv.depto_tarea(p_barco INTEGER, p_tarea BIGINT) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.departamento FROM public.mant_tareas t
    JOIN public.mant_equipos e ON e.barco_id = t.barco_id AND e.id = t.equipo_id
   WHERE t.barco_id = p_barco AND t.id = p_tarea;
$$;
CREATE FUNCTION mant_priv.depto_deficiencia(p_barco INTEGER, p_deficiencia BIGINT) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.departamento FROM public.mant_deficiencias d
    JOIN public.mant_equipos e ON e.barco_id = d.barco_id AND e.id = d.equipo_id
   WHERE d.barco_id = p_barco AND d.id = p_deficiencia;
$$;
CREATE FUNCTION mant_priv.depto_certificado(p_barco INTEGER, p_certificado BIGINT) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT c.departamento FROM public.mant_certificados c WHERE c.barco_id = p_barco AND c.id = p_certificado;
$$;

-- =============== PERMISOS: TRIGGERS DE AUTOR Y DE CONTROL ===============
-- Todos se saltean cuando no hay usuario de la app (auth.uid() nulo: SQL directo o panel de Supabase).

-- Autor de historial, lecturas de horas y movimientos: siempre el usuario de la sesión, y no se cambia después
CREATE FUNCTION mant_priv.registrar_autor() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.creado_por := auth.uid();
  ELSE
    NEW.creado_por := OLD.creado_por;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER mant_historial_autor BEFORE INSERT OR UPDATE ON public.mant_historial
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_lecturas_horas_autor BEFORE INSERT OR UPDATE ON public.mant_lecturas_horas
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_movimientos_autor BEFORE INSERT OR UPDATE ON public.mant_movimientos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();

-- Deficiencias: autor, quién la cerró (se borra al reabrir) y anio/numero fijos
CREATE FUNCTION mant_priv.deficiencias_autor() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.creado_por := auth.uid();
    NEW.cerrada_por := CASE WHEN NEW.estado = 'cerrada' THEN auth.uid() END;
  ELSE
    IF (NEW.anio, NEW.numero) IS DISTINCT FROM (OLD.anio, OLD.numero) THEN
      RAISE EXCEPTION 'El número de la deficiencia no se puede cambiar' USING ERRCODE = '42501';
    END IF;
    NEW.creado_por := OLD.creado_por;
    IF NEW.estado = 'cerrada' AND OLD.estado = 'abierta' THEN
      NEW.cerrada_por := auth.uid();
    ELSIF NEW.estado = 'abierta' THEN
      NEW.cerrada_por := NULL;
    ELSE
      NEW.cerrada_por := OLD.cerrada_por;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER mant_deficiencias_autor BEFORE INSERT OR UPDATE ON public.mant_deficiencias
  FOR EACH ROW EXECUTE FUNCTION mant_priv.deficiencias_autor();

-- El operador (nivel < jefe) solo cambia el "estado" de una tarea al registrar o cargar horas, no el plan,
-- y puede quitar una postergación al registrar pero no postergar. El plan lo cambia el jefe del departamento
-- del equipo (si la tarea pasa a otro equipo, también del departamento nuevo).
CREATE FUNCTION mant_priv.tareas_control_operador() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_libres TEXT[] := ARRAY['fecha_ult', 'ult_hrs', 'hrs_totales', 'proxima_hrs', 'proxima_fecha', 'realizado_por',
                           'observaciones', 'postergada_hasta', 'motivo_postergacion', 'actualizada_en'];
BEGIN
  IF auth.uid() IS NULL
     OR least(mant_priv.nivel_depto(OLD.barco_id, mant_priv.depto_equipo(OLD.barco_id, OLD.equipo_id)),
              mant_priv.nivel_depto(NEW.barco_id, mant_priv.depto_equipo(NEW.barco_id, NEW.equipo_id))) >= 3 THEN
    RETURN NEW;
  END IF;
  IF (to_jsonb(NEW) - v_libres) IS DISTINCT FROM (to_jsonb(OLD) - v_libres) THEN
    RAISE EXCEPTION 'Sin permiso para cambiar el plan de la tarea' USING ERRCODE = '42501';
  END IF;
  IF NEW.postergada_hasta IS NOT NULL
     AND (NEW.postergada_hasta, NEW.motivo_postergacion) IS DISTINCT FROM (OLD.postergada_hasta, OLD.motivo_postergacion) THEN
    RAISE EXCEPTION 'Sin permiso para postergar tareas' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER mant_tareas_control_operador BEFORE UPDATE ON public.mant_tareas
  FOR EACH ROW EXECUTE FUNCTION mant_priv.tareas_control_operador();

-- El operador solo cambia la cantidad de un repuesto (movimientos de stock). Pañol es de Máquinas.
CREATE FUNCTION mant_priv.repuestos_control_operador() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_libres TEXT[] := ARRAY['cantidad', 'actualizado_en'];
BEGIN
  IF auth.uid() IS NULL OR mant_priv.nivel_depto(OLD.barco_id, 'Máquinas') >= 3 THEN RETURN NEW; END IF;
  IF (to_jsonb(NEW) - v_libres) IS DISTINCT FROM (to_jsonb(OLD) - v_libres) THEN
    RAISE EXCEPTION 'Sin permiso para cambiar el repuesto (solo la cantidad)' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER mant_repuestos_control_operador BEFORE UPDATE ON public.mant_repuestos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.repuestos_control_operador();

-- Un barco no se puede pasar a otra empresa desde la app
CREATE FUNCTION mant_priv.buque_empresa_fija() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NEW.empresa_id IS DISTINCT FROM OLD.empresa_id THEN
    RAISE EXCEPTION 'El barco no se puede pasar a otra empresa' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER mant_buque_empresa_fija BEFORE UPDATE ON public.mant_buque
  FOR EACH ROW EXECUTE FUNCTION mant_priv.buque_empresa_fija();

-- "Toma las horas de" sin círculos: siguiendo la cadena desde el equipo elegido nunca se vuelve a este
CREATE FUNCTION mant_priv.equipos_horas_sin_circulo() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF NEW.horas_de_id IS NULL THEN RETURN NEW; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('mant_equipos_horas_de'), NEW.barco_id);
  IF EXISTS (
    WITH RECURSIVE cadena (id, paso) AS (
      SELECT e.horas_de_id, 1 FROM public.mant_equipos e WHERE e.id = NEW.horas_de_id
      UNION ALL
      SELECT e.horas_de_id, c.paso + 1
        FROM public.mant_equipos e JOIN cadena c ON e.id = c.id
       WHERE c.id IS NOT NULL AND c.id <> NEW.id AND c.paso < 1000
    )
    SELECT 1 FROM cadena WHERE id = NEW.id
  ) THEN
    RAISE EXCEPTION 'Círculo en "Toma las horas de": ese equipo ya toma (directa o indirectamente) las horas de este'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER mant_equipos_horas_sin_circulo BEFORE INSERT OR UPDATE OF horas_de_id ON public.mant_equipos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.equipos_horas_sin_circulo();

-- Al renombrar una ficha, el nombre nuevo pasa a sus tareas (por equipo_id) y a sus lecturas de horas
-- (por el nombre viejo, en ese barco), en la misma transacción. Corre como dueño (SECURITY DEFINER): solo llega
-- acá quien pudo editar la ficha, y las lecturas con el nombre viejo ya no se pueden asociar a su equipo para
-- controlar el departamento. El nombre es único por barco (índice mant_equipos_nombre_unico), así que las
-- lecturas de otra ficha nunca se tocan.
CREATE FUNCTION mant_priv.equipo_renombrar() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.mant_tareas SET equipo = NEW.nombre
   WHERE barco_id = NEW.barco_id AND equipo_id = NEW.id AND equipo IS DISTINCT FROM NEW.nombre;
  UPDATE public.mant_lecturas_horas SET equipo = NEW.nombre
   WHERE barco_id = NEW.barco_id AND equipo = OLD.nombre;
  RETURN NULL;
END;
$$;
CREATE TRIGGER mant_equipos_renombrar AFTER UPDATE OF nombre ON public.mant_equipos
  FOR EACH ROW WHEN (NEW.nombre IS DISTINCT FROM OLD.nombre)
  EXECUTE FUNCTION mant_priv.equipo_renombrar();

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA mant_priv FROM public;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA mant_priv TO authenticated, service_role;

-- =============== ROW LEVEL SECURITY ===============
-- Todo es "TO authenticated": sin sesión (anon) no hay ninguna política ni permisos sobre las tablas.
-- mant_priv.barcos(n) va en un subselect con cast, así Postgres lo calcula una sola vez por consulta.
-- Ver es siempre barcos(1) (cualquier acceso al barco, también los de un departamento).
-- Por tabla: agregar / modificar / borrar, con el nivel mínimo (1 lectura, 2 operador, 3 jefe) y de qué
-- departamento (todo = solo accesos de todo el barco; Máquinas = Pañol y Consumos):
--
--   tabla                          ver agregar modificar borrar  departamento
--   mant_herramientas               1     3        3       3     todo el barco
--   mant_repuestos                  1     3        2       3     Máquinas (el operador solo la cantidad: trigger)
--   mant_grupos_repuestos           1     3        3       3     Máquinas
--   mant_movimientos                1     2        3       3     Máquinas
--   mant_equipos                    1     3        3       3     su columna departamento
--   mant_tripulantes                1     3        3       3     su columna departamento
--   mant_certificados               1     3        3       3     su columna departamento
--   mant_certificados_historial     1     3        3       3     el del certificado (lo escribe mant_certificados_renovar)
--   mant_tareas                     1     3        2       3     el de su equipo (el operador solo el estado: trigger)
--   mant_tarea_repuestos            1     3        3       3     el de la tarea
--   mant_historial                  1     2        3       3     el de la tarea
--   mant_lecturas_horas             1     2        3       3     el del equipo con ese nombre
--
-- Las tres primeras: barco_id = ANY ((SELECT mant_priv.barcos(<n>))::INTEGER[]) (o barcos_depto(<n>, 'Máquinas')),
-- que Postgres calcula una vez por consulta. Las de departamento: mant_priv.puede(barco_id, <departamento>, <n>), por fila.

ALTER TABLE public.mant_empresas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_buque ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_accesos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_equipos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_tareas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_historial ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_repuestos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_movimientos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_tarea_repuestos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_herramientas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_lecturas_horas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_deficiencias ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_certificados ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_certificados_historial ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_tripulantes ENABLE ROW LEVEL SECURITY;

-- Ver: barcos(1) en las once
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['mant_equipos', 'mant_herramientas', 'mant_tripulantes', 'mant_certificados',
                           'mant_certificados_historial', 'mant_tarea_repuestos', 'mant_tareas', 'mant_repuestos',
                           'mant_historial', 'mant_lecturas_horas', 'mant_movimientos'] LOOP
    EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]))',
                   t || '_ver', t);
  END LOOP;
END $$;

-- Herramientas: todo el barco
CREATE POLICY mant_herramientas_agregar ON public.mant_herramientas FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos(3))::INTEGER[]));
CREATE POLICY mant_herramientas_modificar ON public.mant_herramientas FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(3))::INTEGER[]))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos(3))::INTEGER[]));
CREATE POLICY mant_herramientas_borrar ON public.mant_herramientas FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(3))::INTEGER[]));

-- Pañol: Máquinas
CREATE POLICY mant_repuestos_agregar ON public.mant_repuestos FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_repuestos_modificar ON public.mant_repuestos FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_repuestos_borrar ON public.mant_repuestos FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_movimientos_agregar ON public.mant_movimientos FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_movimientos_modificar ON public.mant_movimientos FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_movimientos_borrar ON public.mant_movimientos FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

-- Grupos de repuestos equivalentes (2026-12-03): como mant_repuestos, pero modificar es solo jefe/admin
-- (el operador modifica repuestos solo por la cantidad; un grupo no tiene cantidad)
ALTER TABLE public.mant_grupos_repuestos ENABLE ROW LEVEL SECURITY;
CREATE POLICY mant_grupos_repuestos_ver ON public.mant_grupos_repuestos FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_grupos_repuestos_agregar ON public.mant_grupos_repuestos FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_grupos_repuestos_modificar ON public.mant_grupos_repuestos FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_grupos_repuestos_borrar ON public.mant_grupos_repuestos FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
REVOKE ALL ON public.mant_grupos_repuestos FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_grupos_repuestos TO authenticated;
REVOKE ALL ON SEQUENCE public.mant_grupos_repuestos_id_seq FROM anon, service_role, authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.mant_grupos_repuestos_id_seq TO authenticated;

-- Equipos, certificados y tripulantes: por su columna departamento (cambiar de departamento pide los dos:
-- en la práctica, acceso de todo el barco)
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['mant_equipos', 'mant_certificados', 'mant_tripulantes'] LOOP
    EXECUTE format('CREATE POLICY %I ON public.%I FOR INSERT TO authenticated WITH CHECK (mant_priv.puede(barco_id, departamento, 3))', t || '_agregar', t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR UPDATE TO authenticated USING (mant_priv.puede(barco_id, departamento, 3)) WITH CHECK (mant_priv.puede(barco_id, departamento, 3))', t || '_modificar', t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR DELETE TO authenticated USING (mant_priv.puede(barco_id, departamento, 3))', t || '_borrar', t);
  END LOOP;
END $$;

-- Tareas: por el departamento de su equipo (el operador modifica solo el estado: trigger)
CREATE POLICY mant_tareas_agregar ON public.mant_tareas FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 3));
CREATE POLICY mant_tareas_modificar ON public.mant_tareas FOR UPDATE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 2))
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 2));
CREATE POLICY mant_tareas_borrar ON public.mant_tareas FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 3));

-- Historial y repuestos de cada tarea: por el departamento de la tarea
CREATE POLICY mant_historial_agregar ON public.mant_historial FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 2));
CREATE POLICY mant_historial_modificar ON public.mant_historial FOR UPDATE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3))
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3));
CREATE POLICY mant_historial_borrar ON public.mant_historial FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3));
CREATE POLICY mant_tarea_repuestos_agregar ON public.mant_tarea_repuestos FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3));
CREATE POLICY mant_tarea_repuestos_modificar ON public.mant_tarea_repuestos FOR UPDATE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3))
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3));
CREATE POLICY mant_tarea_repuestos_borrar ON public.mant_tarea_repuestos FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_tarea(barco_id, tarea_id), 3));

-- Lecturas de horas: por el departamento del equipo con ese nombre
CREATE POLICY mant_lecturas_horas_agregar ON public.mant_lecturas_horas FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_equipo_nombre(barco_id, equipo), 2));
CREATE POLICY mant_lecturas_horas_modificar ON public.mant_lecturas_horas FOR UPDATE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_equipo_nombre(barco_id, equipo), 3))
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_equipo_nombre(barco_id, equipo), 3));
CREATE POLICY mant_lecturas_horas_borrar ON public.mant_lecturas_horas FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_equipo_nombre(barco_id, equipo), 3));

-- Renovaciones de certificados: por el departamento del certificado
CREATE POLICY mant_certificados_historial_agregar ON public.mant_certificados_historial FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_certificado(barco_id, certificado_id), 3));
CREATE POLICY mant_certificados_historial_modificar ON public.mant_certificados_historial FOR UPDATE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_certificado(barco_id, certificado_id), 3))
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_certificado(barco_id, certificado_id), 3));
CREATE POLICY mant_certificados_historial_borrar ON public.mant_certificados_historial FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_certificado(barco_id, certificado_id), 3));

-- Deficiencias: por el departamento de su equipo. El operador crea, edita y cierra las abiertas;
-- las cerradas solo las cambia el jefe del departamento o el admin
CREATE POLICY mant_deficiencias_ver ON public.mant_deficiencias FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_deficiencias_agregar ON public.mant_deficiencias FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 2));
CREATE POLICY mant_deficiencias_modificar ON public.mant_deficiencias FOR UPDATE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 3)
         OR (estado = 'abierta' AND mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 2)))
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 2));
CREATE POLICY mant_deficiencias_borrar ON public.mant_deficiencias FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_equipo(barco_id, equipo_id), 3));

-- Barcos: ver los propios (el admin, todos los de su empresa, también el que acaba de crear);
-- editar la ficha el jefe de todo el barco (sin departamento) o el admin; crear barcos el admin en su empresa; borrar, nadie desde la app
CREATE POLICY mant_buque_ver ON public.mant_buque FOR SELECT TO authenticated
  USING (id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[])
         OR empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));
CREATE POLICY mant_buque_agregar ON public.mant_buque FOR INSERT TO authenticated
  WITH CHECK (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));
CREATE POLICY mant_buque_modificar ON public.mant_buque FOR UPDATE TO authenticated
  USING (id = ANY ((SELECT mant_priv.barcos(3))::INTEGER[]))
  WITH CHECK (id = ANY ((SELECT mant_priv.barcos(3))::INTEGER[]));

-- Empresas: ver la propia; el admin la renombra; crear y borrar solo desde la base
CREATE POLICY mant_empresas_ver ON public.mant_empresas FOR SELECT TO authenticated
  USING (id = ANY ((SELECT mant_priv.empresas())::INTEGER[]));
CREATE POLICY mant_empresas_modificar ON public.mant_empresas FOR UPDATE TO authenticated
  USING (id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]))
  WITH CHECK (id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));

-- Accesos: cada uno ve los suyos; el admin ve y administra los de su empresa, menos el propio
-- (así nadie se sube el rol ni se deja afuera por error)
CREATE POLICY mant_accesos_ver ON public.mant_accesos FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()) OR empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));
CREATE POLICY mant_accesos_agregar ON public.mant_accesos FOR INSERT TO authenticated
  WITH CHECK (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]) AND user_id <> (SELECT auth.uid()));
CREATE POLICY mant_accesos_modificar ON public.mant_accesos FOR UPDATE TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]) AND user_id <> (SELECT auth.uid()))
  WITH CHECK (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]) AND user_id <> (SELECT auth.uid()));
CREATE POLICY mant_accesos_borrar ON public.mant_accesos FOR DELETE TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]) AND user_id <> (SELECT auth.uid()));

-- Permisos de tabla: anon no tiene ninguno; authenticated, los cuatro (RLS decide)
REVOKE ALL ON public.mant_empresas, public.mant_accesos FROM anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_empresas, public.mant_accesos TO authenticated;

-- Perfiles: cada uno ve el suyo; el admin, los de los usuarios de su empresa. Nadie los escribe desde la app.
ALTER TABLE public.mant_perfiles ENABLE ROW LEVEL SECURITY;
CREATE POLICY mant_perfiles_ver ON public.mant_perfiles FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()) OR user_id = ANY ((SELECT mant_priv.usuarios_admin())::UUID[]));
REVOKE ALL ON public.mant_perfiles FROM anon, authenticated;
GRANT SELECT ON public.mant_perfiles TO authenticated;

-- La Edge Function mant-usuarios usa la service role, que en este proyecto no tiene permisos de tabla:
-- solo lo que necesita (saber quién es admin y escribir perfiles)
GRANT SELECT ON public.mant_accesos TO service_role;
GRANT SELECT, INSERT, UPDATE ON public.mant_perfiles TO service_role;

-- =============== ADMINISTRACIÓN: FUNCIONES QUE LLAMA LA APP ===============
-- Las dos son SECURITY INVOKER: además de sus controles, las reglas RLS de quien llama vuelven a aplicar.

-- Guardar los accesos de un usuario en una empresa de una sola vez (rol + barcos + departamento). Nunca el propio.
-- p_departamento NULL = todo el barco.
CREATE FUNCTION public.mant_accesos_guardar(p_user UUID, p_empresa INTEGER, p_rol TEXT, p_barcos INTEGER[] DEFAULT '{}',
                                            p_departamento TEXT DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF p_empresa IS NULL OR NOT (p_empresa = ANY (mant_priv.empresas_admin())) THEN
    RAISE EXCEPTION 'Solo el administrador de la empresa puede cambiar accesos' USING ERRCODE = '42501';
  END IF;
  IF p_user = auth.uid() THEN
    RAISE EXCEPTION 'No podés cambiar tu propio acceso' USING ERRCODE = '42501';
  END IF;
  IF p_rol IS NULL OR p_rol NOT IN ('admin_empresa', 'jefe', 'operador', 'lectura') THEN
    RAISE EXCEPTION 'Rol no válido' USING ERRCODE = '22023';
  END IF;
  IF p_departamento IS NOT NULL AND p_departamento NOT IN ('Máquinas', 'Cubierta') THEN
    RAISE EXCEPTION 'Departamento no válido' USING ERRCODE = '22023';
  END IF;
  IF p_rol = 'admin_empresa' AND p_departamento IS NOT NULL THEN
    RAISE EXCEPTION 'El administrador de la empresa es de todos los departamentos' USING ERRCODE = '22023';
  END IF;
  IF p_rol <> 'admin_empresa' AND coalesce(cardinality(p_barcos), 0) = 0 THEN
    RAISE EXCEPTION 'Elegí al menos un barco' USING ERRCODE = '22023';
  END IF;
  IF p_rol <> 'admin_empresa' AND EXISTS (
       SELECT 1 FROM unnest(p_barcos) b(id)
        WHERE NOT EXISTS (SELECT 1 FROM public.mant_buque x WHERE x.id = b.id AND x.empresa_id = p_empresa)) THEN
    RAISE EXCEPTION 'Alguno de los barcos no es de tu empresa' USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.mant_accesos WHERE user_id = p_user AND empresa_id = p_empresa;
  IF p_rol = 'admin_empresa' THEN
    INSERT INTO public.mant_accesos (user_id, empresa_id, rol) VALUES (p_user, p_empresa, p_rol);
  ELSE
    INSERT INTO public.mant_accesos (user_id, empresa_id, barco_id, rol, departamento)
    SELECT DISTINCT p_user, p_empresa, b, p_rol, p_departamento FROM unnest(p_barcos) b;
  END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.mant_accesos_guardar(UUID, INTEGER, TEXT, INTEGER[], TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.mant_accesos_guardar(UUID, INTEGER, TEXT, INTEGER[], TEXT) TO authenticated;

-- Crear un barco, opcionalmente copiando de otro de la misma empresa (todo o nada). Devuelve el id nuevo.
-- p_copiar: 'equipos' (activos, con su departamento; sin n° de serie, años, estado, notas, MMSI ni ID HEX;
-- "Toma las horas de" apunta a los nuevos),
-- 'tareas' (activas de equipos copiados, con el nombre de la ficha, sin últimas fechas ni horas: "sin registrar";
-- exige 'equipos'), 'repuestos' (stock 0), 'herramientas' (cantidad 0),
-- 'certificados' (del barco, no de tripulantes, sin vencimiento; si su equipo se copió, apuntan al nuevo).
-- Nunca copia historial, horas, lecturas, deficiencias, movimientos, tripulantes ni stock.
CREATE FUNCTION public.mant_barco_crear(p_empresa INTEGER, p_ficha JSONB, p_origen INTEGER DEFAULT NULL, p_copiar TEXT[] DEFAULT '{}')
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_id INTEGER;
  v_nuevo INTEGER;
  v_mapa JSONB := '{}';
  e RECORD;
BEGIN
  IF p_empresa IS NULL OR NOT (p_empresa = ANY (mant_priv.empresas_admin())) THEN
    RAISE EXCEPTION 'Solo el administrador de la empresa puede agregar barcos' USING ERRCODE = '42501';
  END IF;
  IF nullif(trim(p_ficha ->> 'nombre'), '') IS NULL THEN
    RAISE EXCEPTION 'Falta el nombre del barco' USING ERRCODE = '22023';
  END IF;
  IF p_origen IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.mant_buque WHERE id = p_origen AND empresa_id = p_empresa) THEN
    RAISE EXCEPTION 'El barco desde el que se copia no es de tu empresa' USING ERRCODE = '42501';
  END IF;
  IF 'tareas' = ANY (p_copiar) AND NOT ('equipos' = ANY (p_copiar)) THEN
    RAISE EXCEPTION 'Para copiar el plan de tareas hay que copiar también los equipos' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.mant_buque (empresa_id, nombre, tipo, astillero, pais_origen, anio_construccion, fecha_botadura,
      casco_nro, registro_nro, matricula, senal_distintiva, bandera, eslora_m, eslora_total_m, eslora_zdl_m, manga_m,
      puntal_m, calado_min_m, calado_max_m, capacidad_dw_t, velocidad_nudos, sobre_estacas_t, tonelaje_total_t,
      desplazamiento_tm, trb, trn, rango_accion_millas, material_casco, tipo_navegacion, clase_buque, clase_maquina, notas)
  SELECT p_empresa, trim(r.nombre), r.tipo, r.astillero, r.pais_origen, r.anio_construccion, r.fecha_botadura,
      r.casco_nro, r.registro_nro, r.matricula, r.senal_distintiva, r.bandera, r.eslora_m, r.eslora_total_m, r.eslora_zdl_m, r.manga_m,
      r.puntal_m, r.calado_min_m, r.calado_max_m, r.capacidad_dw_t, r.velocidad_nudos, r.sobre_estacas_t, r.tonelaje_total_t,
      r.desplazamiento_tm, r.trb, r.trn, r.rango_accion_millas, r.material_casco, r.tipo_navegacion, r.clase_buque, r.clase_maquina, r.notas
    FROM jsonb_populate_record(NULL::public.mant_buque, p_ficha) r
  RETURNING id INTO v_id;

  IF p_origen IS NULL THEN RETURN v_id; END IF;

  IF 'equipos' = ANY (p_copiar) THEN
    FOR e IN SELECT * FROM public.mant_equipos WHERE barco_id = p_origen AND activo ORDER BY id LOOP
      INSERT INTO public.mant_equipos (barco_id, nombre, categoria, cantidad, ubicacion_abordo, fabricante, modelo,
          datos_tecnicos, potencia_kw, potencia_hp, consumo_lh, rpm_nominal, voltaje, amperaje, combustible,
          tipo_refrigeracion, aceite_tipo, capacidad_aceite_l, proveedor_local, critico, departamento)
      VALUES (v_id, e.nombre, e.categoria, e.cantidad, e.ubicacion_abordo, e.fabricante, e.modelo,
          e.datos_tecnicos, e.potencia_kw, e.potencia_hp, e.consumo_lh, e.rpm_nominal, e.voltaje, e.amperaje, e.combustible,
          e.tipo_refrigeracion, e.aceite_tipo, e.capacidad_aceite_l, e.proveedor_local, e.critico, e.departamento)
      RETURNING id INTO v_nuevo;
      v_mapa := v_mapa || jsonb_build_object(e.id::TEXT, v_nuevo);
    END LOOP;
    UPDATE public.mant_equipos n
       SET horas_de_id = (v_mapa ->> o.horas_de_id::TEXT)::INTEGER
      FROM public.mant_equipos o
     WHERE o.barco_id = p_origen AND o.activo AND o.horas_de_id IS NOT NULL
       AND v_mapa ? o.horas_de_id::TEXT
       AND n.id = (v_mapa ->> o.id::TEXT)::INTEGER;
  END IF;

  IF 'tareas' = ANY (p_copiar) THEN
    INSERT INTO public.mant_tareas (barco_id, equipo, equipo_id, tarea, periodicidad, unidad, cada_hrs, cada_meses, prioridad, tipo_trabajo, cambio_aceite)
    SELECT v_id, eq.nombre, (v_mapa ->> t.equipo_id::TEXT)::INTEGER, t.tarea, t.periodicidad, t.unidad, t.cada_hrs, t.cada_meses,
           t.prioridad, t.tipo_trabajo, t.cambio_aceite
      FROM public.mant_tareas t
      JOIN public.mant_equipos eq ON eq.barco_id = t.barco_id AND eq.id = t.equipo_id
     WHERE t.barco_id = p_origen AND t.activa AND v_mapa ? t.equipo_id::TEXT
     ORDER BY t.id;
  END IF;

  IF 'repuestos' = ANY (p_copiar) THEN
    INSERT INTO public.mant_repuestos (barco_id, nombre, codigo, categoria, subcategoria, cantidad, minimo, unidad, proveedor, ubicacion, notas)
    SELECT v_id, r.nombre, r.codigo, r.categoria, r.subcategoria, 0, r.minimo, r.unidad, r.proveedor, r.ubicacion, r.notas
      FROM public.mant_repuestos r WHERE r.barco_id = p_origen ORDER BY r.id;
  END IF;

  IF 'herramientas' = ANY (p_copiar) THEN
    INSERT INTO public.mant_herramientas (barco_id, nombre, marca, cantidad, ubicacion, notas)
    SELECT v_id, h.nombre, h.marca, 0, h.ubicacion, h.notas
      FROM public.mant_herramientas h WHERE h.barco_id = p_origen ORDER BY h.id;
  END IF;

  IF 'certificados' = ANY (p_copiar) THEN
    INSERT INTO public.mant_certificados (barco_id, nombre, categoria, departamento, fecha_vencimiento, dias_aviso, equipo_id)
    SELECT v_id, c.nombre, c.categoria, c.departamento, NULL, c.dias_aviso, (v_mapa ->> c.equipo_id::TEXT)::INTEGER
      FROM public.mant_certificados c
     WHERE c.barco_id = p_origen AND c.activo AND c.tripulante_id IS NULL ORDER BY c.id;
  END IF;

  RETURN v_id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.mant_barco_crear(INTEGER, JSONB, INTEGER, TEXT[]) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.mant_barco_crear(INTEGER, JSONB, INTEGER, TEXT[]) TO authenticated;

-- =============== COMBUSTIBLE ===============
-- Períodos por barco, con fecha desde/hasta (por defecto el mes calendario, o "del 15 al 15"), sus cargas
-- de proveedor y los trasvases (tabla aparte, más abajo). El consumo y el promedio (l/h) los calcula la app.
-- Consumo = inicio + cargado + recibido - entregado - fin (recibido/entregado: trasvases de las fechas del período).
-- inicio_litros lo propone la app desde el fin del período anterior (se guarda; avisa si no coincide).
CREATE TABLE public.mant_combustible_periodos (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  desde DATE NOT NULL,
  hasta DATE NOT NULL,
  inicio_litros NUMERIC NOT NULL CHECK (inicio_litros >= 0),
  fin_litros NUMERIC CHECK (fin_litros >= 0),        -- medido con sonda; NULL = período en curso
  horas_mmpp NUMERIC CHECK (horas_mmpp >= 0),
  horas_mga NUMERIC CHECK (horas_mga >= 0),
  millas NUMERIC CHECK (millas >= 0),
  horas_navegacion NUMERIC CHECK (horas_navegacion >= 0),
  observaciones TEXT,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,                                   -- trigger mant_priv.registrar_autor
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(), -- trigger mant_priv.combustible_actualizado
  actualizado_por UUID,
  CONSTRAINT mant_combustible_periodos_fechas_check CHECK (hasta >= desde),
  CONSTRAINT mant_combustible_periodos_barco_id_id_key UNIQUE (barco_id, id)
);

-- Cargas de proveedor (varias por período); se borran con su período
CREATE TABLE public.mant_combustible_cargas (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  periodo_id BIGINT NOT NULL,
  fecha DATE NOT NULL,                               -- la app exige que caiga dentro del período
  litros NUMERIC NOT NULL CHECK (litros > 0),
  proveedor TEXT,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,                                   -- trigger mant_priv.registrar_autor
  CONSTRAINT mant_combustible_cargas_periodo_fkey FOREIGN KEY (barco_id, periodo_id)
    REFERENCES public.mant_combustible_periodos (barco_id, id) ON DELETE CASCADE
);

CREATE INDEX idx_mant_comb_periodos_barco ON public.mant_combustible_periodos (barco_id, desde);
CREATE INDEX idx_mant_comb_periodos_creado_por ON public.mant_combustible_periodos (creado_por);
CREATE INDEX idx_mant_comb_periodos_actualizado_por ON public.mant_combustible_periodos (actualizado_por);
CREATE INDEX idx_mant_comb_cargas_periodo ON public.mant_combustible_cargas (barco_id, periodo_id);
CREATE INDEX idx_mant_comb_cargas_creado_por ON public.mant_combustible_cargas (creado_por);

-- Dos períodos del mismo barco no se pisan (pueden compartir el día del borde)
CREATE FUNCTION mant_priv.combustible_sin_solape() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('mant_combustible_periodos'), NEW.barco_id);
  IF EXISTS (
    SELECT 1 FROM public.mant_combustible_periodos p
     WHERE p.barco_id = NEW.barco_id AND p.id <> NEW.id
       AND p.desde < NEW.hasta AND p.hasta > NEW.desde
  ) THEN
    RAISE EXCEPTION 'El período se superpone con otro período de combustible del barco' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

-- Quién y cuándo modificó el período por última vez
CREATE FUNCTION mant_priv.combustible_actualizado() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  NEW.actualizado_en := now();
  IF auth.uid() IS NOT NULL THEN
    NEW.actualizado_por := auth.uid();
  ELSIF TG_OP = 'UPDATE' THEN
    NEW.actualizado_por := OLD.actualizado_por;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.combustible_sin_solape(), mant_priv.combustible_actualizado() FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.combustible_sin_solape(), mant_priv.combustible_actualizado() TO authenticated, service_role;

CREATE TRIGGER mant_combustible_periodos_sin_solape BEFORE INSERT OR UPDATE ON public.mant_combustible_periodos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_sin_solape();
CREATE TRIGGER mant_combustible_periodos_autor BEFORE INSERT OR UPDATE ON public.mant_combustible_periodos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_combustible_periodos_actualizado BEFORE INSERT OR UPDATE ON public.mant_combustible_periodos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();
CREATE TRIGGER mant_combustible_cargas_autor BEFORE INSERT OR UPDATE ON public.mant_combustible_cargas
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();

-- Permisos: ver lectura+; agregar y editar operador+, pero el operador solo períodos EN CURSO (sin fin_litros)
-- y las cargas de esos períodos; jefe y admin, cualquiera; borrar períodos, jefe y admin.
-- En la modificación, USING mira la fila como estaba (en curso) y WITH CHECK deja que el operador cargue el fin.
-- (La pestaña de la app, por ahora, la ve solo el admin: puedeVerCombustible() en index.html.)
ALTER TABLE public.mant_combustible_periodos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_combustible_cargas ENABLE ROW LEVEL SECURITY;

CREATE POLICY mant_combustible_periodos_ver ON public.mant_combustible_periodos FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_combustible_periodos_agregar ON public.mant_combustible_periodos FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
              OR (fin_litros IS NULL AND barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[])));
CREATE POLICY mant_combustible_periodos_modificar ON public.mant_combustible_periodos FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
         OR (fin_litros IS NULL AND barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[])))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_combustible_periodos_borrar ON public.mant_combustible_periodos FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

-- Cargas: <en curso> = EXISTS (período del mismo barco con fin_litros IS NULL)
--   agregar / modificar (USING y WITH CHECK) / borrar:  barcos(3)  OR  (barcos(2) AND <en curso>)
CREATE POLICY mant_combustible_cargas_ver ON public.mant_combustible_cargas FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_combustible_cargas_agregar ON public.mant_combustible_cargas FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
              OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[])
                  AND EXISTS (SELECT 1 FROM public.mant_combustible_periodos p
                               WHERE p.barco_id = mant_combustible_cargas.barco_id
                                 AND p.id = mant_combustible_cargas.periodo_id AND p.fin_litros IS NULL)));
CREATE POLICY mant_combustible_cargas_modificar ON public.mant_combustible_cargas FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
         OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[])
             AND EXISTS (SELECT 1 FROM public.mant_combustible_periodos p
                          WHERE p.barco_id = mant_combustible_cargas.barco_id
                            AND p.id = mant_combustible_cargas.periodo_id AND p.fin_litros IS NULL)))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
              OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[])
                  AND EXISTS (SELECT 1 FROM public.mant_combustible_periodos p
                               WHERE p.barco_id = mant_combustible_cargas.barco_id
                                 AND p.id = mant_combustible_cargas.periodo_id AND p.fin_litros IS NULL)));
CREATE POLICY mant_combustible_cargas_borrar ON public.mant_combustible_cargas FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
         OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[])
             AND EXISTS (SELECT 1 FROM public.mant_combustible_periodos p
                          WHERE p.barco_id = mant_combustible_cargas.barco_id
                            AND p.id = mant_combustible_cargas.periodo_id AND p.fin_litros IS NULL)));

-- Permisos de tabla: anon y service_role ninguno; authenticated solo los cuatro (RLS decide)
REVOKE ALL ON public.mant_combustible_periodos, public.mant_combustible_cargas FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_combustible_periodos, public.mant_combustible_cargas TO authenticated;

-- Trasvases de combustible. Se cargan una vez: entre dos barcos del sistema (de la misma empresa) cuentan en
-- los dos; con un buque de afuera (otro_buque, por nombre) cuentan solo en el barco del sistema.
-- No se atan a un período: cada barco los cuenta en el suyo según la fecha (mant_priv.periodo_combustible:
-- en el día compartido "del 15 al 15", el período que empieza ese día). La app usa la misma regla.
CREATE TABLE public.mant_combustible_trasvases (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  origen_barco_id INTEGER REFERENCES public.mant_buque(id),   -- entrega; NULL = buque fuera del sistema
  destino_barco_id INTEGER REFERENCES public.mant_buque(id),  -- recibe; NULL = buque fuera del sistema
  otro_buque TEXT,                                            -- nombre del buque fuera del sistema
  fecha DATE NOT NULL,
  litros NUMERIC NOT NULL CHECK (litros > 0),
  notas TEXT,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,                                   -- trigger mant_priv.registrar_autor
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(), -- trigger mant_priv.combustible_actualizado
  actualizado_por UUID,
  -- Entre dos barcos del sistema (distintos), o un barco del sistema y uno de afuera con nombre
  CONSTRAINT mant_combustible_trasvases_lados_check CHECK (
    (origen_barco_id IS NOT NULL AND destino_barco_id IS NOT NULL AND origen_barco_id <> destino_barco_id AND otro_buque IS NULL)
    OR (num_nonnulls(origen_barco_id, destino_barco_id) = 1 AND NULLIF(btrim(otro_buque), '') IS NOT NULL)
  )
);
CREATE INDEX idx_mant_comb_trasv_origen ON public.mant_combustible_trasvases (origen_barco_id, fecha);
CREATE INDEX idx_mant_comb_trasv_destino ON public.mant_combustible_trasvases (destino_barco_id, fecha);
CREATE INDEX idx_mant_comb_trasv_creado_por ON public.mant_combustible_trasvases (creado_por);
CREATE INDEX idx_mant_comb_trasv_actualizado_por ON public.mant_combustible_trasvases (actualizado_por);

-- Período de un barco en el que cae una fecha (en el día compartido, el que empieza ese día)
CREATE FUNCTION mant_priv.periodo_combustible(p_barco INTEGER, p_fecha DATE)
RETURNS BIGINT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p.id FROM public.mant_combustible_periodos p
   WHERE p.barco_id = p_barco AND p.desde <= p_fecha AND p.hasta >= p_fecha
   ORDER BY p.desde DESC, p.id DESC LIMIT 1;
$$;

-- Un lado del trasvase se puede tocar si no es del sistema, si el usuario es jefe/admin de ese barco,
-- o si el período de esa fecha en ese barco está en curso (o todavía no existe).
-- Además el usuario tiene que ser operador o más en al menos uno de los dos barcos.
-- Así nadie cambia un período cerrado de un barco donde no es jefe.
CREATE FUNCTION mant_priv.trasvase_permitido(p_origen INTEGER, p_destino INTEGER, p_fecha DATE)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (mant_priv.nivel_depto(p_origen, 'Máquinas') >= 2 OR mant_priv.nivel_depto(p_destino, 'Máquinas') >= 2)
     AND (SELECT bool_and(
            b IS NULL
            OR mant_priv.nivel_depto(b, 'Máquinas') >= 3
            OR NOT EXISTS (SELECT 1 FROM public.mant_combustible_periodos p
                            WHERE p.id = mant_priv.periodo_combustible(b, p_fecha) AND p.fin_litros IS NOT NULL))
            FROM unnest(ARRAY[p_origen, p_destino]) AS l(b));
$$;

-- Los dos barcos del sistema tienen que ser de la misma empresa (SECURITY DEFINER: el usuario puede no ver el
-- otro barco); además limpia los espacios del nombre del buque de afuera
CREATE FUNCTION mant_priv.combustible_trasvase_misma_empresa() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.origen_barco_id IS NOT NULL AND NEW.destino_barco_id IS NOT NULL
     AND (SELECT empresa_id FROM public.mant_buque WHERE id = NEW.origen_barco_id)
         IS DISTINCT FROM (SELECT empresa_id FROM public.mant_buque WHERE id = NEW.destino_barco_id) THEN
    RAISE EXCEPTION 'Los trasvases entre barcos del sistema tienen que ser de la misma empresa' USING ERRCODE = '23514';
  END IF;
  NEW.otro_buque := NULLIF(btrim(NEW.otro_buque), '');
  RETURN NEW;
END;
$$;

-- Barcos de las empresas del usuario (solo id y nombre): para elegir el otro barco de un trasvase y mostrar su
-- nombre aunque el usuario no tenga acceso a ese barco. La de public es SECURITY INVOKER y llama a la de mant_priv.
CREATE FUNCTION mant_priv.barcos_empresa()
RETURNS TABLE (id INTEGER, nombre TEXT) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT b.id, b.nombre FROM public.mant_buque b
   WHERE b.empresa_id = ANY (mant_priv.empresas())
   ORDER BY b.nombre, b.id;
$$;
CREATE FUNCTION public.mant_combustible_barcos()
RETURNS TABLE (id INTEGER, nombre TEXT) LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
  SELECT * FROM mant_priv.barcos_empresa();
$$;

REVOKE EXECUTE ON FUNCTION mant_priv.periodo_combustible(INTEGER, DATE), mant_priv.trasvase_permitido(INTEGER, INTEGER, DATE),
  mant_priv.combustible_trasvase_misma_empresa(), mant_priv.barcos_empresa() FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.periodo_combustible(INTEGER, DATE), mant_priv.trasvase_permitido(INTEGER, INTEGER, DATE),
  mant_priv.combustible_trasvase_misma_empresa(), mant_priv.barcos_empresa() TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.mant_combustible_barcos() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.mant_combustible_barcos() TO authenticated;

CREATE TRIGGER mant_combustible_trasvases_misma_empresa BEFORE INSERT OR UPDATE ON public.mant_combustible_trasvases
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_trasvase_misma_empresa();
CREATE TRIGGER mant_combustible_trasvases_autor BEFORE INSERT OR UPDATE ON public.mant_combustible_trasvases
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_combustible_trasvases_actualizado BEFORE INSERT OR UPDATE ON public.mant_combustible_trasvases
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();

-- Ver: quien tenga acceso a cualquiera de los dos barcos. Agregar, modificar (fila vieja y nueva) y borrar:
-- mant_priv.trasvase_permitido
ALTER TABLE public.mant_combustible_trasvases ENABLE ROW LEVEL SECURITY;
CREATE POLICY mant_combustible_trasvases_ver ON public.mant_combustible_trasvases FOR SELECT TO authenticated
  USING (origen_barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[])
         OR destino_barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_combustible_trasvases_agregar ON public.mant_combustible_trasvases FOR INSERT TO authenticated
  WITH CHECK (mant_priv.trasvase_permitido(origen_barco_id, destino_barco_id, fecha));
CREATE POLICY mant_combustible_trasvases_modificar ON public.mant_combustible_trasvases FOR UPDATE TO authenticated
  USING (mant_priv.trasvase_permitido(origen_barco_id, destino_barco_id, fecha))
  WITH CHECK (mant_priv.trasvase_permitido(origen_barco_id, destino_barco_id, fecha));
CREATE POLICY mant_combustible_trasvases_borrar ON public.mant_combustible_trasvases FOR DELETE TO authenticated
  USING (mant_priv.trasvase_permitido(origen_barco_id, destino_barco_id, fecha));

REVOKE ALL ON public.mant_combustible_trasvases FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_combustible_trasvases TO authenticated;

-- =============== SONDAS (etapa 1) ===============
-- Cuaderno de sondas: tanques del barco y, por fecha, los litros de cada uno. Tanque sin medir = sin lectura
-- (distinto de 0). Una sonda por día y por barco. Los servicios también están en SERVICIOS_TANQUE (index.html).
CREATE TABLE public.mant_tanques (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  codigo TEXT NOT NULL CHECK (btrim(codigo) <> ''),          -- ej. "TK 5"
  servicio TEXT NOT NULL CONSTRAINT mant_tanques_servicio_check
    CHECK (servicio IN ('Combustible', 'Aceite motor', 'Aceite hidráulico', 'Lastre', 'Agua dulce', 'Séptico', 'Sludge', 'Otro')),
  contenido TEXT,                                            -- texto libre, ej. "Mobil Delvac 15W40"
  capacidad_litros NUMERIC NOT NULL CHECK (capacidad_litros > 0),
  orden INTEGER NOT NULL DEFAULT 0,                          -- orden de las columnas
  activo BOOLEAN NOT NULL DEFAULT true,                      -- dar de baja, no borrar (conserva sus lecturas)
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  actualizado_por UUID,
  CONSTRAINT mant_tanques_codigo_key UNIQUE (barco_id, codigo),
  CONSTRAINT mant_tanques_barco_id_id_key UNIQUE (barco_id, id)
);

CREATE TABLE public.mant_sondas (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  fecha DATE NOT NULL,
  observaciones TEXT,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  actualizado_por UUID,
  CONSTRAINT mant_sondas_fecha_key UNIQUE (barco_id, fecha),       -- una sonda por día y por barco
  CONSTRAINT mant_sondas_barco_id_id_key UNIQUE (barco_id, id)
);

-- Litros de un tanque en una sonda; se borran con la sonda. Mayor que la capacidad se acepta (la app avisa).
CREATE TABLE public.mant_sondas_lecturas (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  sonda_id BIGINT NOT NULL,
  tanque_id BIGINT NOT NULL,
  litros NUMERIC NOT NULL CHECK (litros >= 0),
  CONSTRAINT mant_sondas_lecturas_unica UNIQUE (sonda_id, tanque_id),
  CONSTRAINT mant_sondas_lecturas_sonda_fkey FOREIGN KEY (barco_id, sonda_id)
    REFERENCES public.mant_sondas (barco_id, id) ON DELETE CASCADE,
  CONSTRAINT mant_sondas_lecturas_tanque_fkey FOREIGN KEY (barco_id, tanque_id)
    REFERENCES public.mant_tanques (barco_id, id)
);

CREATE INDEX idx_mant_tanques_creado_por ON public.mant_tanques (creado_por);
CREATE INDEX idx_mant_tanques_actualizado_por ON public.mant_tanques (actualizado_por);
CREATE INDEX idx_mant_sondas_creado_por ON public.mant_sondas (creado_por);
CREATE INDEX idx_mant_sondas_actualizado_por ON public.mant_sondas (actualizado_por);
CREATE INDEX idx_mant_sondas_lect_sonda ON public.mant_sondas_lecturas (barco_id, sonda_id);
CREATE INDEX idx_mant_sondas_lect_tanque ON public.mant_sondas_lecturas (barco_id, tanque_id);

-- Una sonda se puede cargar/tocar si el usuario es jefe/admin del barco, o si es operador y es la más reciente
-- (ninguna otra sonda del barco con fecha igual o posterior): el operador solo agrega sondas nuevas y edita la última
CREATE FUNCTION mant_priv.sonda_permitida(p_barco INTEGER, p_id BIGINT, p_fecha DATE)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT mant_priv.nivel_depto(p_barco, 'Máquinas') >= 3
      OR (mant_priv.nivel_depto(p_barco, 'Máquinas') >= 2
          AND NOT EXISTS (SELECT 1 FROM public.mant_sondas s
                           WHERE s.barco_id = p_barco AND s.id IS DISTINCT FROM p_id AND s.fecha >= p_fecha));
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.sonda_permitida(INTEGER, BIGINT, DATE) FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.sonda_permitida(INTEGER, BIGINT, DATE) TO authenticated, service_role;

-- Autor y última modificación (las mismas funciones que Combustible)
CREATE TRIGGER mant_tanques_autor BEFORE INSERT OR UPDATE ON public.mant_tanques
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_tanques_actualizado BEFORE INSERT OR UPDATE ON public.mant_tanques
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();
CREATE TRIGGER mant_sondas_autor BEFORE INSERT OR UPDATE ON public.mant_sondas
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_sondas_actualizado BEFORE INSERT OR UPDATE ON public.mant_sondas
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();

ALTER TABLE public.mant_tanques ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_sondas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_sondas_lecturas ENABLE ROW LEVEL SECURITY;

-- Tanques: ver todos los roles; agregar, editar, dar de baja y borrar jefe/admin (la app no borra)
CREATE POLICY mant_tanques_ver ON public.mant_tanques FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_tanques_agregar ON public.mant_tanques FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_tanques_modificar ON public.mant_tanques FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_tanques_borrar ON public.mant_tanques FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

-- Sondas: ver todos; cargar y editar según mant_priv.sonda_permitida; borrar jefe/admin
CREATE POLICY mant_sondas_ver ON public.mant_sondas FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_sondas_agregar ON public.mant_sondas FOR INSERT TO authenticated
  WITH CHECK (mant_priv.sonda_permitida(barco_id, id, fecha));
CREATE POLICY mant_sondas_modificar ON public.mant_sondas FOR UPDATE TO authenticated
  USING (mant_priv.sonda_permitida(barco_id, id, fecha))
  WITH CHECK (mant_priv.sonda_permitida(barco_id, id, fecha));
CREATE POLICY mant_sondas_borrar ON public.mant_sondas FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

-- Lecturas: ver todos; agregar, cambiar y quitar ("sin medir") con el permiso de su sonda:
--   <su sonda> = EXISTS (sonda del mismo barco y id, con mant_priv.sonda_permitida(barco, id, fecha))
CREATE POLICY mant_sondas_lecturas_ver ON public.mant_sondas_lecturas FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_sondas_lecturas_agregar ON public.mant_sondas_lecturas FOR INSERT TO authenticated
  WITH CHECK (EXISTS (SELECT 1 FROM public.mant_sondas s WHERE s.barco_id = mant_sondas_lecturas.barco_id
                       AND s.id = mant_sondas_lecturas.sonda_id AND mant_priv.sonda_permitida(s.barco_id, s.id, s.fecha)));
CREATE POLICY mant_sondas_lecturas_modificar ON public.mant_sondas_lecturas FOR UPDATE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.mant_sondas s WHERE s.barco_id = mant_sondas_lecturas.barco_id
                  AND s.id = mant_sondas_lecturas.sonda_id AND mant_priv.sonda_permitida(s.barco_id, s.id, s.fecha)))
  WITH CHECK (EXISTS (SELECT 1 FROM public.mant_sondas s WHERE s.barco_id = mant_sondas_lecturas.barco_id
                       AND s.id = mant_sondas_lecturas.sonda_id AND mant_priv.sonda_permitida(s.barco_id, s.id, s.fecha)));
CREATE POLICY mant_sondas_lecturas_borrar ON public.mant_sondas_lecturas FOR DELETE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.mant_sondas s WHERE s.barco_id = mant_sondas_lecturas.barco_id
                  AND s.id = mant_sondas_lecturas.sonda_id AND mant_priv.sonda_permitida(s.barco_id, s.id, s.fecha)));

REVOKE ALL ON public.mant_tanques, public.mant_sondas, public.mant_sondas_lecturas FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_tanques, public.mant_sondas, public.mant_sondas_lecturas TO authenticated;

-- =============== RELLENOS DE ACEITE ===============
-- Lista de aceites del barco (dónde se guardan: un tanque de mant_tanques o tambor/bidón), el aceite de cada
-- equipo (mant_equipos.aceite_id, más abajo) y el registro de rellenos y cambios de aceite por equipo.
-- Los tipos también están en TIPOS_ACEITE (index.html).
CREATE TABLE public.mant_aceites (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  nombre TEXT NOT NULL CHECK (btrim(nombre) <> ''),
  tipo TEXT NOT NULL CONSTRAINT mant_aceites_tipo_check CHECK (tipo IN ('motor', 'hidráulico', 'compresor', 'otro')),
  tanque_id BIGINT,                                          -- dónde se guarda; NULL = tambor/bidón
  activo BOOLEAN NOT NULL DEFAULT true,                      -- dar de baja, no borrar
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  actualizado_por UUID,
  CONSTRAINT mant_aceites_nombre_key UNIQUE (barco_id, nombre),
  CONSTRAINT mant_aceites_barco_id_id_key UNIQUE (barco_id, id),
  CONSTRAINT mant_aceites_tanque_fkey FOREIGN KEY (barco_id, tanque_id) REFERENCES public.mant_tanques (barco_id, id)
);

-- Aceite de cada equipo (se propone al cargar un relleno). Campo agregado a mant_equipos, vacío por defecto
-- (en el CREATE TABLE de mant_equipos de arriba no figura: se agregó después).
ALTER TABLE public.mant_equipos ADD COLUMN aceite_id BIGINT;
ALTER TABLE public.mant_equipos ADD CONSTRAINT mant_equipos_aceite_fkey
  FOREIGN KEY (barco_id, aceite_id) REFERENCES public.mant_aceites (barco_id, id);

CREATE TABLE public.mant_rellenos (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  fecha DATE NOT NULL,
  equipo_id INTEGER NOT NULL,
  aceite_id BIGINT NOT NULL,
  litros NUMERIC NOT NULL CHECK (litros > 0),
  tipo TEXT NOT NULL CONSTRAINT mant_rellenos_tipo_check CHECK (tipo IN ('Relleno', 'Cambio')),
  observaciones TEXT,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),              -- no se cambia al editar (trigger)
  creado_por UUID,
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  actualizado_por UUID,
  CONSTRAINT mant_rellenos_equipo_fkey FOREIGN KEY (barco_id, equipo_id) REFERENCES public.mant_equipos (barco_id, id),
  CONSTRAINT mant_rellenos_aceite_fkey FOREIGN KEY (barco_id, aceite_id) REFERENCES public.mant_aceites (barco_id, id)
);

CREATE INDEX idx_mant_equipos_barco_aceite ON public.mant_equipos (barco_id, aceite_id);
CREATE INDEX idx_mant_aceites_tanque ON public.mant_aceites (barco_id, tanque_id);
CREATE INDEX idx_mant_aceites_creado_por ON public.mant_aceites (creado_por);
CREATE INDEX idx_mant_aceites_actualizado_por ON public.mant_aceites (actualizado_por);
CREATE INDEX idx_mant_rellenos_barco_fecha ON public.mant_rellenos (barco_id, fecha);
CREATE INDEX idx_mant_rellenos_equipo ON public.mant_rellenos (barco_id, equipo_id);
CREATE INDEX idx_mant_rellenos_aceite ON public.mant_rellenos (barco_id, aceite_id);
CREATE INDEX idx_mant_rellenos_creado_por ON public.mant_rellenos (creado_por);
CREATE INDEX idx_mant_rellenos_actualizado_por ON public.mant_rellenos (actualizado_por);

-- La fecha de carga no se cambia al editar (de ella depende "lo suyo del mismo día" del operador)
CREATE FUNCTION mant_priv.conservar_creado_en() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  NEW.creado_en := OLD.creado_en;
  RETURN NEW;
END;
$$;
-- Operador: un relleno que cargó él, el mismo día (hora de Uruguay) en que lo cargó
CREATE FUNCTION mant_priv.relleno_propio_del_dia(p_creado_por UUID, p_creado_en TIMESTAMPTZ)
RETURNS BOOLEAN LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT p_creado_por = auth.uid()
     AND (p_creado_en AT TIME ZONE 'America/Montevideo')::date = (now() AT TIME ZONE 'America/Montevideo')::date;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.conservar_creado_en(), mant_priv.relleno_propio_del_dia(UUID, TIMESTAMPTZ) FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.conservar_creado_en(), mant_priv.relleno_propio_del_dia(UUID, TIMESTAMPTZ) TO authenticated, service_role;

CREATE TRIGGER mant_aceites_autor BEFORE INSERT OR UPDATE ON public.mant_aceites
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_aceites_actualizado BEFORE INSERT OR UPDATE ON public.mant_aceites
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();
CREATE TRIGGER mant_rellenos_autor BEFORE INSERT OR UPDATE ON public.mant_rellenos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_rellenos_actualizado BEFORE INSERT OR UPDATE ON public.mant_rellenos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();
CREATE TRIGGER mant_rellenos_creado_en BEFORE UPDATE ON public.mant_rellenos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.conservar_creado_en();

ALTER TABLE public.mant_aceites ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_rellenos ENABLE ROW LEVEL SECURITY;

-- Aceites: ver todos los roles; agregar, editar, dar de baja y borrar jefe/admin
CREATE POLICY mant_aceites_ver ON public.mant_aceites FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_aceites_agregar ON public.mant_aceites FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_aceites_modificar ON public.mant_aceites FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_aceites_borrar ON public.mant_aceites FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

-- Rellenos: ver todos; cargar operador+; editar jefe/admin cualquiera, operador solo lo suyo del mismo día;
-- borrar jefe/admin
CREATE POLICY mant_rellenos_ver ON public.mant_rellenos FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_rellenos_agregar ON public.mant_rellenos FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_rellenos_modificar ON public.mant_rellenos FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
         OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]) AND mant_priv.relleno_propio_del_dia(creado_por, creado_en)))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
              OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]) AND mant_priv.relleno_propio_del_dia(creado_por, creado_en)));
CREATE POLICY mant_rellenos_borrar ON public.mant_rellenos FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

REVOKE ALL ON public.mant_aceites, public.mant_rellenos FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_aceites, public.mant_rellenos TO authenticated;

-- =============== CONSUMO DE ACEITE POR SONDA ===============
-- Uso de cada tanque de aceite: Reserva (de ahí se rellenan los equipos) o Sistema (depósito de un sistema,
-- el nivel debería mantenerse). Campo agregado a mant_tanques, vacío por defecto
-- (en el CREATE TABLE de mant_tanques de arriba no figura: se agregó después).
ALTER TABLE public.mant_tanques ADD COLUMN uso_aceite TEXT;
ALTER TABLE public.mant_tanques ADD CONSTRAINT mant_tanques_uso_aceite_check CHECK (
  uso_aceite IS NULL
  OR (uso_aceite IN ('Reserva', 'Sistema') AND servicio IN ('Aceite motor', 'Aceite hidráulico'))
);

-- Aceite que entra a un tanque de aceite (de un proveedor o de un tambor/bidón).
-- Los cálculos de consumo los hace la app; no se guardan.
CREATE TABLE public.mant_cargas_aceite (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  fecha DATE NOT NULL,
  tanque_id BIGINT NOT NULL,
  litros NUMERIC NOT NULL CHECK (litros > 0),
  origen TEXT NOT NULL CONSTRAINT mant_cargas_aceite_origen_check CHECK (origen IN ('Proveedor', 'Tambor/bidón')),
  observaciones TEXT,                                        -- ej. el nombre del proveedor
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),              -- no se cambia al editar (trigger)
  creado_por UUID,
  actualizado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  actualizado_por UUID,
  CONSTRAINT mant_cargas_aceite_tanque_fkey FOREIGN KEY (barco_id, tanque_id) REFERENCES public.mant_tanques (barco_id, id)
);
CREATE INDEX idx_mant_cargas_aceite_tanque ON public.mant_cargas_aceite (barco_id, tanque_id, fecha);
CREATE INDEX idx_mant_cargas_aceite_creado_por ON public.mant_cargas_aceite (creado_por);
CREATE INDEX idx_mant_cargas_aceite_actualizado_por ON public.mant_cargas_aceite (actualizado_por);

-- Solo a tanques de aceite
CREATE FUNCTION mant_priv.carga_aceite_tanque_valido() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.mant_tanques t WHERE t.id = NEW.tanque_id AND t.barco_id = NEW.barco_id
                  AND t.servicio IN ('Aceite motor', 'Aceite hidráulico')) THEN
    RAISE EXCEPTION 'Las cargas de aceite son solo a tanques de aceite' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.carga_aceite_tanque_valido() FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.carga_aceite_tanque_valido() TO authenticated, service_role;

CREATE TRIGGER mant_cargas_aceite_tanque_valido BEFORE INSERT OR UPDATE ON public.mant_cargas_aceite
  FOR EACH ROW EXECUTE FUNCTION mant_priv.carga_aceite_tanque_valido();
CREATE TRIGGER mant_cargas_aceite_autor BEFORE INSERT OR UPDATE ON public.mant_cargas_aceite
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_cargas_aceite_actualizado BEFORE INSERT OR UPDATE ON public.mant_cargas_aceite
  FOR EACH ROW EXECUTE FUNCTION mant_priv.combustible_actualizado();
CREATE TRIGGER mant_cargas_aceite_creado_en BEFORE UPDATE ON public.mant_cargas_aceite
  FOR EACH ROW EXECUTE FUNCTION mant_priv.conservar_creado_en();

-- Permisos como Rellenos: ver todos; cargar operador+; editar jefe/admin cualquiera, operador solo lo suyo del
-- mismo día; borrar jefe/admin
ALTER TABLE public.mant_cargas_aceite ENABLE ROW LEVEL SECURITY;
CREATE POLICY mant_cargas_aceite_ver ON public.mant_cargas_aceite FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_cargas_aceite_agregar ON public.mant_cargas_aceite FOR INSERT TO authenticated
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]));
CREATE POLICY mant_cargas_aceite_modificar ON public.mant_cargas_aceite FOR UPDATE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
         OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]) AND mant_priv.relleno_propio_del_dia(creado_por, creado_en)))
  WITH CHECK (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[])
              OR (barco_id = ANY ((SELECT mant_priv.barcos_depto(2, 'Máquinas'))::INTEGER[]) AND mant_priv.relleno_propio_del_dia(creado_por, creado_en)));
CREATE POLICY mant_cargas_aceite_borrar ON public.mant_cargas_aceite FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_depto(3, 'Máquinas'))::INTEGER[]));

REVOKE ALL ON public.mant_cargas_aceite FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mant_cargas_aceite TO authenticated;

-- =============== FOTOS (Supabase Storage) ===============
-- Depósito privado mant-fotos: rutas empresa/barco/tipo/archivo.jpg (ej. 1/1/buque/<uuid>.jpg); la miniatura es la
-- misma ruta con _min.jpg. Las fotos se achican en el navegador y se ven solo con enlaces firmados de corta duración.
-- Ruta de la foto del barco: campo agregado a mant_buque, vacío por defecto
-- (en el CREATE TABLE de mant_buque de arriba no figura: se agregó después).
ALTER TABLE public.mant_buque ADD COLUMN foto_ruta TEXT;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('mant-fotos', 'mant-fotos', false, 2097152, ARRAY['image/jpeg']);   -- privado, solo JPG de hasta 2 MB

-- Una ruta empresa/barco/... es válida si la empresa es la del barco y el usuario tiene ese barco con el nivel
-- pedido (1 ver, 2 operador, 3 jefe/admin)
CREATE FUNCTION mant_priv.foto_permitida(p_nombre TEXT, p_nivel INTEGER)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_partes TEXT[] := string_to_array(p_nombre, '/');
  v_empresa INTEGER; v_barco INTEGER;
BEGIN
  IF array_length(v_partes, 1) IS NULL OR array_length(v_partes, 1) < 4
     OR v_partes[1] !~ '^[0-9]{1,9}$' OR v_partes[2] !~ '^[0-9]{1,9}$' THEN
    RETURN false;
  END IF;
  v_empresa := v_partes[1]::INTEGER;
  v_barco := v_partes[2]::INTEGER;
  RETURN EXISTS (SELECT 1 FROM public.mant_buque b WHERE b.id = v_barco AND b.empresa_id = v_empresa)
     AND v_barco = ANY (mant_priv.barcos(p_nivel));
END;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.foto_permitida(TEXT, INTEGER) FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.foto_permitida(TEXT, INTEGER) TO authenticated, service_role;

-- Ver: cualquiera con acceso al barco; subir, cambiar y quitar: jefe y admin (para todos los tipos de carpeta;
-- si un tipo necesita otra regla, por ejemplo deficiencias, se agrega acá)
CREATE POLICY mant_fotos_ver ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'mant-fotos' AND mant_priv.foto_permitida(name, 1));
CREATE POLICY mant_fotos_subir ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'mant-fotos' AND mant_priv.foto_permitida(name, 3));
CREATE POLICY mant_fotos_cambiar ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'mant-fotos' AND mant_priv.foto_permitida(name, 3))
  WITH CHECK (bucket_id = 'mant-fotos' AND mant_priv.foto_permitida(name, 3));
CREATE POLICY mant_fotos_quitar ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'mant-fotos' AND mant_priv.foto_permitida(name, 3));

-- =============== FOTOS DE DEFICIENCIAS ===============
-- Hasta 10 fotos por deficiencia, en mant-fotos bajo empresa/barco/deficiencias/<uuid>.jpg (+ _min.jpg).
-- Agregan operador+ (abiertas y cerradas); borran jefe/admin cualquiera y el operador solo las suyas del día.
-- Storage no deja borrar archivos con SQL: al borrar una foto (o la deficiencia, en cascada) un trigger anota el
-- archivo en mant_fotos_por_borrar y la app lo borra del depósito; la anotación solo se quita si el archivo ya no está.
ALTER TABLE public.mant_deficiencias ADD CONSTRAINT mant_deficiencias_barco_id_id_key UNIQUE (barco_id, id);

CREATE TABLE public.mant_deficiencias_fotos (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  deficiencia_id BIGINT NOT NULL,
  ruta TEXT NOT NULL UNIQUE,                                   -- foto grande en mant-fotos; la miniatura es _min.jpg
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  creado_por UUID,
  CONSTRAINT mant_deficiencias_fotos_def_fkey FOREIGN KEY (barco_id, deficiencia_id)
    REFERENCES public.mant_deficiencias (barco_id, id) ON DELETE CASCADE
);
CREATE INDEX idx_mant_def_fotos_def ON public.mant_deficiencias_fotos (barco_id, deficiencia_id);
CREATE INDEX idx_mant_def_fotos_creado_por ON public.mant_deficiencias_fotos (creado_por);

-- Archivos que quedaron sin fila (foto o deficiencia borrada): la app los borra del depósito y quita la anotación
CREATE TABLE public.mant_fotos_por_borrar (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  ruta TEXT NOT NULL,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_mant_fotos_por_borrar_barco ON public.mant_fotos_por_borrar (barco_id);

-- Al agregar: ruta de la carpeta deficiencias de su empresa/barco, fecha real y como máximo 10 por deficiencia
CREATE FUNCTION mant_priv.deficiencia_foto_validar() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_empresa INTEGER;
BEGIN
  SELECT empresa_id INTO v_empresa FROM public.mant_buque WHERE id = NEW.barco_id;
  IF NEW.ruta !~ ('^' || v_empresa || '/' || NEW.barco_id || '/deficiencias/[0-9A-Za-z-]+\.jpg$') THEN
    RAISE EXCEPTION 'Ruta de foto no válida';
  END IF;
  NEW.creado_en := now();
  PERFORM pg_advisory_xact_lock(hashtext('mant_deficiencias_fotos'), NEW.deficiencia_id::INTEGER);
  IF (SELECT count(*) FROM public.mant_deficiencias_fotos WHERE deficiencia_id = NEW.deficiencia_id) >= 10 THEN
    RAISE EXCEPTION 'La deficiencia ya tiene 10 fotos (el máximo)';
  END IF;
  RETURN NEW;
END;
$$;
-- Al borrar una foto (también en cascada al borrar la deficiencia): anota el archivo para borrarlo del depósito
CREATE FUNCTION mant_priv.deficiencia_foto_anotar_borrado() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO public.mant_fotos_por_borrar (barco_id, ruta) VALUES (OLD.barco_id, OLD.ruta);
  RETURN OLD;
END;
$$;
-- ¿Sigue en el depósito la foto o su miniatura?
CREATE FUNCTION mant_priv.foto_existe(p_ruta TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'mant-fotos'
                 AND name IN (p_ruta, regexp_replace(p_ruta, '\.jpg$', '_min.jpg')));
$$;
-- ¿La usa alguna foto de deficiencia? (p_nombre puede ser la grande o la miniatura)
CREATE FUNCTION mant_priv.foto_deficiencia_en_uso(p_nombre TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.mant_deficiencias_fotos
                 WHERE ruta = regexp_replace(p_nombre, '_min\.jpg$', '.jpg'));
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.deficiencia_foto_validar(), mant_priv.deficiencia_foto_anotar_borrado(),
  mant_priv.foto_existe(TEXT), mant_priv.foto_deficiencia_en_uso(TEXT) FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.deficiencia_foto_validar(), mant_priv.deficiencia_foto_anotar_borrado(),
  mant_priv.foto_existe(TEXT), mant_priv.foto_deficiencia_en_uso(TEXT) TO authenticated, service_role;

CREATE TRIGGER mant_deficiencias_fotos_validar BEFORE INSERT ON public.mant_deficiencias_fotos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.deficiencia_foto_validar();
CREATE TRIGGER mant_deficiencias_fotos_autor BEFORE INSERT ON public.mant_deficiencias_fotos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.registrar_autor();
CREATE TRIGGER mant_deficiencias_fotos_borrado AFTER DELETE ON public.mant_deficiencias_fotos
  FOR EACH ROW EXECUTE FUNCTION mant_priv.deficiencia_foto_anotar_borrado();

ALTER TABLE public.mant_deficiencias_fotos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_fotos_por_borrar ENABLE ROW LEVEL SECURITY;

-- Fotos: ver todos; agregar operador+ (abiertas y cerradas); borrar jefe/admin cualquiera, operador solo las suyas del día
CREATE POLICY mant_def_fotos_ver ON public.mant_deficiencias_fotos FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
-- Agregar y borrar: por el departamento del equipo de la deficiencia
CREATE POLICY mant_def_fotos_agregar ON public.mant_deficiencias_fotos FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_deficiencia(barco_id, deficiencia_id), 2));
CREATE POLICY mant_def_fotos_borrar ON public.mant_deficiencias_fotos FOR DELETE TO authenticated
  USING (mant_priv.puede(barco_id, mant_priv.depto_deficiencia(barco_id, deficiencia_id), 3)
         OR (mant_priv.puede(barco_id, mant_priv.depto_deficiencia(barco_id, deficiencia_id), 2)
             AND mant_priv.relleno_propio_del_dia(creado_por, creado_en)));

-- Por borrar: operador+ de cualquier departamento las ve y quita la anotación solo cuando el archivo ya no
-- está en el depósito
CREATE POLICY mant_fotos_por_borrar_ver ON public.mant_fotos_por_borrar FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_alguno(2))::INTEGER[]));
CREATE POLICY mant_fotos_por_borrar_quitar ON public.mant_fotos_por_borrar FOR DELETE TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos_alguno(2))::INTEGER[]) AND NOT mant_priv.foto_existe(ruta));

REVOKE ALL ON public.mant_deficiencias_fotos, public.mant_fotos_por_borrar FROM anon, service_role, authenticated;
GRANT SELECT, INSERT, DELETE ON public.mant_deficiencias_fotos TO authenticated;
GRANT SELECT, DELETE ON public.mant_fotos_por_borrar TO authenticated;

-- La ruta de un archivo no dice de qué deficiencia es: para la carpeta deficiencias alcanza con el nivel
-- en algún departamento (la fila de mant_deficiencias_fotos sí controla el departamento)
CREATE FUNCTION mant_priv.foto_permitida_def(p_nombre TEXT, p_nivel INTEGER) RETURNS BOOLEAN
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_partes TEXT[] := string_to_array(p_nombre, '/');
  v_empresa INTEGER; v_barco INTEGER;
BEGIN
  IF array_length(v_partes, 1) IS NULL OR array_length(v_partes, 1) < 4
     OR v_partes[1] !~ '^[0-9]{1,9}$' OR v_partes[2] !~ '^[0-9]{1,9}$' THEN
    RETURN false;
  END IF;
  v_empresa := v_partes[1]::INTEGER;
  v_barco := v_partes[2]::INTEGER;
  RETURN EXISTS (SELECT 1 FROM public.mant_buque b WHERE b.id = v_barco AND b.empresa_id = v_empresa)
     AND v_barco = ANY (mant_priv.barcos_alguno(p_nivel));
END;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.foto_permitida_def(TEXT, INTEGER) FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.foto_permitida_def(TEXT, INTEGER) TO authenticated, service_role;

-- Depósito, carpeta deficiencias: operador (de cualquier departamento) sube, y borra solo archivos que ya no
-- usa ninguna foto (jefe/admin de todo el barco ya puede todo con las reglas generales de arriba)
CREATE POLICY mant_fotos_def_subir ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'mant-fotos' AND (storage.foldername(name))[3] = 'deficiencias'
              AND mant_priv.foto_permitida_def(name, 2));
CREATE POLICY mant_fotos_def_quitar ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'mant-fotos' AND (storage.foldername(name))[3] = 'deficiencias'
         AND mant_priv.foto_permitida_def(name, 2) AND NOT mant_priv.foto_deficiencia_en_uso(name));

-- =============== REABRIR DEFICIENCIAS ===============
-- Jefe/admin puede reabrir una deficiencia resuelta por error. Cada reapertura guarda quién, cuándo y el cierre
-- anterior (fecha, acción y quién la había cerrado). Se hace solo con la RPC mant_deficiencias_reabrir.
CREATE TABLE public.mant_deficiencias_reaperturas (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  barco_id INTEGER NOT NULL REFERENCES public.mant_buque(id),
  deficiencia_id BIGINT NOT NULL,
  reabierta_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  reabierta_por UUID,
  fecha_cierre_anterior DATE,
  accion_anterior TEXT,
  cerrada_por_anterior UUID,
  CONSTRAINT mant_def_reaperturas_def_fkey FOREIGN KEY (barco_id, deficiencia_id)
    REFERENCES public.mant_deficiencias (barco_id, id) ON DELETE CASCADE
);
CREATE INDEX idx_mant_def_reaperturas_def ON public.mant_deficiencias_reaperturas (barco_id, deficiencia_id);
CREATE INDEX idx_mant_def_reaperturas_por ON public.mant_deficiencias_reaperturas (reabierta_por);

-- Quién y cuándo los pone la base (la app no los puede falsear)
CREATE FUNCTION mant_priv.reapertura_autor() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  NEW.reabierta_por := auth.uid();
  NEW.reabierta_en := now();
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.reapertura_autor() FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.reapertura_autor() TO authenticated, service_role;
CREATE TRIGGER mant_def_reaperturas_autor BEFORE INSERT ON public.mant_deficiencias_reaperturas
  FOR EACH ROW EXECUTE FUNCTION mant_priv.reapertura_autor();

ALTER TABLE public.mant_deficiencias_reaperturas ENABLE ROW LEVEL SECURITY;
CREATE POLICY mant_def_reaperturas_ver ON public.mant_deficiencias_reaperturas FOR SELECT TO authenticated
  USING (barco_id = ANY ((SELECT mant_priv.barcos(1))::INTEGER[]));
CREATE POLICY mant_def_reaperturas_agregar ON public.mant_deficiencias_reaperturas FOR INSERT TO authenticated
  WITH CHECK (mant_priv.puede(barco_id, mant_priv.depto_deficiencia(barco_id, deficiencia_id), 3));
REVOKE ALL ON public.mant_deficiencias_reaperturas FROM anon, service_role, authenticated;
GRANT SELECT, INSERT ON public.mant_deficiencias_reaperturas TO authenticated;

-- Reabre en una sola transacción: registra la reapertura con el cierre anterior y vuelve a 'abierta'
-- (el trigger mant_deficiencias_autor borra cerrada_por). security invoker: valen las reglas de la tabla.
CREATE FUNCTION public.mant_deficiencias_reabrir(p_id BIGINT) RETURNS void
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE d public.mant_deficiencias%ROWTYPE;
BEGIN
  SELECT * INTO d FROM public.mant_deficiencias WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deficiencia no encontrada'; END IF;
  IF NOT mant_priv.puede(d.barco_id, mant_priv.depto_equipo(d.barco_id, d.equipo_id), 3) THEN
    RAISE EXCEPTION 'Solo el jefe del departamento o el admin puede reabrir una deficiencia' USING errcode = '42501';
  END IF;
  IF d.estado <> 'cerrada' THEN RAISE EXCEPTION 'La deficiencia ya está abierta' USING errcode = '22023'; END IF;
  INSERT INTO public.mant_deficiencias_reaperturas
    (barco_id, deficiencia_id, fecha_cierre_anterior, accion_anterior, cerrada_por_anterior)
  VALUES (d.barco_id, d.id, d.fecha_cierre, d.accion_realizada, d.cerrada_por);
  UPDATE public.mant_deficiencias
     SET estado = 'abierta', fecha_cierre = NULL, accion_realizada = NULL
   WHERE id = p_id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.mant_deficiencias_reabrir(BIGINT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.mant_deficiencias_reabrir(BIGINT) TO authenticated;

-- =============== CERTIFICADOS CON EQUIPO ===============
-- Agregar un certificado a un equipo (o vincularlo) exige poder editar el departamento DEL EQUIPO; un certificado
-- de otro departamento que su equipo solo lo crea o vincula quien tiene todo el barco (admin o jefe sin depto).
-- Editar o renovar sin cambiar equipo ni departamento sigue la regla de siempre (el departamento del certificado).
CREATE FUNCTION mant_priv.certificado_equipo_permitido() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE v_depto_equipo TEXT;
BEGIN
  IF auth.uid() IS NULL OR NEW.equipo_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.equipo_id IS NOT DISTINCT FROM OLD.equipo_id
     AND NEW.departamento IS NOT DISTINCT FROM OLD.departamento THEN
    RETURN NEW;
  END IF;
  IF mant_priv.nivel_depto(NEW.barco_id, NULL) >= 3 THEN RETURN NEW; END IF;  -- todo el barco
  v_depto_equipo := mant_priv.depto_equipo(NEW.barco_id, NEW.equipo_id);
  IF NOT mant_priv.puede(NEW.barco_id, v_depto_equipo, 3) THEN
    RAISE EXCEPTION 'Solo quien edita el departamento del equipo puede agregarle certificados' USING ERRCODE = '42501';
  END IF;
  IF NEW.departamento IS DISTINCT FROM v_depto_equipo THEN
    RAISE EXCEPTION 'Un certificado de otro departamento que el equipo solo lo carga quien tiene todo el barco' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION mant_priv.certificado_equipo_permitido() FROM public;
GRANT EXECUTE ON FUNCTION mant_priv.certificado_equipo_permitido() TO authenticated, service_role;
-- Corre después de mant_certificados_depto_tripulante (orden alfabético), con el departamento ya definitivo
CREATE TRIGGER mant_certificados_equipo_permitido
  BEFORE INSERT OR UPDATE OF equipo_id, departamento ON public.mant_certificados
  FOR EACH ROW EXECUTE FUNCTION mant_priv.certificado_equipo_permitido();

-- =============== AVISOS POR MAIL ===============
-- Pasos 1 y 2 (2026-12-30). Origen: supabase/migrations/avisos_1_tablas.sql y avisos_2_items.sql.
-- mant_avisos_config / mant_avisos_usuarios / mant_avisos_enviados son por empresa (no llevan barco_id, como
-- mant_accesos): las ve y cambia solo el admin; lo enviado lo escribe solo la Edge Function mant-avisos.
CREATE TABLE public.mant_avisos_config (
  empresa_id INTEGER PRIMARY KEY REFERENCES public.mant_empresas(id) ON DELETE CASCADE,
  modo_prueba BOOLEAN NOT NULL DEFAULT true,
  mail_prueba TEXT NOT NULL,
  actualizado_en TIMESTAMPTZ DEFAULT now()
);

-- Avisos prendidos/apagados por usuario y empresa. Sin fila = prendidos.
CREATE TABLE public.mant_avisos_usuarios (
  empresa_id INTEGER NOT NULL REFERENCES public.mant_empresas(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  recibe BOOLEAN NOT NULL DEFAULT true,
  actualizado_en TIMESTAMPTZ DEFAULT now(),
  PRIMARY KEY (empresa_id, user_id)
);

-- Registro de lo enviado. Un aviso crítico (clave = qué cosa y qué vencimiento) se manda una sola vez
-- por destinatario y por modo: una vez en prueba y, al apagar la prueba, una vez de verdad.
CREATE TABLE public.mant_avisos_enviados (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  empresa_id INTEGER NOT NULL REFERENCES public.mant_empresas(id) ON DELETE CASCADE,
  barco_id INTEGER REFERENCES public.mant_buque(id) ON DELETE CASCADE,   -- NULL en el resumen del admin
  tipo TEXT NOT NULL CHECK (tipo IN ('resumen', 'resumen_admin', 'critico')),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,     -- para quién era
  enviado_a TEXT NOT NULL,                                               -- a qué mail salió de verdad
  clave TEXT,                                                            -- solo en 'critico'
  en_prueba BOOLEAN NOT NULL,
  resend_id TEXT,
  enviado_en TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((tipo = 'critico') = (clave IS NOT NULL))
);
CREATE UNIQUE INDEX mant_avisos_enviados_critico_unico
  ON public.mant_avisos_enviados (user_id, clave, en_prueba) WHERE tipo = 'critico';
CREATE INDEX idx_mant_avisos_enviados_empresa ON public.mant_avisos_enviados (empresa_id, enviado_en DESC);

-- Reglas: solo el admin de la empresa ve y cambia la configuración y los interruptores;
-- el registro lo ve el admin y solo lo escribe la función de avisos (service role).
ALTER TABLE public.mant_avisos_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_avisos_usuarios ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mant_avisos_enviados ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.mant_avisos_config, public.mant_avisos_usuarios, public.mant_avisos_enviados FROM anon, authenticated;
GRANT SELECT, UPDATE ON public.mant_avisos_config TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.mant_avisos_usuarios TO authenticated;
GRANT SELECT ON public.mant_avisos_enviados TO authenticated;

CREATE POLICY mant_avisos_config_ver ON public.mant_avisos_config FOR SELECT TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));
CREATE POLICY mant_avisos_config_modificar ON public.mant_avisos_config FOR UPDATE TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]))
  WITH CHECK (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));

CREATE POLICY mant_avisos_usuarios_ver ON public.mant_avisos_usuarios FOR SELECT TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));
CREATE POLICY mant_avisos_usuarios_agregar ON public.mant_avisos_usuarios FOR INSERT TO authenticated
  WITH CHECK (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));
CREATE POLICY mant_avisos_usuarios_modificar ON public.mant_avisos_usuarios FOR UPDATE TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]))
  WITH CHECK (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));

CREATE POLICY mant_avisos_enviados_ver ON public.mant_avisos_enviados FOR SELECT TO authenticated
  USING (empresa_id = ANY ((SELECT mant_priv.empresas_admin())::INTEGER[]));

-- La función de avisos (service role) lee la configuración y los interruptores, y anota lo enviado
GRANT SELECT ON public.mant_avisos_config, public.mant_avisos_usuarios TO service_role;
GRANT SELECT, INSERT ON public.mant_avisos_enviados TO service_role;

-- Configuración inicial: cada empresa arranca en modo prueba, con el mail de su admin (sale de la base,
-- no está escrito acá). Si una empresa tuviera más de un admin, toma el primero que se dio de alta.
INSERT INTO public.mant_avisos_config (empresa_id, mail_prueba)
SELECT DISTINCT ON (a.empresa_id) a.empresa_id, p.email
  FROM public.mant_accesos a
  JOIN public.mant_perfiles p ON p.user_id = a.user_id
 WHERE a.rol = 'admin_empresa'
 ORDER BY a.empresa_id, a.creado_en, a.id;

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

-- ----- El reloj (migraciones avisos_3_reloj y avisos_4_pg_net_esquema) -----
-- pg_net va en el esquema extensions (sus funciones quedan en net).
-- pg_cron llama cada hora de 8 a 20 de Uruguay (11 a 23 UTC; Uruguay no tiene horario de verano) a la
-- Edge Function mant-avisos, con una clave interna en el encabezado x-avisos-clave.
-- La clave se genera acá adentro y vive solo en Vault (nombre mant_avisos_clave): no está en ningún archivo.
-- La función la comprueba con mant_avisos_clave_ok(), que solo puede llamar service_role.

create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'mant_avisos_clave',
                           'Clave del reloj para la Edge Function mant-avisos');

create or replace function public.mant_avisos_clave_ok(p_clave text)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce(p_clave, '') <> '' and exists (
    select 1 from vault.decrypted_secrets where name = 'mant_avisos_clave' and decrypted_secret = p_clave);
$$;
revoke all on function public.mant_avisos_clave_ok(text) from public, anon, authenticated;
grant execute on function public.mant_avisos_clave_ok(text) to service_role;

-- Lo que corre el reloj: lee la clave de Vault y llama a la función (pg_net, en segundo plano)
create or replace function mant_priv.avisos_disparar()
returns bigint
language plpgsql security definer
set search_path = ''
as $$
declare v_clave text;
begin
  select decrypted_secret into v_clave from vault.decrypted_secrets where name = 'mant_avisos_clave';
  if v_clave is null then raise exception 'Falta la clave mant_avisos_clave en Vault'; end if;
  return net.http_post(
    url := 'https://ncughlkgdgigwkggnxri.supabase.co/functions/v1/mant-avisos',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-avisos-clave', v_clave),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000);
end $$;
revoke all on function mant_priv.avisos_disparar() from public, anon, authenticated;

select cron.schedule('mant-avisos', '0 11-23 * * *', 'select mant_priv.avisos_disparar()');
