// Autoref en servidor: la clave vive solo en variables de Vercel.
// Docs Autoref: VIN -> marca/modelo/motor. No hay endpoint público
// matrícula -> VIN; la matrícula se resuelve desde caché/Asentra.
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_ANON_KEY;
const AUTOREF_KEY = String(process.env.AUTOREF_API_KEY || "").trim();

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

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ error: "Método no válido" });
  if (!SUPABASE_URL || !SUPABASE_ANON || !AUTOREF_KEY)
    return res.status(503).json({ error: "Autoref no configurado en servidor" });
  const { sesion, matricula, vin } = req.body || {};
  const mat = limpio(matricula), v = limpio(vin);
  if (!sesion) return res.status(401).json({ error: "Sesión caducada" });
  if (!/^[0-9]{4}[BCDFGHJKLMNPRSTVWXYZ]{3}$/.test(mat))
    return res.status(400).json({ error: "Pon una matrícula española moderna válida" });
  try {
    const ses = await rpc("panel_sesion", { p_sesion: sesion });
    if (ses?.usuario?.rol === "mecanico") return res.status(403).json({ error: "Sin permiso" });

    const cache = await rpc("panel_vehiculo_cache", { p_sesion: sesion, p_matricula: mat, p_vin: v });
    if (cache?.encontrado && (cache.vin || Object.keys(cache.datos || {}).length))
      return res.status(200).json({ ...cache, cache: true });

    if (!/^[A-HJ-NPR-Z0-9]{17}$/.test(v))
      return res.status(200).json({
        encontrado: false, necesita_vin: true,
        mensaje: "Escanea el VIN una vez y Asentra lo recordará.",
      });

    const uso = await rpc("panel_autoref_reservar", { p_sesion: sesion });
    if (!uso?.permitido)
      return res.status(429).json({ error: `Límite Autoref del mes alcanzado (${uso?.usadas}/${uso?.limite}). Escribe los datos a mano.` });

    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 12000);
    let r;
    try {
      // OpenAPI oficial: producción va por api-gateway; api.autoref.eu
      // es el backend/docs y responde 403 "must go through API Gateway".
      r = await fetch(`https://api-gateway.autoref.eu/vehicles/${encodeURIComponent(v)}?lang=es&group=car`, {
        headers: { "x-api-key": AUTOREF_KEY, Accept: "application/json" }, signal: ctrl.signal,
      });
    } finally { clearTimeout(timer); }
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
    const msg = e?.name === "AbortError" ? "Autoref tardó demasiado. Reintenta o escribe a mano." : (e.message || "Error buscando el vehículo");
    return res.status(502).json({ error: msg });
  }
}
