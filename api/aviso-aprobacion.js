// Aviso correo al jefe cuando el cliente aprueba desde su enlace.
// v59: el destino vive SOLO en el servidor (AVISO_CORREO_JEFE); ninguna
// RPC devuelve el correo a quien tenga el enlace del cliente. El envío
// se reclama una sola vez en la base (aviso_aprobacion_reclamar) y se
// confirma tras enviar: relanzar esta llamada no reenvía el correo.
// Sin RESEND_API_KEY, AVISO_CORREO_JEFE o SUPABASE_SERVICE_ROLE_KEY
// responde 501 honesto. v60: reclamar/confirmar exigen service_role,
// así quien tenga el enlace del cliente no puede impedir el aviso.
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_SERVICE_ROLE_KEY; // v60: solo servidor

async function rpc(nombre, cuerpo) {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${nombre}`, {
    method: "POST",
    headers: {
      apikey: SUPABASE_ANON,
      authorization: `Bearer ${SUPABASE_ANON}`,
      "content-type": "application/json",
    },
    body: JSON.stringify(cuerpo),
  });
  if (!r.ok) throw new Error(nombre);
  return r.json();
}

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ error: "Solo POST" });
  const token = String(req.body?.token || "");
  if (!/^[a-f0-9]{32,}$/i.test(token)) return res.status(400).json({ error: "Enlace no válido" });
  const destino = process.env.AVISO_CORREO_JEFE;
  const key = process.env.RESEND_API_KEY;
  if (!SUPABASE_URL || !SUPABASE_ANON || !destino || !key)
    return res.status(501).json({ enviado: false, motivo: "Correo de aviso sin configurar en el servidor (faltan RESEND_API_KEY, AVISO_CORREO_JEFE o SUPABASE_SERVICE_ROLE_KEY)" });
  let datos;
  try {
    datos = await rpc("aviso_aprobacion_reclamar", { p_token: token });
  } catch {
    return res.status(501).json({ enviado: false, motivo: "SQL v60 sin aplicar" });
  }
  if (!datos?.reclamado)
    return res.status(200).json({ enviado: false, motivo: "Aviso ya enviado o sin aprobación" });
  const from = process.env.AVISO_CORREO_FROM || "Asentra <avisos@asentra.es>";
  const total = Number(datos.total || 0).toFixed(2).replace(".", ",");
  try {
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { authorization: `Bearer ${key}`, "content-type": "application/json" },
      body: JSON.stringify({
        from,
        to: [destino],
        subject: `Cliente aprobó: ${datos.matricula || ""} · ${datos.taller || "Tu taller"}`,
        text: `El cliente ${datos.cliente || ""} aprobó el presupuesto de ${datos.matricula || ""} (${total} € con IVA) desde su enlace.\nYa puede avanzar en Asentra: https://asentra.vercel.app`,
      }),
    });
    if (!r.ok) return res.status(502).json({ enviado: false, motivo: "El correo falló" });
  } catch {
    return res.status(502).json({ enviado: false, motivo: "El correo falló" });
  }
  await rpc("aviso_aprobacion_confirmar", { p_token: token }).catch(() => {});
  return res.status(200).json({ enviado: true });
}
