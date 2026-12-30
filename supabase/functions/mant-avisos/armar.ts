// Arma los mails de avisos a partir de la lista de mant_avisos_items() y de los usuarios. No se conecta a nada:
// index.ts le pasa los datos y manda lo que devuelve (así también se pueden ver los mails sin mandarlos).
// Solo usa tipos que se pueden borrar (sin enum), para poder correrlo también con Node.

export type Item = {
  empresa_id: number; barco_id: number; barco: string; departamento: string | null;
  tipo: 'tarea' | 'certificado' | 'deficiencia'; item_id: number;
  estado: 'VENCIDO' | 'PROXIMO' | 'OK'; postergada: boolean; postergada_hasta: string | null;
  critico: boolean; clave: string; titulo: string; detalle: string | null; prioridad: string | null;
  vence_fecha: string | null; dias: number | null; hrs: number | string | null;
};
export type Acceso = { user_id: string; empresa_id: number; barco_id: number | null; rol: string; departamento: string | null };
export type Perfil = { user_id: string; email: string };
export type Preferencia = { user_id: string; recibe: boolean };
export type Correo = {
  tipo: 'resumen' | 'resumen_admin' | 'critico';
  user_id: string;          // para quién es
  para: string;             // su mail
  enviar_a: string;         // a dónde sale de verdad (en modo prueba, el mail de prueba)
  barco_id: number | null;
  claves: string[];         // en 'critico', lo que se avisa (se anota para no repetirlo)
  asunto: string; html: string; texto: string;
};
export type Entrada = {
  items: Item[];            // solo los de esta empresa
  accesos: Acceso[];        // solo los de esta empresa
  perfiles: Perfil[];
  preferencias: Preferencia[];
  modoPrueba: boolean;
  mailPrueba: string;
  hacerResumen: boolean;
  yaAvisados: Set<string>;  // `${user_id}|${clave}` de críticos ya mandados en este modo
  hoy: string;              // YYYY-MM-DD de Uruguay
  urlApp: string;
};

export const DEPTOS = ['Máquinas', 'Cubierta'];
const SIN_DEPTO = 'Sin departamento';

// ---------- texto ----------
const esc = (s: unknown) => String(s ?? '').replace(/[&<>"']/g, c =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
const fecha = (f: string | null) => f ? f.split('-').reverse().join('/') : '';
const plural = (n: number, uno: string, varios: string) => `${n} ${n === 1 ? uno : varios}`;
const corto = (s: string, n: number) => s.length > n ? s.slice(0, n - 1).trimEnd() + '…' : s;
function cuando(dias: number) {
  if (dias === 0) return 'hoy';
  const n = Math.abs(dias);
  const t = n >= 730 ? plural(Math.floor(n / 365), 'año', 'años')
          : n >= 60 ? plural(Math.floor(n / 30), 'mes', 'meses')
          : plural(n, 'día', 'días');
  return dias < 0 ? `hace ${t}` : `en ${t}`;
}
const fechaCorta = (f: string | null) => f ? f.slice(8, 10) + '/' + f.slice(5, 7) : '';
const horas = (h: number) => Math.round(h).toLocaleString('es-UY');

// Una línea por cosa: título y, abajo, cuándo vence
function lineaItem(i: Item): { titulo: string; meta: string } {
  const partes: string[] = [];
  const vencido = i.estado === 'VENCIDO';
  if (i.tipo === 'tarea') {
    if (i.dias != null) partes.push(`${vencido ? 'venció' : 'vence'} ${fecha(i.vence_fecha)} (${cuando(i.dias)})`);
    if (i.hrs != null) {
      const h = Number(i.hrs);
      partes.push(h <= 0 ? `pasada ${horas(-h)} h` : `faltan ${horas(h)} h`);
    }
    if (i.prioridad === 'ALTA') partes.push('prioridad ALTA');
    return { titulo: `${i.titulo} — ${i.detalle ?? ''}`, meta: partes.join(' · ') };
  }
  if (i.tipo === 'certificado') {
    partes.push(`${vencido ? 'venció' : 'vence'} ${fecha(i.vence_fecha)} (${cuando(i.dias ?? 0)})`);
    return { titulo: `${i.titulo}${i.detalle ? ` (${i.detalle})` : ''}`, meta: partes.join(' · ') };
  }
  partes.push(`límite ${fecha(i.vence_fecha)} (${cuando(i.dias ?? 0)})`);
  if (i.prioridad) partes.push(i.prioridad);
  return { titulo: `${corto(i.titulo, 70)} — ${i.detalle ?? '(sin equipo)'}`, meta: partes.join(' · ') };
}

// Por vencer: un solo renglón (título · fecha o horas · ALTA), para que el mail no sea largo
function lineaCorta(i: Item): string {
  const cuandoVence = i.dias != null ? `${fechaCorta(i.vence_fecha)} (${cuando(i.dias)})` : '';
  const hrs = i.hrs != null ? `faltan ${horas(Number(i.hrs))} h` : '';
  const titulo = i.tipo === 'deficiencia' ? `${corto(i.titulo, 60)} — ${i.detalle ?? '(sin equipo)'}`
    : i.tipo === 'certificado' ? `${i.titulo}${i.detalle ? ` (${i.detalle})` : ''}`
    : `${i.titulo} — ${i.detalle ?? ''}`;
  return [titulo, cuandoVence, hrs, i.prioridad === 'ALTA' ? 'ALTA' : ''].filter(Boolean).join(' · ');
}

// Primero lo crítico/ALTA, después lo más atrasado
function ordenar(a: Item, b: Item) {
  const pa = a.critico || a.prioridad === 'ALTA' || a.prioridad === 'CRÍTICA' ? 0 : 1;
  const pb = b.critico || b.prioridad === 'ALTA' || b.prioridad === 'CRÍTICA' ? 0 : 1;
  if (pa !== pb) return pa - pb;
  const da = a.dias ?? Number(a.hrs ?? 0) / 24, db = b.dias ?? Number(b.hrs ?? 0) / 24;
  return da - db;
}

const NOMBRE_TIPO: Record<string, string> = { tarea: 'Tareas', certificado: 'Certificados', deficiencia: 'Deficiencias' };

// ---------- HTML (una columna, letra grande: se lee en el celular) ----------
const C = { rojo: '#c0392b', ambar: '#b9770e', gris: '#666', borde: '#e5e5e5', azul: '#1f4e79' };

function envolver(cuerpo: string, e: Entrada, para: string, paraQuien: string) {
  const prueba = e.modoPrueba ? `
    <div style="background:#fff3cd;border:1px solid #e0c36a;border-radius:6px;padding:10px 12px;margin-bottom:14px;font-size:14px">
      <b>PRUEBA</b> — este mail sería para: <b>${esc(para)}</b><br>${esc(paraQuien)}
    </div>` : '';
  return `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
<body style="margin:0;padding:0;background:#f4f4f4">
<div style="max-width:600px;box-sizing:border-box;width:100%;overflow-wrap:break-word;word-wrap:break-word;margin:0 auto;background:#fff;padding:16px;font-family:Arial,Helvetica,sans-serif;font-size:15px;line-height:1.4;color:#222">
${prueba}${cuerpo}
<p style="margin:22px 0 6px"><a href="${esc(e.urlApp)}" style="display:inline-block;background:${C.azul};color:#fff;text-decoration:none;padding:10px 16px;border-radius:6px">Abrir la app</a></p>
<p style="color:${C.gris};font-size:12px;margin:12px 0 0">Aviso automático del sistema de mantenimiento. Para dejar de recibirlo, pedíselo al administrador.</p>
</div></body></html>`;
}

function htmlLista(items: Item[], corta = false) {
  if (corta) return items.map(i =>
    `<div style="padding:5px 0;border-bottom:1px solid ${C.borde};font-size:14px">${esc(lineaCorta(i))}</div>`).join('');
  return items.map(i => {
    const l = lineaItem(i);
    return `<div style="padding:7px 0;border-bottom:1px solid ${C.borde}">
      <div>${esc(l.titulo)}</div><div style="color:${C.gris};font-size:13px">${esc(l.meta)}</div></div>`;
  }).join('');
}
function textoLista(items: Item[], corta = false) {
  if (corta) return items.map(i => `- ${lineaCorta(i)}`).join('\n');
  return items.map(i => { const l = lineaItem(i); return `- ${l.titulo}\n  ${l.meta}`; }).join('\n');
}

// Vencido / por vencer, cada uno separado por tipo
function bloques(items: Item[]) {
  const activos = items.filter(i => !i.postergada);
  const partes: { html: string; texto: string }[] = [];
  for (const [estado, titulo, color] of [['VENCIDO', 'Vencido', C.rojo], ['PROXIMO', 'Por vencer', C.ambar]]) {
    const deEstado = activos.filter(i => i.estado === estado);
    if (!deEstado.length) continue;
    let html = `<h3 style="color:${color};font-size:17px;margin:18px 0 4px">${titulo} (${deEstado.length})</h3>`;
    let texto = `\n${titulo.toUpperCase()} (${deEstado.length})`;
    for (const tipo of ['tarea', 'certificado', 'deficiencia']) {
      const deTipo = deEstado.filter(i => i.tipo === tipo).sort(ordenar);
      if (!deTipo.length) continue;
      const corta = estado === 'PROXIMO';
      html += `<div style="font-weight:bold;margin:10px 0 0">${NOMBRE_TIPO[tipo]} (${deTipo.length})</div>${htmlLista(deTipo, corta)}`;
      texto += `\n${NOMBRE_TIPO[tipo]} (${deTipo.length})\n${textoLista(deTipo, corta)}`;
    }
    partes.push({ html, texto });
  }
  const post = items.filter(i => i.postergada);
  if (post.length) {
    const t = `⏸ ${plural(post.length, 'postergada', 'postergadas')} (no están en la lista)`;
    partes.push({ html: `<p style="color:${C.gris};margin:16px 0 0">${t}</p>`, texto: `\n${t}` });
  }
  return { html: partes.map(p => p.html).join(''), texto: partes.map(p => p.texto).join('\n') };
}

const cuenta = (items: Item[], estado: string) => items.filter(i => !i.postergada && i.estado === estado).length;
const hayAlgo = (items: Item[]) => items.some(i => !i.postergada && i.estado !== 'OK');

// ---------- quién recibe ----------
export function armarCorreos(e: Entrada): Correo[] {
  const email = new Map(e.perfiles.map(p => [p.user_id, p.email]));
  const apagado = new Set(e.preferencias.filter(p => !p.recibe).map(p => p.user_id));
  const recibe = (u: string) => !apagado.has(u) && !!email.get(u);
  const barcos = new Map<number, string>();
  e.items.forEach(i => barcos.set(i.barco_id, i.barco));

  // Jefes de un barco y departamento: los de ese departamento y los de todo el barco
  const jefes = (barco: number, depto: string | null) => [...new Set(e.accesos
    .filter(a => a.rol === 'jefe' && a.barco_id === barco && depto != null && (a.departamento == null || a.departamento === depto))
    .map(a => a.user_id))];
  const admins = [...new Set(e.accesos.filter(a => a.rol === 'admin_empresa').map(a => a.user_id))];
  const deGrupo = (barco: number, depto: string | null) =>
    e.items.filter(i => i.barco_id === barco && (i.departamento ?? null) === depto);
  const descripcion = (u: string, barco: number | null) => {
    if (barco == null) return 'Administrador de la empresa';
    const acc = e.accesos.find(a => a.user_id === u && a.barco_id === barco && a.rol === 'jefe');
    if (!acc) return 'Administrador de la empresa';   // un crítico que no tenía jefe que lo reciba
    return `Jefe ${acc?.departamento ? 'de ' + acc.departamento : 'de todo el barco'} · ${barcos.get(barco) ?? ''}`;
  };
  const correo = (tipo: Correo['tipo'], u: string, barco: number | null, asunto: string, cuerpoHtml: string,
                  cuerpoTexto: string, claves: string[] = []): Correo => {
    const para = email.get(u) as string;
    const quien = descripcion(u, barco);
    return {
      tipo, user_id: u, para, enviar_a: e.modoPrueba ? e.mailPrueba : para, barco_id: barco, claves,
      asunto: (e.modoPrueba ? '[PRUEBA] ' : '') + asunto,
      html: envolver(cuerpoHtml, e, para, quien),
      texto: (e.modoPrueba ? `PRUEBA — este mail sería para: ${para} (${quien})\n\n` : '') + cuerpoTexto + `\n\nAbrir la app: ${e.urlApp}`,
    };
  };

  const salida: Correo[] = [];
  const grupos: { barco: number; depto: string | null }[] = [];
  for (const b of barcos.keys()) {
    for (const d of [...DEPTOS, null]) if (deGrupo(b, d).length) grupos.push({ barco: b, depto: d });
  }
  // Lo que tiene algo pendiente y nadie que lo reciba (sin departamento, sin jefe, o jefes con avisos apagados)
  const sinDestino = grupos.filter(g => hayAlgo(deGrupo(g.barco, g.depto)) && !jefes(g.barco, g.depto).some(recibe));

  // ----- Resumen semanal de cada jefe: un mail por barco, con sus departamentos -----
  if (e.hacerResumen) {
    const porUsuarioBarco = new Map<string, { u: string; barco: number; deptos: string[] }>();
    for (const g of grupos) {
      if (g.depto == null) continue;
      for (const u of jefes(g.barco, g.depto).filter(recibe)) {
        const k = `${u}|${g.barco}`;
        if (!porUsuarioBarco.has(k)) porUsuarioBarco.set(k, { u, barco: g.barco, deptos: [] });
        porUsuarioBarco.get(k)!.deptos.push(g.depto);
      }
    }
    for (const { u, barco, deptos } of porUsuarioBarco.values()) {
      const conAlgo = deptos.filter(d => hayAlgo(deGrupo(barco, d)));
      if (!conAlgo.length) continue;   // si no hay nada, no se manda
      const nombre = barcos.get(barco) ?? '';
      let html = `<h2 style="font-size:19px;margin:0 0 2px">${esc(nombre)}</h2>
        <div style="color:${C.gris};margin-bottom:6px">Resumen semanal · ${fecha(e.hoy)}</div>`;
      let texto = `${nombre} — Resumen semanal · ${fecha(e.hoy)}`;
      let nV = 0, nP = 0;
      for (const d of conAlgo) {
        const its = deGrupo(barco, d);
        nV += cuenta(its, 'VENCIDO'); nP += cuenta(its, 'PROXIMO');
        const b = bloques(its);
        if (conAlgo.length > 1) {
          html += `<h2 style="font-size:18px;border-top:3px solid ${C.azul};padding-top:8px;margin:20px 0 0">${esc(d)}</h2>`;
          texto += `\n\n=== ${d.toUpperCase()} ===`;
        }
        html += b.html; texto += '\n' + b.texto;
      }
      const titulo = conAlgo.length > 1 ? nombre : `${nombre} · ${conAlgo[0]}`;
      if (conAlgo.length === 1) html = html.replace(`>${esc(nombre)}</h2>`, `>${esc(titulo)}</h2>`);
      salida.push(correo('resumen', u, barco,
        `${titulo}: ${plural(nV, 'vencido', 'vencidos')}, ${nP} por vencer`, html, texto));
    }

    // ----- Resumen del admin: cuántas cosas por barco y departamento, y lo que no le llega a nadie -----
    const filas = grupos.map(g => {
      const its = deGrupo(g.barco, g.depto);
      return { ...g, v: cuenta(its, 'VENCIDO'), p: cuenta(its, 'PROXIMO'), post: its.filter(i => i.postergada).length };
    }).filter(f => f.v || f.p || f.post);
    if (filas.length || sinDestino.length) {
      const totalV = filas.reduce((s, f) => s + f.v, 0);
      let html = `<h2 style="font-size:19px;margin:0 0 2px">Resumen de la flota</h2>
        <div style="color:${C.gris};margin-bottom:10px">Semana del ${fecha(e.hoy)}</div>`;
      let texto = `Resumen de la flota — semana del ${fecha(e.hoy)}\n`;
      for (const f of filas) {
        const nombre = `${barcos.get(f.barco)} · ${f.depto ?? SIN_DEPTO}`;
        const det = [`<b style="color:${f.v ? C.rojo : '#222'}">${plural(f.v, 'vencido', 'vencidos')}</b>`, `${f.p} por vencer`]
          .concat(f.post ? [`${plural(f.post, 'postergada', 'postergadas')}`] : []);
        html += `<div style="padding:8px 0;border-bottom:1px solid ${C.borde}"><div><b>${esc(nombre)}</b></div>
          <div style="font-size:14px">${det.join(' · ')}</div></div>`;
        texto += `\n${nombre}: ${plural(f.v, 'vencido', 'vencidos')} · ${f.p} por vencer${f.post ? ` · ${plural(f.post, 'postergada', 'postergadas')}` : ''}`;
      }
      if (sinDestino.length) {
        html += `<h3 style="color:${C.rojo};font-size:17px;margin:18px 0 4px">⚠️ No le llega a nadie</h3>`;
        texto += `\n\n⚠️ NO LE LLEGA A NADIE`;
        for (const g of sinDestino) {
          const its = deGrupo(g.barco, g.depto);
          const motivo = g.depto == null ? 'no tienen departamento'
            : jefes(g.barco, g.depto).length ? 'los jefes tienen los avisos apagados o no tienen mail'
            : `el barco no tiene jefe de ${g.depto}`;
          const n = cuenta(its, 'VENCIDO') + cuenta(its, 'PROXIMO');
          const linea = `${barcos.get(g.barco)} · ${g.depto ?? SIN_DEPTO}: ${plural(n, 'cosa pendiente', 'cosas pendientes')} y ${motivo}.`;
          html += `<div style="padding:6px 0">${esc(linea)}</div>`;
          texto += `\n- ${linea}`;
          if (g.depto == null) {   // sin departamento: se listan, porque no le llegan a ningún jefe
            const b = bloques(its); html += b.html; texto += '\n' + b.texto;
          }
        }
      }
      for (const u of admins.filter(recibe)) {
        salida.push(correo('resumen_admin', u, null, `Resumen de la flota: ${plural(totalV, 'vencido', 'vencidos')}`, html, texto));
      }
    }
  }

  // ----- Críticos recién vencidos: un solo mail por persona con todo lo nuevo -----
  const porUsuario = new Map<string, Item[]>();
  for (const i of e.items.filter(x => x.critico)) {
    let destino = jefes(i.barco_id, i.departamento).filter(recibe);
    if (!destino.length) destino = admins.filter(recibe);     // que no se pierda: al admin
    for (const u of destino) {
      if (e.yaAvisados.has(`${u}|${i.clave}`)) continue;
      if (!porUsuario.has(u)) porUsuario.set(u, []);
      porUsuario.get(u)!.push(i);
    }
  }
  for (const [u, its] of porUsuario) {
    const porque = (i: Item) => i.tipo === 'tarea' ? 'Tarea de prioridad ALTA'
      : i.tipo === 'certificado' ? 'Certificado' : 'Deficiencia crítica';
    const barcosDe = [...new Set(its.map(i => i.barco_id))];
    let html = `<h2 style="font-size:19px;color:${C.rojo};margin:0 0 8px">⚠️ ${its.length === 1 ? 'Se venció algo crítico' : `Se vencieron ${its.length} cosas críticas`}</h2>`;
    let texto = `⚠️ ${its.length === 1 ? 'Se venció algo crítico' : `Se vencieron ${its.length} cosas críticas`}`;
    for (const b of barcosDe) {
      const deB = its.filter(i => i.barco_id === b).sort(ordenar);
      html += `<div style="font-weight:bold;margin:12px 0 0">${esc(barcos.get(b))}</div>`;
      texto += `\n\n${barcos.get(b)}`;
      for (const i of deB) {
        const l = lineaItem(i);
        l.meta = l.meta.replace(' · prioridad ALTA', '');   // ya lo dice el rótulo
        html += `<div style="padding:7px 0;border-bottom:1px solid ${C.borde}">
          <div style="font-size:12px;color:${C.rojo};text-transform:uppercase">${esc(porque(i))} · ${esc(i.departamento ?? SIN_DEPTO)}</div>
          <div>${esc(l.titulo)}</div><div style="color:${C.gris};font-size:13px">${esc(l.meta)}</div></div>`;
        texto += `\n- [${porque(i)} · ${i.departamento ?? SIN_DEPTO}] ${l.titulo}\n  ${l.meta}`;
      }
    }
    html += `<p style="color:${C.gris};font-size:13px;margin-top:12px">Este aviso sale una sola vez. Lo vas a seguir viendo en el resumen del lunes hasta que se resuelva.</p>`;
    const asunto = barcosDe.length === 1
      ? `⚠️ Vencido crítico en ${barcos.get(barcosDe[0])}${its.length > 1 ? ` (${its.length})` : ''}`
      : `⚠️ ${its.length} vencidos críticos`;
    salida.push(correo('critico', u, barcosDe.length === 1 ? barcosDe[0] : null, asunto, html, texto, its.map(i => i.clave)));
  }
  return salida;
}
