// Llamada «coche listo» con Sinfonai. La clave vive SOLO en Vercel
// (SINFONAI_API_KEY): nunca en el navegador, el código ni el chat.
// Sin esa variable el botón responde 503 y no se llama a nadie.
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_ANON_KEY;
const MCP_URL = "https://mcp.sinfonai.co/mcp";
// Anti-duplicado por instancia: misma clave de idempotencia en vuelo no
// entra dos veces a Sinfonai (doble toque concurrente).
const llamadasEnCursoServidor = new Map();

// La clave puede haberse pegado en Vercel como URL MCP completa, con
// «Bearer » delante, entre comillas o con espacios/saltos. Se limpia el
// formato; si aun así Sinfonai la rechaza, la clave en sí no vale.
export function limpiarClaveSinfonai(valor) {
  let k = String(valor || "").trim().replace(/^["']|["']$/g, "").trim();
  k = k.replace(/^Bearer\s+/i, "").trim();
  if (/^https?:\/\//i.test(k)) {
    try {
      const u = new URL(k);
      const deQuery = ["api_key", "apikey", "key", "token", "access_token"]
        .map((n) => u.searchParams.get(n)).find(Boolean);
      if (deQuery) return deQuery.trim();
      const segmentos = u.pathname.split("/").filter(Boolean);
      const ultimo = segmentos[segmentos.length - 1] || "";
      // URL tipo .../mcp/<clave>: el último segmento es la clave.
      if (ultimo && ultimo.toLowerCase() !== "mcp") return ultimo.trim();
      return ""; // solo la URL, sin clave dentro
    } catch { return ""; }
  }
  return k.replace(/\s+/g, "");
}
const SINFONAI_KEY_CRUA = String(process.env.SINFONAI_API_KEY || "");
const SINFONAI_KEY = limpiarClaveSinfonai(SINFONAI_KEY_CRUA);

export function telefonoE164(valor) {
  let t = String(valor || "").replace(/\D/g, "");
  if (t.startsWith("0034")) t = t.slice(4);
  if (t.startsWith("34") && t.length === 11) t = t.slice(2);
  return /^[6789]\d{8}$/.test(t) ? "+34" + t : "";
}
export function horaMadrid(fecha = new Date()) {
  return Number(new Intl.DateTimeFormat("es-ES", { timeZone: "Europe/Madrid", hour: "numeric", hour12: false }).format(fecha));
}
export function guionCocheListo(o, taller) {
  const total = Number(o?.total || 0).toLocaleString("es-ES", { style: "currency", currency: "EUR" });
  return `Hola ${o?.cliente || ""}, soy el asistente automático con IA de ${taller || "tu taller"}. Tu coche ${o?.matricula || ""} ya está listo para recoger. El total es ${total}. Gracias.`;
}
export function llamadaDuplicada(o, idempotencia) {
  const ll = o?.datos?.llamada || {};
  return !!(idempotencia && ll.idempotencia === idempotencia && ll.call_id &&
    ["llamada_solicitada", "llamada_en_curso", "llamada_hecha"].includes(ll.estado));
}
export function validarLlamada(o, config, ahora = new Date(), idempotencia = "") {
  const comercial = config?.modulos?.comercial || {};
  if (!o) return "Coche no encontrado";
  if (o.estado !== "listo") return "Marca el coche como listo antes de llamar";
  if (!telefonoE164(o.telefono)) return "Falta un teléfono español válido del cliente";
  if (!o.datos?.llamada?.consentimiento) return "Falta el permiso del cliente para la llamada automática";
  if (!comercial.plan_plus_llamadas) return "Activa Plan Plus manualmente en Ajustes (activación del jefe, sin pago comprobado en servidor)";
  const h = horaMadrid(ahora);
  if (h < 8 || h >= 22) return "Sinfonai solo llama de 8:00 a 22:00";
  const ultima = Date.parse(o.datos?.llamada?.ultima_at || "");
  const estadoPrevio = String(o.datos?.llamada?.estado || "");
  // Si la anterior ya terminó mal (no contestó/falló) se puede reintentar
  // sin esperar: el bloqueo es contra duplicar una llamada viva o hecha.
  const previaFallida = ["llamada_no_contestada", "llamada_fallida"].includes(estadoPrevio);
  // El cliente guarda estado «solicitada» + su clave de idempotencia antes
  // de pedir: ese mismo intento (misma clave, aún sin call_id) no es un
  // duplicado, es la llamada que está entrando ahora.
  const mismoIntento = !!(idempotencia && o.datos?.llamada?.idempotencia === idempotencia &&
    estadoPrevio === "llamada_solicitada" && !o.datos?.llamada?.call_id);
  if (ultima && !previaFallida && !mismoIntento && ahora - ultima < 10 * 60 * 1000) return "Ya se pidió una llamada hace menos de 10 minutos";
  return "";
}

async function rpc(nombre, args) {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${nombre}`, {
    method: "POST",
    headers: { apikey: SUPABASE_ANON, Authorization: `Bearer ${SUPABASE_ANON}`, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  const t = await r.text(); let d = null;
  try { d = t ? JSON.parse(t) : null; } catch {}
  if (!r.ok) throw new Error((d && (d.message || d.hint)) || `Error ${r.status}`);
  return d;
}

function leerMcp(texto, id) {
  const lineas = texto.split(/\r?\n/).filter((l) => l.startsWith("data:")).map((l) => l.slice(5).trim());
  const candidatos = lineas.length ? lineas : [texto];
  for (const c of candidatos) {
    try { const m = JSON.parse(c); if (m.id === id) return m; } catch {}
  }
  return null;
}
async function mcp(id, method, params, session, protocol) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 45000);
  try {
    const r = await fetch(MCP_URL, {
      method: "POST", redirect: "manual", signal: ctrl.signal,
      headers: {
        Authorization: `Bearer ${SINFONAI_KEY}`, "Content-Type": "application/json",
        Accept: "application/json, text/event-stream", "MCP-Protocol-Version": protocol || "2025-11-25",
        ...(session ? { "Mcp-Session-Id": session } : {}),
      },
      body: JSON.stringify(id ? { jsonrpc: "2.0", id, method, params } : { jsonrpc: "2.0", method, params }),
    });
    const texto = await r.text();
    if (!id) return { session: r.headers.get("mcp-session-id") || session, protocol };
    const msg = leerMcp(texto, id);
    if (r.status === 401 || r.status === 403) throw new Error(
      "La clave de Sinfonai guardada en Asentra no es válida, por eso no ha llamado. " +
      "Hay que generar una clave nueva en Sinfonai y pegarla en Vercel en SINFONAI_API_KEY. No se ha llamado a nadie.");
    if (!r.ok || !msg || msg.error) throw new Error(
      "Sinfonai no pudo hacer la llamada ahora mismo. No se ha llamado a nadie; inténtalo de nuevo en unos minutos.");
    return { result: msg.result, session: r.headers.get("mcp-session-id") || session };
  } finally { clearTimeout(timer); }
}
async function sesionMcp() {
  const ini = await mcp(1, "initialize", {
    protocolVersion: "2025-11-25", capabilities: {},
    clientInfo: { name: "asentra", version: "1" },
  });
  const protocol = ini.result?.protocolVersion || "2025-11-25";
  await mcp(0, "notifications/initialized", {}, ini.session, protocol);
  return { session: ini.session, protocol };
}
function textoResultado(result) {
  return (result?.content || []).map((c) => c.text || "").join(" ").trim();
}
function datosResultado(result) {
  const texto = textoResultado(result);
  let deTexto = null;
  try { deTexto = JSON.parse(texto); } catch {}
  return { ...(deTexto && typeof deTexto === "object" ? deTexto : {}), ...(result?.structuredContent || {}), _texto: texto };
}
// «Solicitada» no es «llamada hecha»: Sinfonai acepta con make_call y el
// resultado real (contestó/no/duración) llega después con wait_for_call.
export function buzonEnTexto(texto) {
  const t = String(texto || "").toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  const limpio = t.replace(/\b(no|sin|nunca)\s+(salto|salta|entro|entra|fue|es|hubo)?\s*(el\s+|un\s+)?(buzon|contestador|voicemail)\b/g, "");
  return /\bbuzon\b|contestador|voicemail|voice ?mail|answering machine|mailbox|dejo (un )?mensaje en/.test(limpio);
}
export function interpretarLlamada(d) {
  const estadoCrudo = String(d?.status || d?.estado || d?.state || d?.call_status || "").toLowerCase();
  const texto = String(d?._texto || "");
  const duracion = Number(d?.duration_seconds ?? d?.duration ?? d?.duracion_segundos ?? d?.duracion ?? NaN);
  const resumen = String(d?.summary || d?.resumen || "").trim().slice(0, 300);
  const sinSaldo = /sin (saldo|minutos)|no (tienes|quedan) minutos|insufficient|out of minutes/i.test(texto + " " + resumen);
  const fallida = sinSaldo || /fail|error|rejected|rechaz|cancel/.test(estadoCrudo);
  // Buzón/contestador en el RESUMEN también es no contestada, aunque el
  // proveedor marque la llamada como completada y con duración.
  const buzon = buzonEnTexto(resumen + " " + texto);
  const noContestada = buzon || /no[_ -]?answer|unanswered|no contest|busy|ocupado|voicemail/.test(estadoCrudo + " " + texto.toLowerCase());
  const completada = /complet|finished|ended|done|answered|contestada|finalizada/.test(estadoCrudo);
  const finalizada = fallida || noContestada || completada;
  // Contestada exige duración de conversación mayor que 0: sin duración o
  // con 0 segundos no cuenta como avisado.
  const contestada = !fallida && !noContestada && completada && Number.isFinite(duracion) && duracion > 0;
  return {
    estado: fallida ? "llamada_fallida" : contestada ? "llamada_hecha"
      : finalizada ? "llamada_no_contestada" : "llamada_en_curso",
    finalizada: !!finalizada, contestada: !!contestada,
    duracion_seg: Number.isFinite(duracion) ? Math.round(duracion) : null,
    resumen: resumen || null,
    detalle: sinSaldo ? "Sinfonai no tiene minutos/saldo para llamar."
      : buzon && !fallida ? "Cayó en buzón/contestador: no cuenta como avisado."
      : completada && !contestada && !fallida ? "Sin duración de conversación: no cuenta como avisado."
      : texto && !texto.startsWith("{") ? texto.slice(0, 300) : null,
  };
}
async function llamarSinfonai(o, taller) {
  const { session, protocol } = await sesionMcp();
  const r = await mcp(2, "tools/call", {
    name: "make_call",
    arguments: {
      contact_name: String(o.cliente || "Cliente"),
      to: telefonoE164(o.telefono),
      recipient_type: "person",
      on_behalf_of: String(taller || "tu taller"),
      instructions: `Llama en español y di exactamente esto, sin añadir compromisos: «${guionCocheListo(o, taller)}» Si pregunta algo que no sabes, dile que el taller le atenderá al recoger el coche.`,
    },
  }, session, protocol);
  const d = datosResultado(r.result);
  if (r.result?.isError) {
    const detalle = textoResultado(r.result).slice(0, 200);
    throw new Error("Sinfonai rechazó la llamada" + (detalle ? `: ${detalle}` : "") + ". No se ha llamado a nadie.");
  }
  const interp = interpretarLlamada(d);
  if (interp.estado === "llamada_fallida") {
    throw new Error((interp.detalle || "Sinfonai no pudo hacer la llamada.") + " No se ha llamado a nadie.");
  }
  return { call_id: d.call_id || d.id || null };
}
async function estadoSinfonai(callId) {
  const { session, protocol } = await sesionMcp();
  const r = await mcp(2, "tools/call", {
    name: "wait_for_call", arguments: { call_id: callId },
  }, session, protocol);
  if (r.result?.isError) {
    return { estado: "llamada_en_curso", finalizada: false, contestada: false,
      duracion_seg: null, resumen: null,
      detalle: textoResultado(r.result).slice(0, 200) || null };
  }
  return interpretarLlamada(datosResultado(r.result));
}

export default async function handler(req, res) {
  if (req.method === "GET") return res.status(200).json({
    proveedor: "Sinfonai", configurado: !!SINFONAI_KEY,
    // Solo formato, nunca el valor: avisa si se pegó URL/Bearer/comillas.
    formato_corregido: !!SINFONAI_KEY && SINFONAI_KEY !== SINFONAI_KEY_CRUA.trim(),
  });
  if (req.method !== "POST") return res.status(405).json({ error: "Método no válido" });
  if (!SUPABASE_URL || !SUPABASE_ANON) return res.status(503).json({ error: "Llamadas no configuradas en servidor" });
  const { sesion, orden_id, accion, idempotencia } = req.body || {};
  if (!sesion || !orden_id) return res.status(400).json({ error: "Falta sesión o coche" });
  try {
    const ses = await rpc("panel_sesion", { p_sesion: sesion });
    if (ses?.usuario?.rol === "mecanico") return res.status(403).json({ error: "Sin permiso" });
    const ordenes = await rpc("panel_listar", { p_sesion: sesion });
    const o = (ordenes || []).find((x) => String(x.id) === String(orden_id));
    if (accion === "estado") {
      const callId = o?.datos?.llamada?.call_id;
      if (!callId) return res.status(400).json({ error: "Este coche no tiene llamada pedida a Sinfonai" });
      if (!SINFONAI_KEY) return res.status(503).json({ error: "Falta la clave de Sinfonai en el servidor" });
      const est = await estadoSinfonai(callId);
      return res.status(200).json({ ok: true, call_id: callId, ...est });
    }
    // Idempotencia: reintento/doble toque con la misma clave devuelve la
    // llamada ya pedida sin llamar otra vez.
    if (llamadaDuplicada(o, idempotencia)) {
      return res.status(200).json({ ok: true, estado: o.datos.llamada.estado,
        call_id: o.datos.llamada.call_id, duplicada: true });
    }
    const error = validarLlamada(o, ses?.taller, new Date(), idempotencia);
    if (error) return res.status(400).json({ error });
    if (!SINFONAI_KEY) return res.status(503).json({
      error: SINFONAI_KEY_CRUA.trim()
        ? "En Vercel está pegada la dirección de Sinfonai, pero no la clave. Pega solo la clave en SINFONAI_API_KEY. No se ha llamado a nadie."
        : "Falta guardar la clave de Sinfonai en el servidor de Asentra (Vercel). No se ha llamado a nadie.",
      falta_clave_servidor: true,
    });
    const claveEnCurso = idempotencia ? `${orden_id}:${idempotencia}` : "";
    if (claveEnCurso && llamadasEnCursoServidor.has(claveEnCurso)) {
      return res.status(409).json({ error: "Esa llamada ya se está pidiendo. No se ha duplicado.",
        duplicada_en_curso: true });
    }
    if (claveEnCurso) llamadasEnCursoServidor.set(claveEnCurso, Date.now());
    try {
      const llamada = await llamarSinfonai(o, ses?.taller?.nombre);
      return res.status(200).json({ ok: true, estado: "llamada_solicitada", ...llamada });
    } finally {
      if (claveEnCurso) llamadasEnCursoServidor.delete(claveEnCurso);
    }
  } catch (e) {
    if (e?.name === "AbortError" && accion === "estado") {
      return res.status(200).json({ ok: true, estado: "llamada_en_curso", finalizada: false, contestada: false, duracion_seg: null, resumen: null, detalle: null });
    }
    return res.status(502).json({ error: e?.name === "AbortError" ? "Sinfonai tardó demasiado. Comprueba antes de reintentar." : (e.message || "Error de llamada") });
  }
}
