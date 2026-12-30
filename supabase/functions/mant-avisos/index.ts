// Edge Function "mant-avisos" (proyecto ncughlkgdgigwkggnxri): manda por mail lo vencido y por vencer.
//
// Quién la puede disparar (verify_jwt = false: los controles son estos dos, nada más entra):
//   - El reloj de la base (pg_cron + pg_net), con el encabezado x-avisos-clave. La clave vive solo en Vault y la
//     comprueba la base (RPC mant_avisos_clave_ok, solo service_role). Hasta que exista, esa entrada queda cerrada.
//   - "Probar ahora" de Admin: con la sesión de un admin_empresa. Solo su empresa, siempre en modo prueba,
//     y manda el resumen aunque no sea lunes.
//
// Qué hace en cada corrida (el reloj la llama cada hora de 8 a 20 de Uruguay):
//   - Lunes de 8 a 10:59, si todavía no salió el resumen de hoy en este modo: resumen semanal a cada jefe
//     (lo de su barco y departamento) y al admin (cuántas cosas por barco y departamento + lo que no le llega a nadie).
//   - Siempre: los críticos vencidos que todavía no se avisaron a esa persona en este modo (prueba / de verdad),
//     todos juntos en un mail por persona.
// Modo prueba (mant_avisos_config.modo_prueba): todo sale al mail de prueba, con "sería para: …" arriba.
// La lista sale de mant_avisos_items() (reglas de la app) y los mails se arman en armar.ts.
// Secreto: RESEND_API_KEY (Edge Functions → Secrets). Sin dominio propio Resend solo manda a tu propio mail.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { armarCorreos, type Acceso, type Correo, type Item } from './armar.ts';

const URL_SUPABASE = Deno.env.get('SUPABASE_URL')!;
const CLAVE_SERVICIO = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const RESEND = Deno.env.get('RESEND_API_KEY');
const REMITENTE = Deno.env.get('AVISOS_REMITENTE') || 'Mantenimiento <onboarding@resend.dev>';
const URL_APP = 'https://diegogayoso13-hash.github.io/santa-lucia-mantenimiento/';
const ZONA = 'America/Montevideo';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-region',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const respuesta = (cuerpo: unknown, estado = 200) =>
  new Response(JSON.stringify(cuerpo), { status: estado, headers: { ...CORS, 'Content-Type': 'application/json' } });
const esperar = (ms: number) => new Promise(r => setTimeout(r, ms));

// Fecha, hora y día de la semana en Uruguay
function ahoraUY() {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: ZONA, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hourCycle: 'h23', weekday: 'short',
  }).formatToParts(new Date()).map(x => [x.type, x.value]));
  return { hoy: `${p.year}-${p.month}-${p.day}`, hora: Number(p.hour), lunes: p.weekday === 'Mon' };
}

async function mandar(c: Correo): Promise<string> {
  const r = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { Authorization: `Bearer ${RESEND}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: REMITENTE, to: [c.enviar_a], subject: c.asunto, html: c.html, text: c.texto }),
  });
  const cuerpo = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`Resend ${r.status}: ${cuerpo?.message ?? 'error'}`);
  return cuerpo?.id ?? '';
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return respuesta({ error: 'Método no permitido' }, 405);

  const servicio = createClient(URL_SUPABASE, CLAVE_SERVICIO, { auth: { persistSession: false } });

  // ----- ¿Quién llama? -----
  let empresas: number[] | null = null;   // null = todas (reloj)
  let probar = false;
  const claveReloj = req.headers.get('x-avisos-clave');
  if (claveReloj) {
    const { data: ok, error } = await servicio.rpc('mant_avisos_clave_ok', { p_clave: claveReloj });
    if (error || ok !== true) return respuesta({ error: 'No autorizado' }, 401);
  } else {
    const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    if (!token) return respuesta({ error: 'No autorizado' }, 401);
    const { data: quien, error } = await servicio.auth.getUser(token);
    if (error || !quien?.user) return respuesta({ error: 'No autorizado' }, 401);
    const { data: adm } = await servicio.from('mant_accesos').select('empresa_id')
      .eq('user_id', quien.user.id).eq('rol', 'admin_empresa');
    empresas = (adm ?? []).map(a => a.empresa_id);
    if (!empresas.length) return respuesta({ error: 'No autorizado' }, 403);
    probar = true;
  }
  if (!RESEND) return respuesta({ error: 'Falta el secreto RESEND_API_KEY en Supabase' }, 500);

  const { hoy, hora, lunes } = ahoraUY();
  const errores: string[] = [];
  const hechos: { tipo: string; para: string; enviado_a: string; asunto: string }[] = [];

  // ----- Datos (una sola vez) -----
  let qConfig = servicio.from('mant_avisos_config').select('empresa_id, modo_prueba, mail_prueba');
  if (empresas) qConfig = qConfig.in('empresa_id', empresas);
  const [{ data: configs, error: e1 }, { data: items, error: e2 }, { data: accesos, error: e3 },
         { data: perfiles, error: e4 }, { data: prefs, error: e5 }] = await Promise.all([
    qConfig,
    servicio.rpc('mant_avisos_items'),
    servicio.from('mant_accesos').select('user_id, empresa_id, barco_id, rol, departamento'),
    servicio.from('mant_perfiles').select('user_id, email'),
    servicio.from('mant_avisos_usuarios').select('empresa_id, user_id, recibe'),
  ]);
  const errLectura = e1 || e2 || e3 || e4 || e5;
  if (errLectura) return respuesta({ error: 'No se pudieron leer los datos: ' + errLectura.message }, 500);

  for (const cfg of configs ?? []) {
    const modoPrueba = probar || cfg.modo_prueba;

    // ¿Toca resumen? "Probar ahora": siempre. Reloj: lunes de 8 a 10:59, si hoy no salió ya en este modo.
    let hacerResumen = probar;
    if (!probar && lunes && hora >= 8 && hora < 11) {
      const { count } = await servicio.from('mant_avisos_enviados').select('id', { count: 'exact', head: true })
        .eq('empresa_id', cfg.empresa_id).eq('en_prueba', modoPrueba).in('tipo', ['resumen', 'resumen_admin'])
        .gte('enviado_en', `${hoy}T00:00:00-03:00`);
      hacerResumen = !count;
    }

    const { data: avisados, error: e6 } = await servicio.from('mant_avisos_enviados').select('user_id, clave')
      .eq('empresa_id', cfg.empresa_id).eq('tipo', 'critico').eq('en_prueba', modoPrueba);
    if (e6) { errores.push(`Empresa ${cfg.empresa_id}: ${e6.message}`); continue; }

    const correos = armarCorreos({
      items: (items as Item[]).filter(i => i.empresa_id === cfg.empresa_id),
      accesos: (accesos as Acceso[]).filter(a => a.empresa_id === cfg.empresa_id),
      perfiles: perfiles ?? [],
      preferencias: (prefs ?? []).filter(p => p.empresa_id === cfg.empresa_id),
      modoPrueba, mailPrueba: cfg.mail_prueba, hacerResumen,
      yaAvisados: new Set((avisados ?? []).map(a => `${a.user_id}|${a.clave}`)),
      hoy, urlApp: URL_APP,
    });

    for (const c of correos) {
      try {
        const id = await mandar(c);
        const base = { empresa_id: cfg.empresa_id, barco_id: c.barco_id, tipo: c.tipo, user_id: c.user_id,
                       enviado_a: c.enviar_a, en_prueba: modoPrueba, resend_id: id };
        const filas = c.tipo === 'critico' ? c.claves.map(clave => ({ ...base, clave })) : [{ ...base, clave: null }];
        const { error } = await servicio.from('mant_avisos_enviados').insert(filas);
        if (error) errores.push(`Se mandó "${c.asunto}" pero no se pudo anotar: ${error.message}`);
        hechos.push({ tipo: c.tipo, para: c.para, enviado_a: c.enviar_a, asunto: c.asunto });
      } catch (err) {
        errores.push(`"${c.asunto}" para ${c.para}: ${(err as Error).message}`);
      }
      await esperar(600);   // Resend gratis: hasta 2 mails por segundo
    }
  }

  return respuesta({ hoy, hora, enviados: hechos, errores }, errores.length ? 207 : 200);
});
