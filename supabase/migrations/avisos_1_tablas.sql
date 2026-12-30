-- Paso 1 de avisos por mail: las tres tablas, sus reglas y la configuración inicial.
-- No toca ninguna tabla existente ni datos existentes.

-- Configuración por empresa: modo prueba y a qué mail van las pruebas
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
