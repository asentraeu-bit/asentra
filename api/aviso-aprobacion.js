// Aviso correo al jefe cuando el cliente aprueba desde su enlace.
// Solo envía si: el jefe puso su correo en Ajustes (RPC
// aviso_aprobacion_datos, SQL v58) Y el servidor tiene RESEND_API_KEY
// (+ AVISO_CORREO_FROM opcional). Sin eso responde 501 honesto y no
// envía nada; el aviso en la app (Hoy/notificación) sigue funcionando.
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_ANON_KEY;

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ error: "Solo POST" });
  const token = String(req.body?.token || "");
  if (!/^[a-f0-9]{32,}$/i.test(token)) return res.status(400).json({ error: "Enlace no válido" });
  if (!SUPABASE_URL || !SUPABASE_ANON)
    return res.status(501).json({ enviado: false, motivo: "Servidor sin configurar" });
  let datos;
  try {
    const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/aviso_aprobacion_datos`, {
      method: "POST",
      headers: {
        apikey: SUPABASE_ANON,
        authorization: `Bearer ${SUPABASE_ANON}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ p_token: token }),
    });
    if (!r.ok) return res.status(501).json({ enviado: false, motivo: "SQL v58 sin aplicar" });
    datos = await r.json();
  } catch {
    return res.status(502).json({ enviado: false, motivo: "No se pudo comprobar" });
  }
  if (!datos?.correo_jefe)
    return res.status(200).json({ enviado: false, motivo: "Sin correo del jefe en Ajustes" });
  const key = process.env.RESEND_API_KEY;
  if (!key)
    return res.status(501).json({ enviado: false, motivo: "Falta RESEND_API_KEY en el servidor" });
  const from = process.env.AVISO_CORREO_FROM || "Asentra <avisos@asentra.es>";
  const total = Number(datos.total || 0).toFixed(2).replace(".", ",");
  try {
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { authorization: `Bearer ${key}`, "content-type": "application/json" },
      body: JSON.stringify({
        from,
        to: [datos.correo_jefe],
        subject: `Cliente aprobó: ${datos.matricula || ""} · ${datos.taller || "Tu taller"}`,
        text: `El cliente ${datos.cliente || ""} aprobó el presupuesto de ${datos.matricula || ""} (${total} € con IVA) desde su enlace.\nYa puede avanzar en Asentra: https://asentra.vercel.app`,
      }),
    });
    if (!r.ok) return res.status(502).json({ enviado: false, motivo: "El correo falló" });
    return res.status(200).json({ enviado: true });
  } catch {
    return res.status(502).json({ enviado: false, motivo: "El correo falló" });
  }
}
