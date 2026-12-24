// Precios públicos orientativos de recambios, dentro de Asentra.
// Solo páginas públicas sin cuenta. Si una fuente bloquea (403/429) o exige
// cuenta, se descarta sin trucos. Nada de precios inventados: cada oferta
// lleva fuente, enlace y fecha de consulta. Caché 6 h por búsqueda.
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_ANON = process.env.SUPABASE_ANON_KEY;
const CACHE_MS = 6 * 60 * 60 * 1000;
const cache = new Map();
const llamadas = [];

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

const norm = (s) => String(s || "").toUpperCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^A-Z0-9]/g, "");
const sinAcentos = (s) => String(s || "").toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
// Filtro automoción coche estricto: un taller de coches nunca debe ver
// piezas de bici/moto/patinete/juguete (caso real: "Kit antipinchazos"
// devolvía un kit de bicicleta Muc-Off). Se mira título y enlace.
const NO_COCHE = /\b(bicicleta|bicicletas|bici|ciclismo|ciclista|bike|biking|cycling|fahrrad|velo|mtb|e-?bike|moto|motos|motocicleta|motorcycle|motorrad|motocross|scooter|patinete|juguete|juguetes|toy|toys|infantil|nino|ninos|kids|quad|atv|muc-?off|tubeless)\b/;
const esDeCoche = (p) => !NO_COCHE.test(sinAcentos(`${p?.titulo || ""} ${p?.url || ""}`));
// Exacta SOLO si el título o la referencia del producto llevan la referencia
// buscada. La URL, el texto de la página o salir en la búsqueda no bastan:
// eso es equivalente y exige confirmación de compatibilidad en la app.
export function contieneReferencia(texto, refNorm) {
  if (!refNorm || refNorm.length < 4) return false;
  const t = norm(texto);
  let i = t.indexOf(refNorm);
  while (i >= 0) {
    const antes = i > 0 ? t[i - 1] : "";
    const despues = t[i + refNorm.length] || "";
    // Pegada a otro dígito = otra referencia más larga, no la buscada.
    if (!/\d/.test(antes) && !/\d/.test(despues)) return true;
    i = t.indexOf(refNorm, i + 1);
  }
  return false;
}
export function esExactaProducto(p, refNorm) {
  return contieneReferencia(p?.titulo, refNorm) ||
    contieneReferencia(p?.referencia_producto, refNorm);
}
function envioDeOferta(of) {
  const sd = Array.isArray(of?.shippingDetails) ? of.shippingDetails[0] : of?.shippingDetails;
  const v = sd?.shippingRate?.value ?? sd?.shippingRate?.price ?? null;
  const n = v == null ? null : Number(String(v).replace(",", "."));
  return Number.isFinite(n) && n >= 0 && n < 1000 ? Math.round(n * 100) / 100 : null;
}
const texto = (html) => String(html || "")
  .replace(/<script[\s\S]*?<\/script>/gi, " ").replace(/<style[\s\S]*?<\/style>/gi, " ")
  .replace(/<[^>]+>/g, " ").replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&")
  .replace(/\s+/g, " ").trim();

async function bajar(url, ms = 6000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), ms);
  try {
    const r = await fetch(url, {
      signal: ctrl.signal, redirect: "follow",
      headers: {
        "User-Agent": "Asentra/1.0 (+https://asentra.vercel.app; comparador precios publicos taller)",
        "Accept": "text/html,application/xhtml+xml,application/json",
        "Accept-Language": "es-ES,es;q=0.9",
      },
    });
    const cuerpo = (await r.text()).slice(0, 900000);
    return { ok: r.ok, status: r.status, url: r.url || url, cuerpo };
  } finally { clearTimeout(timer); }
}

// Productos con oferta en JSON-LD (lo que la tienda publica para buscadores).
function productosJsonLd(html, base) {
  const salida = [];
  const bloques = String(html).match(/<script[^>]+application\/ld\+json[^>]*>([\s\S]*?)<\/script>/gi) || [];
  for (const b of bloques) {
    const json = b.replace(/^<script[^>]*>/i, "").replace(/<\/script>$/i, "").trim();
    let datos;
    try { datos = JSON.parse(json); } catch { continue; }
    const pila = Array.isArray(datos) ? [...datos] : [datos];
    while (pila.length) {
      const n = pila.pop();
      if (!n || typeof n !== "object") continue;
      if (Array.isArray(n)) { pila.push(...n); continue; }
      if (n["@graph"]) pila.push(n["@graph"]);
      if (n.itemListElement) pila.push(n.itemListElement);
      if (n.item) pila.push(n.item);
      const tipo = String(n["@type"] || "");
      if (/Product/i.test(tipo) && n.offers) {
        const ofertas = Array.isArray(n.offers) ? n.offers : [n.offers];
        for (const of of ofertas) {
          const precio = Number(String(of.price ?? of.lowPrice ?? "").replace(",", "."));
          if (!(precio > 0 && precio < 20000)) continue;
          let url = String(of.url || n.url || base || "");
          try { url = new URL(url, base).href; } catch {}
          if (of.priceCurrency && String(of.priceCurrency).toUpperCase() !== "EUR") continue;
          const alto = Number(String(of.highPrice ?? "").replace(",", "."));
          salida.push({
            titulo: String(n.name || "").slice(0, 140),
            referencia_producto: String(n.sku || n.mpn || n.gtin13 || n.gtin || n.productID || n.model || "").slice(0, 60),
            precio: Math.round(precio * 100) / 100,
            precio_alto: alto > precio && alto < 20000 ? Math.round(alto * 100) / 100 : null,
            tiendas: Number(of.offerCount) > 0 ? Number(of.offerCount) : null,
            envio: envioDeOferta(of), plazo_dias: null,
            stock: Number(of.offerCount) > 1 ? `Precio desde, en ${of.offerCount} tiendas (comparador)`
              : /InStock/i.test(String(of.availability || "")) ? "En stock según la tienda"
              : /OutOfStock|SoldOut/i.test(String(of.availability || "")) ? "Sin stock según la tienda" : "",
            url,
          });
        }
      }
    }
  }
  return salida;
}

// Enlaces de producto de una página de búsqueda que mencionan la referencia.
function enlacesCandidatos(html, base, refNorm, consulta) {
  const vistos = new Set(), salida = [];
  const re = /<a[^>]+href=["']([^"']+)["'][^>]*>([\s\S]*?)<\/a>/gi;
  let m;
  while ((m = re.exec(html)) && salida.length < 40) {
    let url;
    try { url = new URL(m[1].replace(/&amp;/g, "&"), base); } catch { continue; }
    if (!/^https?:$/.test(url.protocol)) continue;
    if (NO_COCHE.test(sinAcentos(url.pathname + " " + texto(m[2])))) continue;
    const clave = url.origin + url.pathname;
    if (vistos.has(clave)) continue;
    const hay = norm(url.pathname + " " + texto(m[2]));
    const acierta = refNorm.length >= 4 ? hay.includes(refNorm)
      : consulta.split(/\s+/).filter((w) => w.length > 3).every((w) => hay.includes(norm(w)));
    if (!acierta) continue;
    if (/\/(buscar|search|busqueda|categoria|category|marca|brand)\b/i.test(url.pathname)) continue;
    vistos.add(clave);
    salida.push(url.href);
  }
  return salida.slice(0, 2);
}

// Comparadores que responden desde servidor sin cuenta (probado 2026-12-24):
// Bigshopper en 6 mercados EUR. Las tiendas ES de abajo bloquean hoy con 403
// al servidor; quedan como extra por si dejan de bloquear, sin trucos.
const FUENTES = [
  { id: "bigshopper-es", nombre: "Bigshopper España", pais: "ES", pais_nombre: "España", tipo_fuente: "Comparador", buscar: (q) => `https://bigshopper.es/search/?q=${encodeURIComponent(q)}` },
  { id: "bigshopper-de", nombre: "Bigshopper Alemania", pais: "DE", pais_nombre: "Alemania", tipo_fuente: "Comparador", buscar: (q) => `https://bigshopper.de/search/?q=${encodeURIComponent(q)}` },
  { id: "bigshopper-fr", nombre: "Bigshopper Francia", pais: "FR", pais_nombre: "Francia", tipo_fuente: "Comparador", buscar: (q) => `https://bigshopper.fr/search/?q=${encodeURIComponent(q)}` },
  { id: "bigshopper-it", nombre: "Bigshopper Italia", pais: "IT", pais_nombre: "Italia", tipo_fuente: "Comparador", buscar: (q) => `https://bigshopper.it/search/?q=${encodeURIComponent(q)}` },
  { id: "bigshopper-nl", nombre: "Bigshopper Países Bajos", pais: "NL", pais_nombre: "Países Bajos", tipo_fuente: "Comparador", buscar: (q) => `https://bigshopper.nl/search/?q=${encodeURIComponent(q)}` },
  { id: "bigshopper-be", nombre: "Bigshopper Bélgica", pais: "BE", pais_nombre: "Bélgica", tipo_fuente: "Comparador", buscar: (q) => `https://bigshopper.be/search/?q=${encodeURIComponent(q)}` },
  { id: "oscaro", nombre: "Oscaro", pais: "ES", pais_nombre: "España", tipo_fuente: "Tienda pública", buscar: (q) => `https://www.oscaro.es/search?q=${encodeURIComponent(q)}` },
  { id: "autodoc", nombre: "AUTODOC", pais: "ES", pais_nombre: "España", tipo_fuente: "Tienda pública", buscar: (q) => `https://www.autodoc.es/search?keyword=${encodeURIComponent(q)}` },
  { id: "endado", nombre: "Endado", pais: "ES", pais_nombre: "España", tipo_fuente: "Tienda pública", buscar: (q) => `https://www.endado.com/buscar?controller=search&s=${encodeURIComponent(q)}` },
  { id: "misterauto", nombre: "Mister Auto", pais: "ES", pais_nombre: "España", tipo_fuente: "Tienda pública", buscar: (q) => `https://www.mister-auto.es/search/?q=${encodeURIComponent(q)}` },
  { id: "recambioscoches", nombre: "Recambioscoches.es", pais: "ES", pais_nombre: "España", tipo_fuente: "Tienda pública", buscar: (q) => `https://www.recambioscoches.es/search?keyword=${encodeURIComponent(q)}` },
];

async function fuentePublica(f, consulta, refNorm, consultaEnlaces) {
  const ahora = new Date().toISOString();
  try {
    const busq = await bajar(f.buscar(consulta));
    if (busq.status === 403 || busq.status === 429)
      return { fuente: f.nombre, estado: "bloqueada", ofertas: [] };
    if (!busq.ok) return { fuente: f.nombre, estado: "sin_respuesta", ofertas: [] };

    const esExacta = (p) => esExactaProducto(p, refNorm);
    const caducaAt = new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString();
    const ofertas = [];
    // Exactas primero; el resto de la búsqueda son equivalentes/parecidos
    // reales de la fuente, etiquetados, nunca como si fueran la referencia.
    const directas = productosJsonLd(busq.cuerpo, busq.url).filter(esDeCoche)
      .sort((a, b) => (esExacta(b) - esExacta(a)) || a.precio - b.precio);
    for (const p of directas.slice(0, 4))
      ofertas.push({ proveedor: f.nombre, ...p, exacta: esExacta(p), pais: f.pais || "ES", pais_nombre: f.pais_nombre || "España", tipo_fuente: f.tipo_fuente || "Comparador", oficial: false,
        envio_publicado: p.envio != null,
        total: Math.round((p.precio + (p.envio || 0)) * 100) / 100,
        total_sin_envio: p.envio == null,
        fuente: f.nombre, consultada_at: ahora, caduca_at: caducaAt, publico: true });

    if (!ofertas.some((o) => o.exacta)) {
      for (const enlace of enlacesCandidatos(busq.cuerpo, busq.url, refNorm, consultaEnlaces || consulta)) {
        const prod = await bajar(enlace, 5000).catch(() => null);
        if (!prod || !prod.ok) continue;
        // Aunque la página mencione la referencia, exacta solo si la lleva
        // el título o la referencia del producto (JSON-LD).
        for (const p of productosJsonLd(prod.cuerpo, prod.url).filter(esDeCoche).slice(0, 2))
          ofertas.push({ proveedor: f.nombre, ...p, exacta: esExacta(p), pais: f.pais || "ES", pais_nombre: f.pais_nombre || "España", tipo_fuente: f.tipo_fuente || "Comparador", oficial: false,
            envio_publicado: p.envio != null,
            total: Math.round((p.precio + (p.envio || 0)) * 100) / 100,
            total_sin_envio: p.envio == null,
            url: p.url || prod.url, fuente: f.nombre, consultada_at: ahora, caduca_at: caducaAt, publico: true });
        if (ofertas.some((o) => o.exacta)) break;
      }
    }
    // Sin duplicados por enlace+precio.
    const unicas = [...new Map(ofertas.map((o) => [o.url + "|" + o.precio, o])).values()];
    return { fuente: f.nombre, estado: unicas.length ? "ok" : "sin_resultados", ofertas: unicas };
  } catch {
    return { fuente: f.nombre, estado: "sin_respuesta", ofertas: [] };
  }
}

// WooCommerce Store API: catálogo público pensado para leerse sin cuenta.

// "0451103316 filtro aceite Bosch" -> 0451103316 · "0 451 103 316" -> 0451103316
function extraerReferencia(textoRef) {
  const t = String(textoRef || "").trim();
  const grupos = t.match(/\d[\d\s.-]*\d/g) || [];
  for (const g of grupos) {
    const limpio = g.replace(/[^0-9]/g, "");
    if (limpio.length >= 6 && limpio.length <= 14) return limpio;
  }
  const tokens = t.split(/\s+/).map((w) => w.replace(/[^A-Za-z0-9]/g, ""))
    .filter((w) => w.length >= 5 && /\d/.test(w));
  tokens.sort((a, b) => b.length - a.length);
  return tokens[0] || "";
}

export default async function handler(req, res) {
  if (req.method !== "POST") return res.status(405).json({ error: "Método no válido" });
  if (!SUPABASE_URL || !SUPABASE_ANON)
    return res.status(503).json({ error: "Precios no configurados en servidor" });
  const { sesion, referencia, pieza, coche } = req.body || {};
  const ambito = req.body?.ambito === "espana" ? "espana" : "europa";
  if (!sesion) return res.status(401).json({ error: "Sesión caducada" });
  const ref = String(referencia || "").trim().slice(0, 60);
  const refLimpia = extraerReferencia(ref);
  const cocheTxt = String(coche || "").trim().slice(0, 60);
  const vinTxt = /^[A-HJ-NPR-Z0-9]{17}$/.test(String(req.body?.vin || "").trim().toUpperCase())
    ? String(req.body.vin).trim().toUpperCase() : "";
  // Sin referencia exacta se busca con contexto coche + marca-modelo (o VIN
  // si consta y no hay marca-modelo): "Kit antipinchazos" a secas trae bici.
  const baseGenerica = (ref || String(pieza || "")).trim();
  const conContexto = (extra) => {
    const partes = [baseGenerica];
    if (!/\bcoche\b/i.test(sinAcentos(baseGenerica))) partes.push("coche");
    if (extra) partes.push(extra);
    return partes.filter(Boolean).join(" ").trim().slice(0, 120);
  };
  const consulta = refLimpia || conContexto(cocheTxt || vinTxt);
  const consultaReserva = !refLimpia && (cocheTxt || vinTxt) ? conContexto("") : "";
  if (consulta.length < 3)
    return res.status(400).json({ error: "Pon la referencia de la pieza o pieza + coche para buscar precios." });
  try {
    const ses = await rpc("panel_sesion", { p_sesion: sesion });
    if (!ses?.usuario) return res.status(401).json({ error: "Sesión caducada" });
    if (ses.usuario.rol === "mecanico") return res.status(403).json({ error: "Sin permiso" });

    const clave = "v47:" + ambito + ":" + norm(consulta);
    const guardado = cache.get(clave);
    if (guardado && Date.now() - guardado.cuando < CACHE_MS)
      return res.status(200).json({ ...guardado.body, cache: true });

    const ahora = Date.now();
    while (llamadas.length && ahora - llamadas[0] > 60 * 60 * 1000) llamadas.shift();
    if (llamadas.length >= 60)
      return res.status(429).json({ error: "Muchas búsquedas esta hora. Reintenta más tarde o pide precio a tu distribuidor." });
    llamadas.push(ahora);

    const refNorm = refLimpia ? norm(refLimpia) : "";
    const fuentesAmbito = ambito === "espana" ? FUENTES.filter((f) => (f.pais || "ES") === "ES") : FUENTES;
    let resultados = await Promise.all(fuentesAmbito.map((f) => fuentePublica(f, consulta, refNorm, baseGenerica)));
    // Si marca-modelo/VIN estrecha demasiado y no sale nada, reserva con
    // solo "pieza + coche" (el filtro anti-bici sigue aplicado igual).
    if (consultaReserva && !resultados.some((r) => r.ofertas.length))
      resultados = await Promise.all(fuentesAmbito.map((f) => fuentePublica(f, consultaReserva, refNorm, baseGenerica)));
    // En búsqueda genérica el título debe llevar la pieza buscada: si no,
    // la palabra "coche" mete ambientadores y demás ruido de comparador.
    const raices = refLimpia ? [] : sinAcentos(baseGenerica).split(/[^a-z0-9]+/)
      .filter((w) => w.length > 3 && w !== "coche").map((w) => w.replace(/s$/, "").slice(0, 7));
    const relevante = (o) => !raices.length || raices.some((r) => sinAcentos(o.titulo).includes(r));
    const todas = resultados.flatMap((r) => r.ofertas).filter(esDeCoche).filter(relevante);
    // Exactas primero, ordenadas por precio total; equivalentes después.
    // España primero, Europa después; exacta antes que equivalente.
    const ordenPais = (o) => (o.pais === "ES" ? 0 : 1);
    const ofertas = [...todas]
      .sort((a, b) => (b.exacta - a.exacta) || (ordenPais(a) - ordenPais(b)) || (a.total - b.total) || a.precio - b.precio)
      .slice(0, 14);
    const exactas = ofertas.filter((o) => o.exacta);
    const base = exactas.length ? exactas : ofertas;
    const resumen = base.length ? {
      mejor: Math.min(...base.map((o) => o.total)),
      rango_desde: Math.min(...base.map((o) => o.precio)),
      // Rango entre precios "desde" de cada comparador (el highPrice trae outliers).
      rango_hasta: Math.max(...base.map((o) => o.precio)),
      tiendas: base.reduce((s, o) => s + (o.tiendas || 1), 0),
      fuentes_ok: resultados.filter((r) => r.estado === "ok").length,
      exactas: exactas.length,
      mejor_sin_envio_publicado: base.some((o) => o.total === Math.min(...base.map((x) => x.total)) && o.envio == null),
      mejor_es: base.some((o) => o.pais === "ES") ? Math.min(...base.filter((o) => o.pais === "ES").map((o) => o.total)) : null,
      mejor_europa: base.some((o) => o.pais !== "ES") ? Math.min(...base.filter((o) => o.pais !== "ES").map((o) => o.total)) : null,
    } : null;
    // Si no hay exacta, sugerencias reales que devolvió la fuente.
    const sugerencias = exactas.length ? [] : [...new Map(
      ofertas.map((o) => [norm(o.titulo), { titulo: o.titulo, precio: o.precio, fuente: o.fuente, url: o.url }])
    ).values()].slice(0, 5);
    const body = {
      consulta, referencia: refLimpia || ref, ambito, ofertas, resumen, sugerencias,
      fuentes: resultados.map((r) => ({ fuente: r.fuente, estado: r.estado, n: r.ofertas.length })),
      consultada_at: new Date().toISOString(),
      caduca_at: new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString(),
      aviso: "Precio público de comparador/tienda, no precio oficial de distribuidor. Tu distribuidor puede darte otro. Envío y plazo solo si la tienda los publica. Fuera de España el envío puede variar.",
    };
    if (ofertas.length) cache.set(clave, { cuando: ahora, body });
    return res.status(200).json(body);
  } catch (e) {
    return res.status(502).json({ error: "No se pudieron buscar precios públicos ahora. Pide precio a tu distribuidor." });
  }
}
