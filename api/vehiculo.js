// Datos del coche en servidor. Las claves viven solo en variables de Vercel.
// InfoCoche Datos Técnicos está SOLO en pruebas: únicamente matrículas
// falsas 0010BBB-0019BBB contra pre-api. Una matrícula real nunca se manda
// a InfoCoche en este modo. Autoref sigue siendo VIN -> marca/modelo/motor.
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_ANON_KEY;
const AUTOREF_KEY = String(process.env.AUTOREF_API_KEY || "").trim();
const INFOCOCHE_KEY = String(process.env.INFOCOCHE_API_KEY || "").trim();
const INFOCOCHE_BASE = String(process.env.INFOCOCHE_API_BASE_URL || "https://pre-api.infocoche.net/tecdata/v1").replace(/\/$/, "");
const INFOCOCHE_MODE = String(process.env.INFOCOCHE_MODE || "test").trim().toLowerCase();

const cacheInfoCoche = new Map();
const llamadasInfoCoche = [];
const INFOCOCHE_CACHE_MS = 24 * 60 * 60 * 1000;
const INFOCOCHE_MAX_HORA = 30;

async function rpc(nombre, args) {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${nombre}`, {
    method: "POST",
    headers: { apikey: SUPABASE_ANON, Authorization: `Bearer ${SUPABASE_ANON}`, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  const t = await r.text();
  let d = null;
  try { d = t ? JSON.parse(t) : null; } catch {}
  if (!r.ok) throw new Error((d && (d.message || d.hint)) || `Error ${r.status}`);
  return d;
}
const limpio = (s) => String(s || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
// Mismo error claro que en pantalla: nombra el carácter malo, sin corregir.
export function errorMatriculaModerna(valor) {
  const m = String(valor || "").toUpperCase().replace(/[\s-]/g, "");
  if (!m) return "Pon la matrícula: son 4 números y 3 consonantes, tipo 1234BCD.";
  if (/^[0-9]{4}[BCDFGHJKLMNPRSTVWXYZ]{3}$/.test(m)) return "";
  if (m.length !== 7) return `Son 4 números y 3 consonantes, tipo 1234BCD. Has puesto ${m.length} caracteres.`;
  const donde = ["la primera de las 3 letras", "la letra del medio", "la última letra"];
  for (let i = 0; i < 4; i++)
    if (!/\d/.test(m[i])) return `La «${m[i]}» está entre los 4 primeros caracteres, y ahí van números. Revisa la posición ${i + 1} mirando el coche.`;
  for (let i = 4; i < 7; i++) {
    const c = m[i];
    if (/\d/.test(c)) return `El «${c}» está entre las 3 últimas, y ahí van consonantes. Revisa ${donde[i - 4]} mirando el coche.`;
    if (!"BCDFGHJKLMNPRSTVWXYZ".includes(c))
      return `La ${c} no existe en matrículas modernas. Revisa ${donde[i - 4]}${c === "I" ? ": puede ser T o L." : " mirando el coche."}`;
  }
  return "Son 4 números y 3 consonantes, tipo 1234BCD.";
}
export const esMatriculaPruebaInfoCoche = (matricula) => /^001[0-9]BBB$/.test(limpio(matricula));

export function mapearInfoCoche(matricula, respuesta) {
  const d = respuesta?.data || {};
  const vin = limpio(d.vin);
  const vinValido = /^[A-HJ-NPR-Z0-9]{17}$/.test(vin);
  const fecha = String(d.registration_date || d.first_registration_date || "");
  const ano = /^\d{4}/.test(fecha) ? Number(fecha.slice(0, 4)) : null;
  return {
    encontrado: true,
    matricula: limpio(matricula),
    // El VIN de ejemplo NUNCA viaja como vin: va aparte como vin_ejemplo
    // para enseñarlo en el banner de prueba sin que ningún cliente lo
    // ponga en la casilla ni lo guarde como VIN real del coche.
    vin: "",
    vin_ejemplo: vinValido ? vin : "",
    no_guardar: true,
    prueba: true,
    fuente: "infocoche_pruebas",
    billed: respuesta?.billed === true,
    mensaje: vinValido
      ? "InfoCoche en pruebas: VIN de ejemplo, no real. No se pone en la casilla ni se guarda."
      : "InfoCoche en pruebas: el ejemplo trae un bastidor corto, no es un VIN válido.",
    datos: {
      marca: d.brand || "",
      modelo: d.model || "",
      motor: "",
      combustible: d.fuel || "",
      combustible_secundario: d.fuel_secondary || "",
      ano,
      fecha_matriculacion: fecha || null,
      co2: d.co2_emissions ?? null,
      seguro_en_vigor: d.insured ?? null,
      baja_temporal: d.deregistered ?? null,
      rellamada_pendiente: d.pending_recalls ?? null,
      vin_corto: vin && !vinValido ? vin : "",
      fuente: "infocoche_pruebas",
      prueba: true,
      no_guardar: true,
    },
  };
}

function mensajeErrorInfoCoche(codigo) {
  if (codigo === "ICTD_700") return "InfoCoche en pruebas: esa matrícula de ejemplo no tiene datos en el registro.";
  if (codigo === "ICTD_701") return "InfoCoche en pruebas: el vehículo de ejemplo no tiene datos técnicos registrados.";
  if (codigo === "ICTD_901") return "InfoCoche en pruebas: fallo temporal de ejemplo. Reintenta en unos minutos.";
  if (codigo === "ICTD_902") return "InfoCoche en pruebas: sin consultas de prueba disponibles. No se ha cobrado nada.";
  return "InfoCoche en pruebas no pudo responder. No se ha usado ninguna matrícula real.";
}

async function fetchConTimeout(url, opciones = {}, ms = 12000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), ms);
  try {
    return await fetch(url, { ...opciones, signal: ctrl.signal });
  } finally {
    clearTimeout(timer);
  }
}

async function consultarInfoCochePrueba(matricula) {
  if (INFOCOCHE_MODE !== "test" || INFOCOCHE_BASE !== "https://pre-api.infocoche.net/tecdata/v1" || !INFOCOCHE_KEY) {
    return { status: 503, body: { error: "InfoCoche de pruebas no configurado en servidor" } };
  }
  const ahora = Date.now();
  const guardado = cacheInfoCoche.get(matricula);
  if (guardado && ahora - guardado.cuando < INFOCOCHE_CACHE_MS) {
    return { status: 200, body: { ...guardado.body, cache: true, billed: false } };
  }
  while (llamadasInfoCoche.length && ahora - llamadasInfoCoche[0] > 60 * 60 * 1000) llamadasInfoCoche.shift();
  if (llamadasInfoCoche.length >= INFOCOCHE_MAX_HORA) {
    return { status: 429, body: { error: "Límite de pruebas InfoCoche alcanzado esta hora. Reintenta más tarde." } };
  }

  const estadoRes = await fetchConTimeout(`${INFOCOCHE_BASE}/status`, { headers: { Accept: "application/json" } }, 5000);
  const estado = await estadoRes.json().catch(() => null);
  if (!estadoRes.ok || estado?.operational !== true) {
    return {
      status: 200,
      body: {
        encontrado: false, prueba: true,
        mensaje: "InfoCoche en pruebas no está operativo ahora mismo. No se ha gastado consulta.",
      },
    };
  }

  llamadasInfoCoche.push(ahora);
  const r = await fetchConTimeout(`${INFOCOCHE_BASE}/query`, {
    method: "POST",
    headers: { "X-IC-API-KEY": INFOCOCHE_KEY, "Content-Type": "application/json", Accept: "application/json" },
    body: JSON.stringify({ plate: matricula, echo: { internal_id: `ASENTRA-TEST-${matricula}` } }),
  });
  const data = await r.json().catch(() => null);
  if (data?.code === "ICTD_000" && data?.data) {
    const body = mapearInfoCoche(matricula, data);
    cacheInfoCoche.set(matricula, { cuando: ahora, body });
    return { status: 200, body };
  }
  if (data?.code) {
    return {
      status: 200,
      body: { encontrado: false, prueba: true, codigo: data.code, billed: data.billed === true, mensaje: mensajeErrorInfoCoche(data.code) },
    };
  }
  return { status: 502, body: { error: `InfoCoche de pruebas respondió ${r.status}. No se ha usado ninguna matrícula real.` } };
}

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ error: "Método no válido" });
  if (!SUPABASE_URL || !SUPABASE_ANON)
    return res.status(503).json({ error: "Datos del coche no configurados en servidor" });
  const { sesion, matricula, vin } = req.body || {};
  const mat = limpio(matricula), v = limpio(vin);
  if (!sesion) return res.status(401).json({ error: "Sesión caducada" });
  const errorMat = errorMatriculaModerna(matricula);
  if (errorMat) return res.status(400).json({ error: errorMat });
  try {
    const ses = await rpc("panel_sesion", { p_sesion: sesion });
    if (ses?.usuario?.rol === "mecanico") return res.status(403).json({ error: "Sin permiso" });

    // Pruebas InfoCoche antes que caché/Autoref: una matrícula falsa jamás
    // gasta Autoref ni se guarda como coche real en la caché de Supabase.
    if (esMatriculaPruebaInfoCoche(mat)) {
      const resultado = await consultarInfoCochePrueba(mat);
      return res.status(resultado.status).json(resultado.body);
    }

    const cache = await rpc("panel_vehiculo_cache", { p_sesion: sesion, p_matricula: mat, p_vin: v });
    if (cache?.encontrado && (cache.vin || Object.keys(cache.datos || {}).length))
      return res.status(200).json({ ...cache, cache: true });

    if (!/^[A-HJ-NPR-Z0-9]{17}$/.test(v))
      return res.status(200).json({
        encontrado: false, necesita_vin: true, prueba: true,
        mensaje: "InfoCoche está en pruebas: solo funciona con 0010BBB-0019BBB. Tu matrícula real no se ha enviado ni ha gastado consulta; escanea el VIN una vez y Asentra lo recordará.",
      });

    if (!AUTOREF_KEY)
      return res.status(503).json({ error: "Autoref no configurado en servidor" });
    const uso = await rpc("panel_autoref_reservar", { p_sesion: sesion });
    if (!uso?.permitido)
      return res.status(429).json({ error: `Límite Autoref del mes alcanzado (${uso?.usadas}/${uso?.limite}). Escribe los datos a mano.` });

    const r = await fetchConTimeout(`https://api-gateway.autoref.eu/vehicles/${encodeURIComponent(v)}?lang=es&group=car`, {
      headers: { "x-api-key": AUTOREF_KEY, Accept: "application/json" },
    });
    const data = await r.json().catch(() => null);
    if (!r.ok) return res.status(502).json({ error: data?.detail || data?.message || `Autoref respondió ${r.status}. Escribe los datos a mano.` });
    const bruto = Array.isArray(data) ? data[0] : (data?.data?.[0] || data?.VIN_INFO || data);
    const item = bruto ? {...(bruto.configurations?.[0] || {}), ...bruto} : null;
    if (!item) return res.status(200).json({ encontrado: false, mensaje: "Autoref no encontró ese VIN. Revisa el bastidor o escribe a mano." });
    const datos = {
      marca: item.BRAND || "", modelo: item.BRAND_MODEL || [item.MODEL, item.MODEL2].filter(Boolean).join(" "),
      motor: [item.POWER_DIN ? `${Math.round(item.POWER_DIN)} CV` : "", item.FUEL || ""].filter(Boolean).join(" · "),
      combustible: item.FUEL || "", potencia_cv: item.POWER_DIN || null,
      ano: item.DATE_FIRST_CIRCULATION || null,
      variante: [item.MODEL2, item.MODEL3].filter(Boolean).join(" ") || item.VARIANT || "",
      version: item.VERSION || item.MODEL_COC || "",
      carroceria: item.BODY || item.BODY_TYPE || "",
      caja: Array.isArray(item.GEARBOX) ? item.GEARBOX.join(", ") : (item.GEARBOX || item.TRANSMISSION || ""),
      traccion: item.DRIVETRAIN || "",
      potencia_kw: item.POWER_KW || null,
      fuente: "autoref",
    };
    await rpc("panel_vehiculo_guardar", { p_sesion: sesion, p_matricula: mat, p_vin: v, p_datos: datos });
    return res.status(200).json({ encontrado: true, matricula: mat, vin: v, datos, fuente: "autoref", uso });
  } catch (e) {
    const msg = e?.name === "AbortError" ? "La búsqueda tardó demasiado. Reintenta o escribe a mano." : (e.message || "Error buscando el vehículo");
    return res.status(502).json({ error: msg });
  }
}
