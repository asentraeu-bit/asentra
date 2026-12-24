// Importar PDF de presupuesto/valoración del propio taller.
// Lee SOLO el PDF que sube el taller: sin bases de datos ni marcas de
// terceros. Extrae texto (PDF con texto), detecta datos y líneas, y marca
// dudosos. Nada se crea sin revisión editable en la app.
import zlib from "node:zlib";

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_ANON_KEY;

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

// --- Extracción de texto PDF (streams FlateDecode o sin comprimir) ---
function decodificarLiteral(s) {
  return s.replace(/\\([nrtbf()\\])/g, (m, c) => ({ n: "\n", r: "", t: " ", b: "", f: "", "(": "(", ")": ")", "\\": "\\" }[c]))
    .replace(/\\([0-7]{1,3})/g, (m, o) => String.fromCharCode(parseInt(o, 8)))
    .replace(/\\\r?\n/g, "");
}
function decodificarHex(h) {
  h = h.replace(/\s/g, ""); if (h.length % 2) h += "0";
  const bytes = Buffer.from(h, "hex");
  if (bytes.length >= 2 && bytes[0] === 0xfe && bytes[1] === 0xff) {
    let out = ""; for (let i = 2; i + 1 < bytes.length; i += 2) out += String.fromCharCode(bytes.readUInt16BE(i));
    return out;
  }
  // Fuentes simples tipo WinAnsi: byte = carácter (con € y acentos latinos).
  return bytes.toString("latin1").replace(/\x80/g, "€");
}
export function textoDeContenido(contenido) {
  const s = contenido.toString("latin1");
  let out = "";
  // Tokens: (literal) Tj | [ (..) -120 (..) ] TJ | <hex> Tj | T* Td TD '
  const re = /\((?:\\.|[^()\\])*\)\s*(?:Tj|'|")|\[(?:[^\[\]]|\((?:\\.|[^()\\])*\))*\]\s*TJ|<([0-9A-Fa-f\s]+)>\s*Tj|\bT\*|\b-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?\s+T[dD]\b/g;
  let m;
  while ((m = re.exec(s))) {
    const tok = m[0];
    if (/^T\*$/.test(tok) || /T[dD]$/.test(tok)) { out += "\n"; continue; }
    if (m[1] !== undefined) { out += decodificarHex(m[1]); continue; }
    if (tok.startsWith("[")) {
      const partes = tok.match(/\((?:\\.|[^()\\])*\)|<([0-9A-Fa-f\s]+)>/g) || [];
      for (const p of partes) out += p.startsWith("(") ? decodificarLiteral(p.slice(1, -1)) : decodificarHex(p.slice(1, -1));
      out += "\n"; continue;
    }
    const lit = tok.match(/^\(((?:\\.|[^()\\])*)\)/);
    if (lit) out += decodificarLiteral(lit[1]) + "\n";
  }
  return out;
}
export function extraerTextoPdf(buf) {
  const latin = buf.toString("latin1");
  let texto = "";
  const re = /stream\r?\n/g; let m;
  while ((m = re.exec(latin))) {
    const ini = m.index + m[0].length;
    const fin = latin.indexOf("endstream", ini);
    if (fin < 0) break;
    let datos = buf.subarray(ini, fin);
    while (datos.length && (datos[datos.length - 1] === 10 || datos[datos.length - 1] === 13)) datos = datos.subarray(0, -1);
    let contenido = null;
    try { contenido = zlib.inflateSync(datos); }
    catch { try { contenido = zlib.inflateRawSync(datos); } catch { contenido = datos; } }
    const t = textoDeContenido(contenido);
    if (t.trim()) texto += t + "\n";
    re.lastIndex = fin + 9;
  }
  return texto.replace(/\u0000/g, "").replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim();
}

// --- Parseo de valoración/presupuesto ---
const sinAcentos = (s) => String(s || "").toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
export function importeEs(s) {
  if (s == null) return null;
  let t = String(s).replace(/[€\s]/g, "").trim();
  if (!/^-?\d[\d.,]*$/.test(t)) return null;
  if (t.includes(",") && t.includes(".")) t = t.replace(/\./g, "").replace(",", ".");
  else if (t.includes(",")) t = t.replace(",", ".");
  const n = Number(t);
  return Number.isFinite(n) ? Math.round(n * 100) / 100 : null;
}
const RE_IMPORTE = /(-?\d{1,3}(?:\.\d{3})*,\d{2}|-?\d+[.,]\d{2})\s*€?/g;
function ultimoImporte(linea) {
  const ms = [...String(linea).matchAll(RE_IMPORTE)];
  return ms.length ? importeEs(ms[ms.length - 1][1]) : null;
}
function trasEtiqueta(texto, etiquetas) {
  for (const e of etiquetas) {
    const re = new RegExp(e + "\\s*[:\\-]?\\s*([^\\n]{2,60})", "i");
    const m = texto.match(re);
    if (m) return m[1].trim().replace(/\s{2,}.*$/, "").trim();
  }
  return "";
}
const RE_NUM = String.raw`-?\d{1,3}(?:\.\d{3})*,\d{2}|-?\d+[.,]\d{2}`;
function importesDe(linea) {
  return [...String(linea).matchAll(new RegExp(RE_NUM, "g"))]
    .map((m) => ({ valor: importeEs(m[0]), indice: m.index, texto: m[0] }))
    .filter((x) => x.valor != null);
}
function cantidadEs(s) {
  const n = Number(String(s).replace(".", "").replace(",", "."));
  return Number.isFinite(n) && n > 0 && n <= 999 ? n : null;
}
// Cantidad × unitario = total de línea. Formas reales de valoración:
// "2 x 45,00 90,00" · "2 uds Pastillas 45,00 €/ud" · "1,5 h 40,00 60,00"
// "Pastillas 2 45,00 90,00" (columnas cantidad/unitario/total).
export function cantidadUnitario(linea) {
  const imps = importesDe(linea);
  if (!imps.length) return null;
  const ultimo = imps[imps.length - 1].valor;
  // a) cantidad x unitario [total]
  let m = String(linea).match(new RegExp(
    String.raw`(\d+(?:[.,]\d+)?)\s*(?:x|×)\s*(` + RE_NUM + String.raw`)\s*€?(?:\s*(?:=|total)?\s*(` + RE_NUM + String.raw`)\s*€?)?`, "i"));
  if (m) {
    const cantidad = cantidadEs(m[1]), unitario = importeEs(m[2]);
    const totalPdf = m[3] ? importeEs(m[3]) : Math.round(cantidad * unitario * 100) / 100;
    if (cantidad && unitario > 0) return { cantidad, unitario, total: totalPdf,
      nota: Math.abs(cantidad * unitario - totalPdf) > 0.02
        ? `Cantidad × unitario no cuadra con el total de línea (${cantidad} × ${unitario.toFixed(2)} ≠ ${totalPdf.toFixed(2)}): revisa` : "" };
  }
  // b) cantidad con unidad (uds/h) y unitario [/ud], con o sin total después
  m = String(linea).match(new RegExp(
    String.raw`(\d+(?:[.,]\d+)?)\s*(?:uds?|unidades?|h|horas?)\b[^0-9]{0,40}?(` + RE_NUM + String.raw`)\s*€?\s*(?:/\s*(?:ud|h|hora))?(?:\s+(` + RE_NUM + String.raw`)\s*€?)?`, "i"));
  if (m) {
    const cantidad = cantidadEs(m[1]), unitario = importeEs(m[2]);
    if (cantidad && unitario > 0) {
      const calculado = Math.round(cantidad * unitario * 100) / 100;
      const totalPdf = m[3] ? importeEs(m[3]) : calculado;
      return { cantidad, unitario, total: totalPdf,
        nota: Math.abs(calculado - totalPdf) > 0.02
          ? `Cantidad × unitario no cuadra con el total de línea (${cantidad} × ${unitario.toFixed(2)} ≠ ${totalPdf.toFixed(2)}): revisa` : "" };
    }
  }
  // c) columnas: ... cantidad unitario total (cantidad entera o decimal
  // justo antes del penúltimo importe, y cantidad × unitario = total)
  if (imps.length >= 2) {
    const unitario = imps[imps.length - 2].valor, totalPdf = ultimo;
    const antes = String(linea).slice(0, imps[imps.length - 2].indice);
    const qm = antes.match(/(\d+(?:[.,]\d+)?)\s*(?:uds?|h)?\s*$/i);
    const cantidad = qm ? cantidadEs(qm[1]) : null;
    if (cantidad && cantidad !== 1 && Math.abs(cantidad * unitario - totalPdf) <= 0.02)
      return { cantidad, unitario, total: totalPdf, nota: "" };
    if (cantidad && cantidad !== 1 && unitario > 0 && totalPdf > unitario)
      return { cantidad, unitario, total: totalPdf,
        nota: `Cantidad × unitario no cuadra con el total de línea (${cantidad} × ${unitario.toFixed(2)} ≠ ${totalPdf.toFixed(2)}): revisa` };
  }
  return { cantidad: 1, unitario: ultimo, total: ultimo, nota: "" };
}

export function parsearValoracion(texto) {
  const dudosos = [];
  const plano = texto.replace(/[ \t]+/g, " ");
  const matM = plano.toUpperCase().match(/\b\d{4}[\s-]?[BCDFGHJKLMNPRSTVWXYZ]{3}\b/);
  const matricula = matM ? matM[0].replace(/[\s-]/g, "") : "";
  if (!matricula) dudosos.push("No se encontró matrícula en el PDF");
  const vinM = plano.toUpperCase().match(/\b[A-HJ-NPR-Z0-9]{17}\b/);
  const vin = vinM ? vinM[0] : "";
  if (!vin) dudosos.push("No se encontró VIN/bastidor");
  let cliente = trasEtiqueta(plano, ["cliente", "propietario", "titular", "asegurado"]);
  if (/^(matricula|vehiculo|telefono|vin|bastidor)/i.test(sinAcentos(cliente))) cliente = "";
  if (!cliente) dudosos.push("No se encontró cliente");
  const telM = plano.match(/(?:\+34|0034)?[\s.-]?([6789]\d{2})[\s.-]?(\d{3})[\s.-]?(\d{3})\b/);
  const telefono = telM ? telM[1] + telM[2] + telM[3] : "";
  const emailM = plano.match(/[\w.+-]+@[\w-]+\.[\w.]+/);
  const kmM = plano.match(/(?:km|kilometros|kilómetros)\s*[:\-]?\s*([\d.]{3,9})/i) || plano.match(/([\d.]{4,9})\s*km\b/i);
  const km = kmM ? kmM[1].replace(/\./g, "") : "";
  const vehiculo = trasEtiqueta(plano, ["vehiculo", "vehículo", "modelo", "coche"]);
  const averia = trasEtiqueta(plano, ["averia", "avería", "trabajo", "reparacion", "reparación", "concepto general"]);
  const ivaIncluidoTexto = /iva incluido|precios con iva|importes con iva|total con iva|iva incl\./i.test(sinAcentos(plano));

  const lineas = [];
  const totales = { base: null, iva: null, total: null, base_inferida: false };
  for (const cruda of plano.split("\n")) {
    const linea = cruda.trim();
    if (linea.length < 3) continue;
    const baja = sinAcentos(linea);
    const imp = ultimoImporte(linea);
    if (imp != null && /^(total|importe total|total a pagar|total factura|total con iva|total \(iva incluido\))\b/.test(baja) &&
        !/subtotal/.test(baja)) { totales.total = imp; continue; }
    if (imp != null && /^(base imponible|subtotal|base|neto|importe neto)\b/.test(baja)) { totales.base = imp; continue; }
    if (imp != null && /^iva\b/.test(baja) && baja.length < 60) { totales.iva = imp; continue; }
    if (/^(matricula|vin|bastidor|cliente|telefono|vehiculo|modelo|km|fecha|presupuesto n|valoracion n|pagina)/.test(baja)) continue;
    if (imp == null || imp <= 0) continue;
    const cu = cantidadUnitario(linea);
    if (!cu || !(cu.total > 0)) continue;
    let concepto = linea.replace(RE_IMPORTE, " ")
      .replace(/\b\d+(?:[.,]\d+)?\s*(?:x|×|ud|uds|unidades|h|horas?)\b/gi, " ")
      .replace(/\s{2,}/g, " ").replace(/^[\s\-·|]+|[\s\-·|:]+$/g, "").trim();
    if (concepto.length < 3 || /^(total|iva|base|subtotal)/i.test(sinAcentos(concepto))) continue;
    const refEtiqueta = concepto.match(/\bref(?:erencia)?\.?\s*[:\-]?\s*([A-Z0-9][A-Z0-9\-]{4,})/i);
    const refSuelta = concepto.match(/\b(?=[A-Z0-9\-]*\d)(?=[A-Z0-9\-]*[A-Z])[A-Z0-9]{2,}(?:-[A-Z0-9]{2,})+\b/i)
      || concepto.match(/\b\d{6,}\b/);
    const refCruda = refEtiqueta?.[1] || refSuelta?.[0] || "";
    const referencia = /\d/.test(refCruda) ? refCruda.replace(/-/g, "").toUpperCase() : "";
    const esManoObra = /mano de obra|horas? de|desmont|montaje|diagnosis|diagnóstico|pintura|chapa|reparacion|reparación|sustituir|sustitucion|sustitución/.test(baja);
    const tipo = esManoObra && !referencia ? "mano_obra" : "pieza";
    lineas.push({ concepto: concepto.slice(0, 120), referencia, tipo,
      cantidad: cu.cantidad, precio_unitario: cu.unitario, precio: cu.total, precio_pdf: cu.total,
      nota: cu.nota || "", dudosa: !referencia && tipo === "pieza" });
  }
  if (!lineas.length) dudosos.push("No se detectaron líneas con importe");
  const sumaPdf = Math.round(lineas.reduce((sum, l) => sum + l.precio_pdf, 0) * 100) / 100;
  const tol = Math.max(0.02, sumaPdf * 0.005);
  const cerca = (a, b) => a != null && b != null && Math.abs(a - b) <= tol;

  // IVA incluido o no: se decide por números, no por fe. Si las líneas
  // suman el TOTAL, llevan IVA y se pasan a sin IVA. Si suman la BASE (o
  // base×1,21 = total), ya van sin IVA. El texto «IVA incluido» refuerza.
  let ivaIncluido = false;
  if (lineas.length) {
    if (cerca(sumaPdf, totales.base)) ivaIncluido = false;
    else if (cerca(sumaPdf, totales.total)) ivaIncluido = true;
    else if (totales.total != null && cerca(Math.round(sumaPdf * 1.21 * 100) / 100, totales.total)) ivaIncluido = false;
    else if (ivaIncluidoTexto) ivaIncluido = true;
    else if (totales.base != null)
      dudosos.push(`Las líneas suman ${sumaPdf.toFixed(2)} € y la base del PDF es ${totales.base.toFixed(2)} €: revisa importes antes de crear`);
    else if (totales.total != null)
      dudosos.push(`Las líneas suman ${sumaPdf.toFixed(2)} € y el total del PDF es ${totales.total.toFixed(2)} €: no cuadra ni con IVA ni sin IVA, revisa importes`);
  }
  if (ivaIncluido && lineas.length) {
    // Base objetivo: la del PDF, o total−IVA, o total÷1,21. Se ajusta la
    // línea mayor para que la suma sin IVA cuadre al céntimo.
    let baseObjetivo = totales.base;
    if (baseObjetivo == null && totales.total != null && totales.iva != null)
      baseObjetivo = Math.round((totales.total - totales.iva) * 100) / 100;
    if (baseObjetivo == null && totales.total != null)
      baseObjetivo = Math.round(totales.total / 1.21 * 100) / 100;
    for (const l of lineas) {
      l.precio = Math.round(l.precio_pdf / 1.21 * 100) / 100;
      l.precio_unitario = Math.round(l.precio_unitario / 1.21 * 100) / 100;
    }
    if (baseObjetivo != null) {
      const sumaBase = Math.round(lineas.reduce((sum, l) => sum + l.precio, 0) * 100) / 100;
      const dif = Math.round((baseObjetivo - sumaBase) * 100) / 100;
      if (dif !== 0 && Math.abs(dif) <= 0.05) {
        const mayor = lineas.reduce((a, b) => (b.precio > a.precio ? b : a), lineas[0]);
        mayor.precio = Math.round((mayor.precio + dif) * 100) / 100;
        if (mayor.cantidad > 0)
          mayor.precio_unitario = Math.round(mayor.precio / mayor.cantidad * 100) / 100;
      }
      if (totales.base == null) { totales.base = baseObjetivo; totales.base_inferida = true; }
    }
    dudosos.push("IVA incluido detectado: líneas pasadas a sin IVA (÷1,21), revísalas");
  }
  if (totales.base == null && totales.total != null && totales.iva != null) {
    totales.base = Math.round((totales.total - totales.iva) * 100) / 100;
    totales.base_inferida = true;
  }
  if (totales.iva == null && totales.base != null && totales.total != null)
    totales.iva = Math.round((totales.total - totales.base) * 100) / 100;
  if (totales.total != null && totales.base != null && totales.iva != null &&
      Math.abs(totales.base + totales.iva - totales.total) > 0.02)
    dudosos.push("Base + IVA no cuadra con el total del PDF");
  if (lineas.some((l) => l.nota)) dudosos.push("Hay líneas donde cantidad × unitario no cuadra con su total: míralas");
  if (lineas.some((l) => l.dudosa)) dudosos.push("Hay piezas sin referencia: compruébalas antes de pedir");
  const suma = Math.round(lineas.reduce((sum, l) => sum + l.precio, 0) * 100) / 100;
  return { matricula, vin, cliente, telefono, email: emailM ? emailM[0] : "", km, vehiculo, averia,
    lineas, totales, suma_lineas: suma, suma_pdf: sumaPdf,
    iva_incluido_detectado: ivaIncluido, dudosos };
}

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ error: "Método no válido" });
  if (!SUPABASE_URL || !SUPABASE_ANON) return res.status(503).json({ error: "Importación no configurada en servidor" });
  const { sesion, pdf_base64, nombre } = req.body || {};
  if (!sesion) return res.status(401).json({ error: "Sesión caducada" });
  if (!pdf_base64 || typeof pdf_base64 !== "string") return res.status(400).json({ error: "Falta el PDF" });
  if (pdf_base64.length > 14_000_000) return res.status(413).json({ error: "PDF demasiado grande (máx. 10 MB)" });
  try {
    const ses = await rpc("panel_sesion", { p_sesion: sesion });
    if (!ses?.usuario) return res.status(401).json({ error: "Sesión caducada" });
    if (ses.usuario.rol === "mecanico") return res.status(403).json({ error: "Sin permiso" });
    const buf = Buffer.from(pdf_base64.replace(/^data:application\/pdf;base64,/, ""), "base64");
    if (buf.subarray(0, 5).toString() !== "%PDF-") return res.status(400).json({ error: "Eso no es un PDF" });
    const texto = extraerTextoPdf(buf);
    const letras = (texto.match(/[A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9]/g) || []).length;
    if (letras < 40) {
      return res.status(200).json({ ok: true, escaneado: true, nombre: String(nombre || "").slice(0, 80),
        mensaje: "Este PDF parece escaneado (sin texto). No invento datos: escríbelo a mano en Recepción o haz foto a la matrícula/VIN y rellena las líneas." });
    }
    const datos = parsearValoracion(texto);
    return res.status(200).json({ ok: true, escaneado: false, nombre: String(nombre || "").slice(0, 80), texto_chars: texto.length, ...datos });
  } catch (e) {
    return res.status(500).json({ error: e.message || "No se pudo leer el PDF" });
  }
}
