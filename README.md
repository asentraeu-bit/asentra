# Asentra

Software interno para talleres mecánicos, en https://asentra.vercel.app

## Qué funciona (probado en producción 2026-12-15)
- Panel del taller con PIN (sesión de 12 h en Supabase). PIN inicial de prueba: cambiarlo en Ajustes nada más entrar.
- Hoy: coches en taller, bloqueados, por cobrar, citas del día.
- Recepción en 60 segundos: matrícula, cliente, teléfono, km, combustible, cita/elevador, fotos de daños desde el móvil, firma en pantalla, presupuesto con IVA 21%.
- Link mágico único por coche (`?t=TOKEN`): el cliente ve solo su presupuesto, fotos y su parte, y aprueba sin login. La aprobación queda con fecha e historial.
- Semáforo y bloqueos reales: sin aprobación/autorización o con pieza pendiente no se factura ni se cobra salvo motivo escrito registrado.
- Piezas: proveedor, coste, fecha prometida, alerta de retraso, marcar recibida.
- Factura simple numerada, cobro partido aseguradora/franquicia/cliente con control de que cuadre (800+168=968; 726+242), pagos parciales con límite al total.
- Historial completo: quién, cuándo, qué y por qué.
- Agenda por elevador, fichaje entrada/salida, módulos que se encienden/apagan, rentabilidad (base − coste piezas).
- Seguridad: tablas cerradas a acceso directo anónimo; todo pasa por funciones RPC. El cliente solo accede por su token; el panel solo con sesión PIN.

## Límites honestos
- Un solo taller todavía (usuarios por empleado sí; multi-taller aislado no).
- Fotos guardadas comprimidas en la orden, no en almacenamiento de archivos.
- Factura simple interna, sin Verifactu ni contabilidad.
- Sin TPV ni WhatsApp automático: el link se envía con el botón de WhatsApp.

## Despliegue
Vercel proyecto `asentra`, `index.html` estático sin build. Base de datos Supabase: ver `supabase.sql`.
GitHub: `asentraeu-bit/asentra` (rama `main`), sincronizado por snapshot desde esta carpeta.

## Auditoría fase 2 (2026-12-15)
- Servidor valida totales (base+IVA), reparto y pagos por parte, cobrado solo si está todo cobrado, factura única, aprobación idempotente y rechazo del cliente, PIN con bloqueo tras 5 intentos, fichaje sin doble entrada.
- Pantalla: buscar coches, solapes de agenda, horas en rentabilidad, módulos que de verdad apagan, WhatsApp sin teléfono avisado, validaciones de recepción.

## Fase 3 (2026-12-15, recomendaciones Gemini «4 Neon»)
- Aritmética exacta en céntimos enteros en cliente; servidor ya validaba en numeric exacto.
- Cronómetro de recepción 60 s visible y segundos guardados en la orden.
- Excepción gerencial: saltar un bloqueo exige motivo escrito de mínimo 10 caracteres, sellado en historial.
- Factura imprimible (ventana de impresión con líneas, IVA y reparto).
- Rentabilidad con horas fichadas hoy en vivo junto a las horas manuales del coche.
- Sin retroceso a localStorage: la fuente principal sigue siendo Supabase.

## Fase 4 (2026-12-20): bandeja de siguiente acción + dependencias por tarea
- Hoy es una bandeja ordenada por urgencia: cada coche dice siguiente acción, responsable (cliente/proveedor/mecánico/recepción), desde cuándo espera, fecha prometida y un botón útil (recordatorio WhatsApp, empezar tarea, abrir para cobrar/entregar).
- Cada línea del presupuesto es una tarea con aprobación propia: el aceite aprobado avanza aunque los frenos esperen aprobación; al aprobar los frenos se desbloquea solo esa tarea. El cliente puede aprobar una tarea o todo desde el link mágico (`cliente_aprobar_tarea`); el taller puede registrar la aprobación en persona.
- Piezas ligadas a una tarea bloquean solo esa tarea; pieza general (y las antiguas sin ligar) bloquea todo, como antes.
- Fichaje por tarea: solo se ficha la tarea desbloqueada; la bloqueada sigue pidiendo excepción escrita del encargado. Facturar/cobrar sigue frenado si queda alguna tarea bloqueada.
- Sin tablas nuevas: `aprobada`/`estado_tarea` viven en `ordenes.lineas` (JSON) y `tarea` en `ordenes.piezas`.

## Fase 5 (2026-12-20): talleres grandes, primera fase
- WhatsApp manual mejorado, sin API de pago: mensaje ya escrito por tarea pendiente (concepto, precio sin IVA, total con IVA y link mágico directo a esa tarea con `&tarea=N`); la vista del cliente destaca esa tarea. También mensajes de coche listo y recordatorio de pago. El taller pulsa enviar en WhatsApp; nada se envía solo.
- Recepción rápida: plantillas editables (aceite/filtros, frenos, pre-ITV, diagnóstico, neumáticos, aire acondicionado) y campo VIN/bastidor guardado en `datos.vin` y buscable.
- Escaneo matrícula/VIN con la cámara del navegador (`BarcodeDetector`/`TextDetector` cuando el móvil lo soporta), sin API de pago. Sustituido el mismo día por la fase 6 (abajo), porque en el móvil del dueño salía «este móvil no soporta».
- Sin cobertura básico: `sw.js` guarda la pantalla, la app guarda copia local de config/coches y encola cambios de órdenes en el móvil para enviarlos al volver la red (botón de envío en Hoy/Ajustes). Fichaje y login siguen necesitando red; si dos móviles editan el mismo coche sin red, manda el último envío.
- Exportar gestor: CSV en Ajustes (facturas o todos los coches) y CSV por factura en la ficha, con fecha, factura, cliente, teléfono, matrícula, VIN, base, IVA, total, reparto, pagado y pendiente. Factura imprimible/PDF como antes. Sin Verifactu ni contabilidad.
- Fase 2 pendiente: WhatsApp Business oficial automático, usuarios por empleado/multi-taller real, integraciones proveedor/pago y recordatorios ITV/mantenimiento.

## Fase 6 (2026-12-20): OCR matrícula/VIN en cualquier móvil, sin API de pago
- Dos botones en recepción: «Foto matrícula» y «Foto VIN / bastidor». Cámara en la web con marco guía y botón «Hacer foto y leer»; si el navegador no deja abrir la cámara, se abre la cámara del móvil para hacer la foto. Ya no sale «este móvil no soporta».
- Lectura local con Tesseract.js en el propio móvil: la foto no se sube a ningún servicio. Solo la primera vez se descarga el lector OCR (librería + idioma, unos MB, gratis) y queda en la caché del navegador; el primer escaneo necesita conexión.
- Se prueban varias versiones de la foto (original, blanco y negro, recorte central) y se corrigen confusiones típicas del OCR según la posición (O/0, I/1, B/8, S/5…). Matrícula española 4 dígitos + 3 letras y VIN de 17 caracteres; si el VIN sale a medias se rellena lo leído para completarlo a mano. Todo queda editable y se muestra el texto leído para revisar.
- Si el móvil tiene lector nativo (`BarcodeDetector`/`TextDetector`), además lee en vivo sin hacer foto.
- En la ficha, sección Piezas: matrícula y VIN visibles con botón «Copiar matrícula y VIN» para pegarlos al pedir piezas al proveedor.
- Probado con imágenes sintéticas (matrícula con fondo y giro leve, pegatina VIN con otros datos) y casos de texto con errores OCR. Sin probar aún con la cámara real del móvil del dueño: foto de cerca, recta y sin brillo; VIN troquelado o con suciedad puede fallar y tocará corregirlo a mano.

## Fase 7 (2026-12-20): OCR que no inventa matrícula ni VIN
- El dueño probó la fase 6 y la cámara leía mal números y letras, inventando: para un taller eso es un dolor de cabeza. Regla nueva: precisión antes que rellenar.
- Sin correcciones silenciosas: fuera O->0, I->1, B->8 y demás; no se trunca un VIN largo a 17, no se completa uno corto y no se rellena parcial. Solo vale el candidato exacto: matrícula moderna 4 dígitos + 3 consonantes (sin vocales ni Q) y VIN de 17 caracteres sin I/O/Q. Placa antigua: se detecta y se escribe a mano.
- Tesseract local sin diccionarios (`load_system_dawg`/`load_freq_dawg`/`load_unambig_dawg`/`load_number_dawg`/`load_punc_dawg` a 0 al crear el worker, que es cuando surte efecto), modos separados matrícula/VIN con lista blanca exacta de cada uno y una sola línea en el recorte.
- Recorte del marco guía (lo que el taller metió en el marco) y foto completa, cada uno con dos preprocesados (blanco y negro duro y grises con contraste): 4 pasadas y consenso. No se queda con la primera lectura.
- Nada se pone en el campo solo: se enseña la lectura en grande, cuántas pasadas coincidieron, los caracteres en duda resaltados si otra pasada leyó distinto, y botones «Es correcto, ponerlo» / usar la otra lectura / repetir foto / escribir a mano. Si no encaja exacto, dice qué salió y no rellena.
- VIN automático solo de su foto o de su código de barras (pegatina puerta/parabrisas, también con confirmación). Nunca se deduce desde la matrícula. Fuera el lector de texto en vivo, que rellenaba solo.
- Al crear el coche, una matrícula que no sea moderna pide confirmación explícita (placa antigua escrita a mano) o se corrige.
- Probado: sintaxis completa, 25 casos de texto/errores (exactos, O/vocal/8/Q rechazados, no truncar ni completar, antigua a mano, consenso y dudas) e imágenes sintéticas con Tesseract real y los mismos parámetros (placa «4821 KLM» exacta en 2 pasadas; pegatina VIN leída exacta en la pasada de bloque y marcada duda a confirmar). Sin probar aún con la cámara real del dueño.

## Fase 7 (2026-12-20): OCR solo dentro del marco, sin leer el fondo
- Causa del fallo «da muchas letras»: el vídeo se mostraba recortado (object-fit: cover) pero el recorte OCR se calculaba sobre la foto completa, y dos pasadas leían la foto entera, inventando matrículas válidas desde carteles/teléfonos del fondo. La foto de la cámara del móvil se recortaba el centro a ciegas y sin orientación EXIF.
- Ahora el marco guía se mide en pantalla sobre la imagen real y solo se lee ese recorte (matrícula aspect 4.8, VIN 8.5), con banda central para el VIN, Otsu/contraste, margen blanco, giro ±3° y parada si 3 pasadas coinciden. Foto del móvil: alinear arrastrando + zoom antes de leer, con orientación EXIF.
- Se busca el patrón exacto dentro del recorte sin corregir caracteres; se enseña la foto recortada para confirmar, sin volcado de texto del fondo.
- Probado con 6 fotos sintéticas realistas (recta, brillo, ángulo 3°, vertical, lejos, pegatina VIN): antes empate con matrícula inventada del fondo y VIN sin leer; ahora 5-7 votos correctos salvo ángulo (1 voto, en duda). Sin probar aún con la cámara real del dueño.

## Fase 8 (2026-12-20): escaneo en vivo rojo / amarillo / verde
- Botones «Escanear matrícula» y «Escanear VIN / bastidor»: al abrir la cámara empieza a leer solo, sin tocar nada. Solo se lee lo de dentro del marco guía, frame a frame, con OCR local en el móvil (sin API de pago, la imagen no sale del teléfono) rotando tres preprocesados.
- Marco y aviso con semáforo: rojo = aún no hay lectura exacta (o se ve borroso, con aviso de acercarse/limpiar lente/buscar luz); amarillo = casi, hay candidato exacto o algo casi exacto pero sin consenso, mantén quieto; verde = el mismo valor exacto leído en 3 frames de la ventana reciente, ganando al rival por 2 o más y leído también en el frame actual. Solo entonces vibra y se pone solo en la casilla.
- Sin inventar: matrícula española moderna 4 dígitos + 3 consonantes y VIN de 17 sin I/O/Q, sin corregir caracteres ni completar parciales. Una lectura suelta o vieja nunca autorrellena; si se deja de ver, vuelve a rojo. El código de barras del VIN, si el móvil lo trae, cuenta como frame exacto y necesita el mismo verde.
- Respaldo manual intacto: «Hacer foto y leer» (confirmación mirando el recorte), cámara del móvil con alineado y escribir a mano.
- Probado: sintaxis completa, 18 casos de lógica de estados/candidatos/nitidez y simulación de secuencias en vivo (rojo → amarillo → verde en matrícula y VIN; lectura inventada una sola vez nunca llega a verde y vuelve a rojo; rival cercano bloquea el verde). Nitidez calibrada con imágenes sintéticas (nítida 0,25-1,08; borrosa 0,004; umbral de aviso 0,05). Sin probar aún con la cámara real del dueño.

## Fase 9 (2026-12-20): escaneo rápido y foto de anuncio
- Causa de «tarda y lo pone mal» probando con foto tipo Wallapop: cada frame se leía a 1100px (matrícula) / 1500px (VIN) y el verde exigía 3 frames iguales; además, con brillo el mismo preprocesado repite el mismo carácter mal leído, así que 3 repeticiones podían dar verde a una matrícula equivocada. Apuntar la cámara a una pantalla añade brillo y moiré.
- Medido con Tesseract real e imágenes tipo anuncio (placa pequeña, ángulo, brillo, pantalla, lejos): matrícula a 480-560px con contraste lee igual o mejor que a 1100px y unas 3 veces más rápido en servidor (92→32 ms/pasada de media en 12 casos, 9→10 aciertos); VIN a 900-950px mejor que a 1500px. Ahora en vivo matrícula 520px y VIN 950px; foto 560/1000px.
- Verde con 2 lecturas exactas iguales de preprocesados DISTINTOS (contraste + blanco/negro, o código de barras), sin rival y en el frame actual. En amarillo, botón «✓ Es «…», ponerla» de un toque si el taller lo ve bien. Frames borrosísimos no gastan OCR (nitidez <0,004) y el lector se precarga en segundo plano al abrir recepción.
- Botón «Foto de galería / anuncio»: elige la captura/foto guardada (sin apuntar a la pantalla), localiza la placa sola en la foto entera (rectángulo blanco apaisado con caracteres) y lee solo ese recorte; si no la localiza, alinear a mano como antes. Probado: placa localizada en 10/10 fotos tipo anuncio y lectura exacta en 9/10 (la de brillo fuerte quedó sin leer, no mal leída).
- Sin inventar igual que antes: exacto o nada, sin corregir caracteres. Sin probar aún con la cámara real del dueño; los tiempos en su móvil serán mayores que en servidor, pero la reducción de tamaño y de frames es la misma proporción.

## Fase 2026-12-20: pantalla mecánico + recordatorios ITV/aceite
- 🔧 Mecánico: sin precios ni menús (barra oculta), matrícula/tarea en grande y botones enormes Empezar/Pausa/Terminado/Falta pieza. Respeta dependencias: tarea bloqueada por aprobación o pieza no se puede empezar ni terminar; Falta pieza crea la pieza ligada a esa tarea y bloquea solo esa.
- 🔔 Avisos: recordatorios ITV (fecha) y aceite (fecha y/o km, con km actuales) guardados en `datos.recordatorios` de cada coche, lista de próximos (vencidos, <30 días o <1.000 km) con WhatsApp manual listo y marcar enviado. En la ficha: botones ITV +1 año y Aceite +1 año/+15.000 km editables antes de guardar.

## Fase 2026-12-20: zona de piezas clara
- Nueva pestaña 🔩 Piezas con todas las piezas de todos los coches, retrasadas primero y filtros: por pedir, pedidas/en camino, retrasadas, recibidas y rotas guardadas. Buscador por matrícula, VIN, referencia, pieza, zona, proveedor o ubicación (sin acentos ni guiones).
- Cada tarjeta dice claro: qué pedir y para qué tarea, zona/lado del coche, referencia, proveedor, dónde está guardada, fecha prometida, fecha de llegada y coste. Si falta referencia, proveedor, fecha o ubicación, se marca en rojo.
- Estados simples con botones: ⏳ Por pedir → 📨 Pedida → 🚚 En camino → ✅ Ha llegado → 🔧 Instalada. Al marcar llegada se guarda la fecha de hoy y se pregunta dónde queda guardada; eso desbloquea solo su tarea y avisa cuál.
- Pieza rota identificada aparte: foto, zona/lado, referencia y dónde está (caja del cliente, estantería…), con estados guardada/entregada/tirada. La rota nunca bloquea la reparación.
- En la ficha del coche: añadir/editar pieza con foto comprimida de la pieza o su etiqueta, zona, lado, referencia, proveedor, coste, fecha prometida, fecha de llegada, ubicación en el taller y tarea que bloquea. Sin tablas nuevas: todo vive en `ordenes.piezas` (JSON) y la foto comprimida dentro de la pieza, como las fotos de recepción.
- Hoy y la pantalla mecánico enseñan la pieza que falta con referencia, estado, fecha prometida, proveedor y ubicación; la siguiente acción dice pedir o traer/recibir, con aviso de retraso o llegada hoy.
- Probado: sintaxis completa, 46 casos de lógica (estados que bloquean, rota que no bloquea, retraso/hoy, búsqueda, zona sugerida, orden y dependencias aceite/frenos) y 30 casos de pantalla simulada (Hoy, lista/filtros/búsqueda, llegada con ubicación y desbloqueo de frenos, alta de rota y edición). Sin probar aún con el PIN ni la cámara real del dueño.

## Fase 2026-12-20: usuarios por empleado
- El PIN actual del taller sigue siendo el PIN del jefe; las sesiones antiguas entran como jefe sin perder datos.
- En 👥 Equipo el jefe crea empleados con PIN personal único: 👑 jefe, 🛎️ recepción o 🔧 mecánico. Puede cambiar nombre/rol/PIN y desactivar (desactivar mata sus sesiones).
- Permisos en servidor (no solo botones): jefe ve y puede todo; recepción crea coches, asigna tareas, factura y cobra, pero no ve Equipo/Ajustes/rentabilidad ni exporta CSV; mecánico solo recibe coches con tareas asignadas a él, sin token de cliente, teléfono, precios, pagos ni factura, y solo actúa con `panel_mecanico_tarea` (empezar/pausa/terminar/falta pieza) validando asignación, aprobación y piezas en servidor.
- Asignación por tarea: en recepción se elige mecánico para todas las líneas y en la ficha se puede cambiar tarea a tarea (`lineas[i].asignado_id/nombre`, nombre puesto por servidor). Pantalla mecánico y fichaje muestran solo sus tareas; el fichaje usa el nombre de su sesión.
- Caché y cola sin cobertura separadas por usuario en el mismo móvil. El mecánico necesita cobertura para actuar (no encola órdenes saneadas).
- Límites: sigue un solo taller (sin multi-taller aislado), PIN de 4-8 dígitos con bloqueo tras 5 intentos para todo el taller, sesión de 12 h en el navegador. No es seguridad bancaria: PIN cortos y móvil compartido exigen cerrar sesión.

## Fase 2026-12-20: diseño profesional y cambio rápido de usuario
- Rediseño limpio estilo Apple, móvil primero: cabecera con identidad del usuario, tarjetas con más aire y jerarquía, navegación inferior flotante, botones/inputs con foco claro, estados vacíos legibles y titulares sin ruido visual. Sin cambiar el flujo ni las reglas de tareas.
- Cambio rápido de usuario desde la cabecera y desde la pantalla mecánico: hoja inferior con ventajas y límites de jefe, recepción y mecánico; se pone el PIN de la otra persona y solo se sustituye la sesión si el PIN es correcto. Si falla, se mantiene la sesión actual y se explica el error.
- Ventajas claras por rol en entrada, cambio de usuario y Equipo. El mecánico sigue sin ver precios, teléfonos, link del cliente, Equipo, Ajustes ni rentabilidad; los permisos continúan validados en servidor y `panel_listar` sanea sus datos.
- Probado en simulación: sintaxis, navegación por rol, aceite aprobado avanzando con frenos bloqueados, frenos desbloqueados al aprobar, total 410,00 €, cambio a mecánico con PIN correcto y conservación de sesión con PIN incorrecto. Caché `asentra-v10`.

## Fase 2026-12-20: Autoref en servidor
- Botón «Buscar datos del coche» en recepción. La clave Autoref vive solo como variable sensible de Vercel y la llamada pasa por `api/vehiculo.js`, con sesión del taller y sin mecánicos.
- Caché en Supabase (`vehiculos_cache`) por matrícula/VIN y tope conservador de 45 consultas/mes en Asentra (prueba Autoref: 50/mes; después 29,99 €/mes por 5.000 según docs).
- Límite honesto: la API pública de Autoref documenta VIN -> marca/modelo/motor, no matrícula -> VIN. Si la matrícula ya estuvo en Asentra, rellena el VIN guardado; si no, hay que escanear el VIN una vez y queda recordado para esa matrícula. Fallback manual siempre.
- Cierre para el mecánico: `panel_listar` le pasa también `datos.vehiculo` (sin token, teléfono, precios, pagos, factura, firma ni cobro) y su pantalla muestra bajo la matrícula, en grande, marca/modelo, motor, año, VIN, km y combustible/nivel guardados; si no hay datos Autoref no se inventa nada. Caché `asentra-v12`.


## Fase 2026-12-20: rentabilidad clara por coche (solo jefe)
- Nueva pestaña 💶 Dinero, visible solo para el jefe si el módulo Rentabilidad está encendido; recepción y mecánico no la ven y la ficha sigue ocultando rentabilidad fuera del jefe.
- Por coche: cobrado con/sin IVA, pendiente, coste de piezas, horas de mecánico × coste/hora y beneficio estimado sin IVA (cobrado sin IVA − piezas − horas), además del beneficio si cobra todo.
- Resumen: cobrado, por cobrar, beneficio calculable, beneficio si cobra todo, coches que pierden dinero y coches sin calcular. Los que pierden salen primero en rojo.
- Sin inventar costes: si una pieza nueva no tiene coste o faltan horas/coste por hora, el coche queda «No calculable» y dice qué falta; no entra en el beneficio total. La pieza rota identificada no cuenta como coste de reparación.
- Antes de alquiler, luz y gastos generales: es beneficio estimado del coche, no beneficio neto del taller. Caché `asentra-v13`.

## Corrección 2026-12-20: crear coche y navegación móvil
- `panel_guardar_orden`: renombrados variable y alias de líneas/pagos; fuera el error `column reference "l" is ambiguous` al crear coche y generar link.
- Navegación móvil en una fila deslizable, sin tapar el formulario; cabecera de usuario compacta. Caché `asentra-v16`.
- Autoref no da km reales: se escriben del cuadro. Si la API trae variante, versión, carrocería, caja o tracción, se guardan y se muestran en recepción, ficha y mecánico.
- Probado en Supabase con rollback: coche completo 3456HGD, 2 tareas, total 410,00 € y vista cliente por token correcta, sin dejar datos de prueba.

## Fases 2026-12-20: estructura y flujo comercial
- Módulos en orden único: Hoy, Recepción, Coches, Mecánico, Piezas, Avisos, Agenda, Fichaje, Dinero, Equipo y Ajustes. Permisos recortan sin reordenar; mecánico solo Mis tareas/Fichaje y recepción no ve Dinero/Equipo/Ajustes. Registro `MODULOS_ASENTRA` y reglas puras `FASES` probables.
- Cliente en persona sin WhatsApp: en la ficha marca tareas, firma en pantalla del taller y quedan aprobadas por tarea con firma, fecha, conceptos e historial. Sin firma o sin tarea marcada no aprueba.
- Factura por correo preparada: correo del cliente en recepción/ficha, texto con factura, líneas, IVA, total y link mágico; se abre en la app de correo del taller y el taller pulsa enviar. Opt-in ITV/aceite en ficha y link cliente (`cliente_recordatorios`), descuento configurable en Ajustes (0-50%, defecto 10%). Avisos no deja contactar sin permiso.
- Piezas comparador manual: precios reales guardados por proveedor con envío, plazo y enlace http/https; ordena por total pieza+envío, marca la más barata guardada y al elegirla pone proveedor/coste/fecha prometida. Abrir compra es manual; Asentra no inventa precios ni compra. Mecánico no recibe ofertas/proveedor/coste desde servidor.
- Llamada coche listo Plan Plus preparada: guion, permiso del cliente por coche, activación y proveedor en Ajustes, estado `preparada_para_proveedor` e historial. No hay llamada real hasta conectar proveedor; sin Plus/proveedor/permiso/teléfono/coche listo no se prepara.
- Sin tablas nuevas: datos en `ordenes.datos`, ofertas en `ordenes.piezas[].ofertas`, comercial en `taller_config.modulos.comercial`. Caché `asentra-v17`.

## Ficha coche asistente por pasos 2026-12-20
- Fuera la barra duplicada (pastillas + 5 botones) y el bajar sin fin: cabecera matrícula/cliente/total, progreso único 1-5 (Hecho, Avisado, Cobrar, Factura, Cerrar) y UNA acción principal grande según el paso actual, con ayuda corta.
- El resto de pasos vive en «Otras acciones» plegado; cada botón existe una sola vez y mantiene su función (WhatsApp al avisar, efectivo/tarjeta/Bizum al cobrar, factura+correo, cerrar con CSV fiscal).
- Detalles plegables con resumen: Cliente y avisos, Estado manual, Tareas y presupuesto, Piezas, Dinero y factura, Recordatorios e historial. Nada se pierde; editar una pieza abre su plegable.
- En la ficha la cabecera de la app se compacta (sin subtítulo ni chip de usuario) y la navegación sigue en una fila deslizable sin tapar el contenido. Caché `asentra-v19`.

## Seguros Plus 2026-12-21
- En la ficha, justo bajo el asistente por pasos, tarjeta compacta Seguros Plus (módulo `seguros`): aseguradora, nº de parte, estado (sin enviar/enviado/autorizado/rechazado), fotos del golpe, importe del seguro, franquicia y firma del cliente en pantalla.
- Semáforo: rojo «NO REPARAR» hasta que la aseguradora autoriza; bloquea tareas en pantalla, bandeja Hoy y servidor (`panel_mecanico_tarea`). Verde al autorizar.
- Reparto exacto en céntimos seguro + franquicia + cliente = total (968 = 726 + 242); servidor valida estado y que el reparto cuadre con `datos.cobro`.
- Cobros separados: cobrar al seguro (solo autorizado) y cobrar al cliente (franquicia/parte), cada uno con su falta; botón factura reutiliza el flujo de factura/correo. Factura impresa y link cliente enseñan aseguradora/parte y quién paga qué, sin firma interna.
- Sin tablas nuevas: `ordenes.datos.seguro`. Caché `asentra-v20`.

## Pulido premium 2026-12-21: seguro discreto y firma profesional
- Seguros Plus ya no ocupa la ficha si no se usa: fila discreta plegada «Solo si es un golpe con seguro · Activar». Solo se abre al tocarla o si el coche ya va por seguro (entonces abierto con su semáforo rojo/verde).
- Firma a pantalla completa limpia en recepción, cliente en persona y seguro: el cliente solo ve resumen mínimo (matrícula, cliente, total y qué acepta), zona grande de firma, Borrar/Cancelar/Aceptar. No ve el programa ni la navegación; al aceptar vuelve a la pantalla del taller con la firma guardada y vista previa.
- Aceptar sin firmar avisa y no guarda nada. Trazo nítido según pantalla. Caché `asentra-v21`.

## Fase 2026-12-21: hojas Factura/Avisar, QR y audio al cliente
- Paso Avisado abre hoja inferior premium: WhatsApp, llamada normal, «ya está avisado» en persona, QR de su enlace o grabar audio. Paso Factura abre hoja: WhatsApp, correo, QR en persona, audio o copiar enlace. Nada se envía solo; el taller pulsa enviar en WhatsApp/correo.
- QR generado en el propio móvil (librería qrcode-generator cargada solo al abrir el QR, con SRI); el link mágico no se manda a ningún servicio de QR.
- Audio corto del taller (grabar máx. 60 s con MediaRecorder o subir archivo, ~900 KB máx.) guardado en `datos.audio_cliente`; el cliente lo escucha en su link mágico («🎧 Audio de tu taller») y los WhatsApp de coche listo/factura lo anuncian. `cliente_ver` solo expone el audio si es `data:audio/...;base64` y no pasa el tamaño; el mecánico sigue sin recibirlo.
- Caché `asentra-v22`.

## Fase 2026-12-21: InfoCoche Datos Técnicos solo en pruebas
- Integración servidor contra el entorno `pre-api` de InfoCoche, con la clave solo como variable sensible de Vercel. Solo acepta matrículas falsas `0010BBB`-`0019BBB`; rellena el VIN de ejemplo y marca/modelo/combustible/año cuando la respuesta es correcta.
- Una matrícula real nunca se manda a InfoCoche en este modo ni gasta consulta: la pantalla lo dice y pide escanear el VIN. Autoref sigue haciendo VIN -> marca/modelo/motor para coches reales.
- Caché de servidor de 24 h por matrícula de prueba y límite de 30 llamadas/hora por instancia; además InfoCoche repite la misma matrícula en 24 h sin descontar. Los ejemplos de error y bastidor corto se explican sin inventar un VIN válido.
- Sin producción, sin pago y sin datos de facturación/DNI. Pasar a consultas reales exige decisión aparte del dueño. Caché `asentra-v23`.

## Corrección 2026-12-21: Avisado por QR
- Bug: desde el paso Avisado, abrir el QR solo enseñaba el código y no marcaba el paso como hecho; la ficha podía seguir en el paso 2 aunque Cobrar ya estuviera verde.
- Ahora el QR abierto desde Avisar lleva botón grande «✅ Ya lo ha escaneado»: al pulsarlo guarda `avisado_at`/`avisado_por="QR"`, historial «Cliente avisado · QR», cierra la hoja y la ficha avanza. Abrir el QR sin pulsar el botón no marca nada.
- El QR de factura y el QR del link en la ficha no marcan avisado. Caché `asentra-v24`.

## Corrección 2026-12-21: error de matrícula claro
- Bug: al buscar datos con una matrícula acabada en I, Asentra solo decía «Pon una matrícula española moderna válida», sin decir qué letra fallaba.
- Ahora el error nombra el carácter exacto y dónde está («La I no existe en matrículas modernas. Revisa la última letra: puede ser T o L.»), también vocal/Ñ/Q, dígito entre las letras, letra entre los números y longitud, con formato de ejemplo 1234BCD. Sin corregir ni adivinar la matrícula.
- Mismo mensaje en Datos coche (pantalla y `/api/vehiculo`), lectura de cámara que no encaja y confirmación al crear coche; la placa antigua escrita a mano se sigue pudiendo confirmar. Caché `asentra-v25`.

## Corrección 2026-12-21: factura en el link del cliente
- Bug: al pasarle la factura al cliente por WhatsApp/correo/QR, su enlace seguía enseñando el presupuesto del principio con botones de aprobar.
- Ahora, si hay `factura_numero`, el link muestra FACTURA grande con número, fecha, taller, cliente, matrícula, conceptos, base, IVA, total, pagado y pendiente; sin presupuesto ni botones de aprobar/rechazar. Audio y reparto seguro/franquicia se mantienen si aplican.
- Sin factura, el flujo de presupuesto/aprobación queda igual. `cliente_ver` expone además `factura_at` y `pagado` (suma de pagos). Caché `asentra-v26`.

## v44 (2026-12-24): reseña Google al entregar
- El jefe pone una vez el enlace de reseñas de su ficha de Google en Ajustes (solo enlaces https de Google/g.page; servidor ya exige jefe para guardar ajustes).
- Al cerrar/entregar un coche sale hoja «Coche entregado» con WhatsApp, correo, QR en persona y copiar texto; nada se envía solo, el taller pulsa enviar. Texto corto y honesto, sin pedir estrellas ni incentivos.
- Se marca pedida una sola vez por coche (`datos.resena.pedida_at/via/por` + historial); si ya se pidió, la hoja lo dice y no se vuelve a marcar. Botón «Pedir reseña Google» en Dinero y factura de la ficha. Caché `asentra-v44`.

## v45 (2026-12-24): numeración de facturas sin duplicados entre móviles
- Emitir factura exige cobertura: el número ya no se inventa en el móvil ni queda encolado sin red.
- Camino preferido: RPC atómica `panel_emitir_factura` (SQL idempotente al final de `supabase.sql`: bloqueo asesor + fila bloqueada + máximo+1 en una transacción; si el coche ya tenía factura devuelve la misma).
- Sin esa RPC aplicada, la app usa el mecanismo atómico ya existente en servidor: índice único `ordenes_factura_unica`. Si dos móviles calculan el mismo número, solo uno guarda; el otro recibe el duplicado, recarga, coge el siguiente y reintenta (hasta 6). Si otro móvil ya facturó ese coche, se adopta su número. La cola sin cobertura antigua renumera una vez si su número choca al sincronizar.
- Pendiente de aplicar en Supabase el bloque v45/v46 de `supabase.sql` (sin conector Supabase autorizado en Muse); hasta entonces manda el índice único + reintento. Caché `asentra-v45`.

## v46 (2026-12-24): saltar bloqueos solo con PIN del jefe
- Toda excepción (facturar/cobrar con bloqueo, marcar hecho/listo/entregado con pendientes o sin cobrar, estado manual y fichar tarea bloqueada) abre hoja con motivo escrito (mín. 10) + PIN del jefe. Recepción y mecánico pueden pedirla, pero su PIN no autoriza; sin cobertura no hay excepción.
- El PIN se valida en servidor: RPC `panel_validar_pin_jefe` si el SQL v45/v46 está aplicado; si no, `taller_login` exigiendo rol jefe y descartando la sesión devuelta (no cambia de usuario). Intentos fallidos cuentan como en el login. Historial sella motivo + «Autorizado por jefe: nombre».
- Fichaje: el botón «Excepción: PIN del jefe» sale para todos los roles. Para el mecánico, la RPC `panel_tarea_excepcion_jefe` (SQL v45/v46, revalida el PIN dentro) deja la tarea en curso; sin SQL aplicado avisa de que lo haga jefe/recepción desde su usuario.
- Psicología ética: progreso 1-5 y siguiente acción ya visibles en ficha, micro-victoria «Coche entregado» al cerrar y hoja de reseña como último paso, sin azar ni recompensas variables. Caché `asentra-v46`.


## v47 (2026-12-24): auditoría pasada 2
- Anti-duplicados al crear coche (recepción y PDF): botón deshabilitado «Creando coche…», token/idempotencia estable por formulario (doble toque, reintento y cola sin cobertura reusan el mismo; si ya existe se devuelve ese coche) y aviso de matrícula ya abierta con botón para abrir el existente. SQL v47: índice único de token + índice de matrícula abierta (pendiente aplicar en Supabase, como v45/v46; la app ya protege en cliente).
- Hecho/Listo parcial honesto: marcar Hecho solo completa las tareas que pueden avanzar; si quedan pendientes es «Hecho parcial», no pasa a listo, el paso Hecho no va en verde, Hoy no lo cuenta como listo, el mensaje de coche listo no se ofrece y las tareas pendientes siguen visibles en Mecánico y Fichaje.
- Importar PDF: detecta IVA incluido por números (líneas = total → ÷1,21 con ajuste al céntimo y base deducida si falta), cantidad × unitario = total editable por línea (2 x 45, 2 uds, 1,5 h, columnas) y cada pieza queda enlazada a su línea: bloquea solo esa tarea, no todo el coche.
- Precios: exacta solo si el título o la referencia del producto (sku/mpn/gtin) llevan la referencia buscada; la URL o el texto de la página ya no la hacen exacta. Envío no publicado etiquetado («importe sin envío») y confirmado antes de elegir; equivalente exige confirmación de compatibilidad. Historial con fecha completa y caducidad de 24 h: caducado no se puede elegir sin buscar de nuevo.
- Onboarding 60 s: Hoy vacío guía el primer coche en 5 pasos con progreso, ejemplo que no crea nada o coche real por recepción, saltable y reabrible, sin registro extra ni promesas de VIN desde matrícula o WhatsApp automático.
- Móvil: tocables ≥44 px (botones pequeños, chips, cerrar, volver, enlaces), contraste reforzado (grises/azul/verde/naranja) y hoja PDF con un solo scroll (fondo bloqueado). Caché `asentra-v47`.

## v48 (2026-12-24): auditoría pasada 3 · confianza y uso diario
- Emitir y enviar factura son pasos separados: «1 · Emitir factura» abre confirmación («esto solo emite, no envía nada») y «2 · Enviar» ya no emite en silencio; sin factura emitida, Enviar explica que primero hay que emitir. Textos honestos en ficha, cierre, CSV, impresión y Ajustes: documento interno con datos para el gestor, sin envío a Hacienda ni Verifactu.
- InfoCoche en pruebas: el VIN de ejemplo ya no viaja como `vin` (va como `vin_ejemplo` con `no_guardar`), no se pone en la casilla ni se guarda como real en recepción/PDF, y sale banner de prueba en recepción y en la ficha. Un VIN de ejemplo guardado antes no se enseña ni se usa para pedir piezas ni en el CSV del gestor.
- Aprobación manual solo con evidencia: firma del cliente en pantalla, aprobación del cliente desde su enlace o PIN del jefe con motivo escrito. Fuera el clic «Registrar aprobación» sin evidencia, la casilla de autorización a mano en la ficha (deshabilitada, enseña la evidencia), la autorización en recepción sin firma y la del PDF sin PIN del jefe. Seguro autorizado exige nº de parte o PIN del jefe.
- Plan Plus honesto: activación manual del jefe en Ajustes, con confirmación al encenderlo; Asentra no cobra ni comprueba ningún pago en el servidor (texto en Ajustes, ficha y error de la API).
- Llamada IA anti-duplicado: botón deshabilitado mientras se pide, un solo intento en curso por coche en el móvil y clave de idempotencia estable por intento (el servidor devuelve la llamada ya pedida o 409 si está en vuelo, sin llamar otra vez). Contestada exige duración > 0 y sin buzón/contestador en el resumen, en servidor y en cliente: buzón o duración 0/sin duración = no avisado. Sin llamadas reales en las pruebas.
- Botones QR/audio/enviar factura/reseña de la ficha funcionan también con Seguros Plus apagado (estaban dentro de su bloque). Caché `asentra-v48`.

## v49 (2026-12-24): cliente recurrente, cita desde enlace y cierre del día
- Cliente recurrente en Recepción: buscar por teléfono o matrícula en los últimos 100 coches cargados, agrupado por teléfono/matrícula sin crear ficha nueva. Enseña visitas, coches, historial, facturas (con pendiente), recordatorios y cobrado total; «Usar matrícula y rellenar» pone cliente, teléfono, correo, matrícula, VIN real guardado y datos del coche con un toque (el VIN de ejemplo InfoCoche nunca se rellena). Revisar antes de crear; el anti-duplicado de matrícula abierta sigue mandando.
- Cita desde el enlace existente del cliente (no enlace público abierto): en Agenda el taller elige un coche conocido y copia enlace `?t=…&cita=1`, enseña QR o abre WhatsApp con el texto (él pulsa enviar). El cliente elige día/hora (lun-sáb 8:00-19:30, en punto o y media, hasta 60 días), servicio, matrícula, nombre y teléfono; queda `datos.cita_solicitud` pendiente en Agenda para confirmar (pone cita + elevador libre) o rechazar, sin solapes de dos elevadores y sin enviar nada solo. Al confirmar, Agenda ofrece WhatsApp manual de confirmación.
- Validación de cita en servidor: RPC `cliente_solicitar_cita` + `cliente_ver` con `cita_solicitud` al final de `supabase.sql` (token, teléfono, matrícula, servicio, horario, domingo, margen, 60 días, una pendiente por enlace, anti-spam 10 min y capacidad de dos elevadores contando confirmadas y pendientes). **SQL v49 pendiente de aplicar en Supabase**, como v45-v47: hasta aplicarlo, el cliente ve que el taller aún no lo ha activado y no se guarda ninguna cita falsa; Agenda lo avisa al taller. Cliente recurrente y cierre del día no necesitan SQL nuevo.
- Resumen de cierre del día solo para el jefe en Hoy: entregados hoy, cobrado registrado hoy (pagos con fecha de hoy), reseñas pedidas hoy, pendientes de aprobación/pieza (con retrasos), solicitudes de cita, citas de mañana, barra de progreso real y siguiente acción de mañana con botón. Micro-victoria honesta, sin azar ni recompensas variables.
- Caché `asentra-v49`.

## v49 pasada 5 (2026-12-24): SQL único, conflicto offline, buscador, copia y rendimiento
- Paquete SQL único idempotente v45-v49 en `docs/sql-v45-v49.sql`: orden v45/v46 → v47 → v49 (v48 sin SQL), comprobaciones antes (duplicados token/factura, con freno que aborta la transacción), comprobaciones después (5 funciones + 3 índices) y rollback comentado. No aplicado: sin conector Supabase autorizado; lo pega el jefe en el SQL Editor.
- Conflicto sin cobertura: la cola guarda la versión base (`base_updated_at`) de la que partió cada cambio. Al sincronizar se mira el servidor antes de enviar; si otro móvil guardó después, hoja de elección (fusionar sin pisar cobros/factura/estado más avanzado del servidor, descartar mi cambio, o decidir luego y queda pendiente). Nada se pisa en silencio. Cola antigua sin base: conflicto solo si el servidor trae cobros/factura/estado nuevos.
- Buscador global en Hoy: matrícula, cliente, teléfono, factura, pieza y referencia (también VIN), sin acentos ni guiones; el resultado abre la ficha y el de pieza abre esa pieza. Busca en los coches cargados (últimos 100).
- Copia de seguridad del jefe en Ajustes: JSON y CSV con fecha de los coches cargados, sin enlaces de cliente (token). Importar = solo revisión: cuenta existentes/nuevos/sin matrícula y no borra ni sobrescribe nada; restaurar queda fuera a propósito para que una copia vieja no borre el día.
- Rendimiento medido: `index.html` 426.567 B, gzip 119.520 B (~117 KB); `sw.js` 1.318 B. Fuera la precarga OCR al abrir recepción: Tesseract (unos MB) se descarga solo al pulsar escanear y la librería QR solo al abrir un QR, como ya hacía.
- Probado: sintaxis completa del script y de `sw.js`, 19 casos puros (conflicto detectado/no detectado, cola antigua, fusión de cobros sin duplicar + estado/factura, buscador por los 6 campos, copia sin token y revisión). Caché `asentra-v49b`.

## v57 (2026-12-24): riesgos legales Grok (sin asesoramiento definitivo)
- Fuera la palabra factura en WhatsApp/correo/ficha/cliente: «Resumen del trabajo», con aviso «No es una factura fiscal ni Verifactu» en resumen, impresión y ficha. La factura fiscal sigue en el programa del taller o con su gestor.
- Aviso corto de privacidad en recepción, enlace del cliente y Ajustes: datos (nombre, teléfono, matrícula, fotos, firma, audio), finalidad, enlace personal y derechos contactando con el taller. El taller debe completarlo con su gestor.
- Llamada IA: casilla «el cliente me autorizó al preguntárselo (no lo marco por él)» y guion «soy el asistente automático con IA de [taller]» en app y servidor.
- Borrar coche solo jefe (botón en Otras acciones con doble confirmación; RPC `panel_borrar_orden` exige rol jefe en servidor, SQL v57).
- Caducidad de enlace configurable en Ajustes (días al crear, 0 = sin caducidad, defecto 0): coches antiguos sin fecha no caducan y ya aprobado/resumen emitido/cerrado no se rompe. Ficha: renovar 30 días o quitar caducidad. SQL v57 frena aprobar/rechazar/recordatorios/cita con enlace caducado.
- Aprobación registrada con fecha/hora; textos «no es una firma legal/electrónica certificada».
- SQL: `docs/sql-v57.sql` (también al final de `supabase.sql`), pendiente de pegar en Supabase tras v45-v54; sin aplicar, borrar avisa y la caducidad solo se ve en cliente si `cliente_ver` devuelve la fecha. Caché `asentra-v57`.

## v58 (2026-12-24): auditoría Grok v57 · SQL roto, PIN, aprobación servidor
- SQL: fuera el literal `token=<redacted>` en cliente_aprobar/cliente_aprobar_tarea (v54/v57/combinados) y paréntesis en las dos partes del `union all` de panel_listar. Paquete único para pegar: `docs/sql-v45-v58.sql` (v45-v54 + v57 + v58). Ensayado en Postgres local reconstruido: supabase.sql entero pasa, v58 idempotente (dos veces), login/bloqueo, aprobar línea nueva y coche sin líneas, precio cambiado pierde aprobación, snapshot/historial no se borran, panel_listar responde. **No aplicado en Supabase producción** (sin conector autorizado): lo pega el jefe.
- PIN: rate limit por dispositivo (id aleatorio del móvil) + IP + total. Dispositivo/IP: 5 fallos/10 min bloquean 5 min. Total 30/10 min bloquea intentos erróneos, pero el PIN correcto sigue entrando (un atacante no deja fuera al dueño). El contador persiste porque el login devuelve error en JSON, no excepción (la excepción revertía el contador). PIN nuevo mínimo 6 dígitos al cambiar/crear empleado; el PIN actual no se toca.
- Servidor no se fía del móvil (trigger v58): línea nueva o con concepto/precio cambiado pierde la aprobación y queda requiere_aprobacion, salvo evidencia presencial nueva (firma/PIN jefe) o aprobación del cliente desde su enlace (marca interna de servidor). Snapshot e historial solo append: reescribir/borrar lo anterior se restaura.
- Aprobar desde enlace: línea añadida después, pieza nueva y coche sin líneas aprueban (cliente_aprobar/tarea v58 + aviso_jefe pendiente en datos).
- Métricas piloto: copiar enlace y abrir QR también marcan hora de envío del presupuesto; botón «Me han llamado preguntando ¿está ya?» en la ficha cuenta llamadas y sale en métricas del cierre.
- Aviso aprobación: Hoy refresca 45 s + notificación del móvil si el jefe la permite en Ajustes; correo al jefe opcional (Ajustes) vía /api/aviso-aprobacion solo si el servidor tiene RESEND_API_KEY, si no responde honesto y no envía.
- «En taller» una sola definición (cocheAbierto: no entregado y no cerrado) en Hoy, cierre del día y Mecánico. Entregar con tareas sin hacer o cobro pendiente pide confirmación expresa antes de la excepción PIN jefe.
- Nombre: fuera «Taller Demo» interno (config por defecto vacía, Ajustes enseña «Tu taller», SQL renombra config/coches). Caché `asentra-v58`.

## v59 (2026-12-25): auditoría Grok v58
- `panel_validar_pin_jefe` con límite: 5 fallos/10 min por sesión e IP bloquean 5 min; total 30/10 min. PIN actual sin tocar.
- Trigger v59: una fecha de autorización del móvil ya no aprueba línea nueva o precio cambiado; aprueba el servidor (enlace cliente o `panel_aprobar_presencial` con firma/PIN jefe revalidado). Empareja líneas aprobadas por contenido: borrar la primera no desaprueba la siguiente. Con resumen emitido, marcar tarea hecha (estado/horas/asignado) ya no da error; concepto/precio/aprobación siguen bloqueados.
- Aviso correo: destino solo en servidor (`AVISO_CORREO_JEFE` + `RESEND_API_KEY`), reclamar/confirmar una sola vez en base, ninguna RPC devuelve el correo del jefe. Fuera el correo del jefe de Ajustes.
- Privacidad cliente sin texto interno de gestor.
- SQL: `docs/sql-v59.sql` y paquete `docs/sql-v45-v59.sql`, ensayados en Postgres local reconstruido (supabase.sql entero + paquete dos veces + casos Grok). Pendiente pegarlo en Supabase producción. Caché `asentra-v59`.

## v60 (2026-12-25): auditoría Grok v59
- `panel_aprobar_presencial` y `panel_tarea_excepcion_jefe` devuelven el error de PIN en JSON sin lanzar excepción: lanzar deshacía el contador de fallos y permitía probar PIN de jefe sin bloqueo. La app lee `ok:false`. SQL: `docs/sql-v60.sql` y paquete `docs/sql-v45-v60.sql`, ensayados en Postgres local (paquete dos veces + 300 fallos bloqueados en ambas funciones). Pendiente pegarlo en Supabase producción; PIN actual sin tocar.
- Aprobación presencial sin cobertura bloqueada: no se guarda como aprobada en el móvil (al sincronizar el servidor la devolvía a pendiente). Firma/PIN exigen servidor; sin red, enlace al cliente. Sin SQL aplicado tampoco se guarda local como aprobada.
- Aviso correo: `aviso_aprobacion_reclamar/confirmar` solo `service_role` (revocado a anon/authenticated/public); `/api/aviso-aprobacion` usa `SUPABASE_SERVICE_ROLE_KEY` y sin ella responde 501 honesto. Quien tenga el enlace del cliente ya no puede reclamar/confirmar para impedir el aviso. Caché `asentra-v60`.

## v61 (2026-12-25): auditoría Grok v60
- El empleado ya no elige ni cambia su PIN: `empleado_cambiar_mi_pin` se elimina en SQL (era un oráculo sin límite para sacar el PIN general probando PIN desde recepción/mecánico). El PIN lo asigna solo quien entra con el PIN general, en Equipo. La app ya no enseña «Cambiar mi PIN» ni llama a esa función.
- Otra puerta del mismo tipo cerrada: `empleado_guardar`/`empleados_listar` exigían rol jefe, y un empleado con rol jefe podía probar PIN al asignarlos y notar la colisión con el general. Ahora Equipo exige el PIN general (`es_pin_jefe`) en servidor y en la app; colisiones con mensaje genérico sin decir con quién choca; alta inicial `taller_crear_pin` de 6-8 dígitos.
- Auditoría de oráculos PIN: login y validación de PIN jefe con límite v58-v60, cambiar PIN general solo con PIN general, tablas/ayudantes internos sin acceso anon. SQL: `docs/sql-v61.sql` y paquete `docs/sql-v45-v61.sql`, ensayados en Postgres local (paquete dos veces + 300 intentos por la puerta antigua y por empleado-jefe sin revelar nada). Pendiente pegarlo en Supabase producción; PIN actual sin tocar. Caché `asentra-v61`.

## v64 (2026-12-25): auditoría Mister.M, fallos 1-5
- Agenda: el WhatsApp de cita confirmada ya no mete la URL en un `onclick` entre comillas (un apóstrofo en nombre/servicio lo rompía y abría XSS); botón con `data-id` y handler que construye la URL al pulsar.
- Recepción: las líneas del presupuesto (concepto y precio, sin id) se capturan y restauran al repintar tras refrescar; ya no se pierde lo escrito ni los totales.
- Piezas: el resultado queda atado al coche con el que se buscó; cambiar de coche limpia el resultado y guardar tras cambiar avisa sin guardar en otro coche. Si el coche tiene varias piezas pendientes, hoja para elegir en qué pieza se guarda (no la primera en silencio).
- Ficha sin cobertura (coche `offline-` o sin token): WhatsApp, enlace del cliente, QR, audio y envío de resumen ocultos con aviso, porque el enlace aún no existe en servidor; acción principal y Avisado/Resumen explican que aparece al volver la red.
- Coches: el buscador conserva el filtro entre repintados (`busquedaCoches`) y la lista nace ya filtrada.
- Caché `asentra-v64`.

## v65 (2026-12-25): parche final Mister.M sobre v64
- Seguridad: fotos/firmas/audio solo con `srcSeguro` (data:image/audio/video, blob o https sin comillas ni <>); token del enlace del cliente filtrado a [A-Za-z0-9_-]; CSV con freno anti-fórmula (= + - @); valores de cobro/horas/correo escapados; fecha inválida no se pinta cruda.
- Sesión: al cerrar sesión se borra la caché local de coches; si la cola offline no cabe, se libera la caché de lectura y se reintenta, y si aún no cabe avisa sin perder en silencio.
- Sin cobertura: coche solo en el móvil no ofrece enlace/WhatsApp de aprobación (Hoy, Coches, Agenda y hoja de aprobación lo dicen claro).
- Formularios: Recepción y Ajustes no se repintan al llegar datos; al sincronizar se restaura solo lo tocado. Piezas: respuesta de búsqueda vieja no pisa la nueva ni se guarda sin confirmar coche/pieza.
- Caché `asentra-v65`, service worker `sw.js?v=65`.

## v66 (2026-12-25): diseño Apple premium Hoy/Recepción/Coches/Piezas
- Capa de diseño final sobre lo existente, sin tocar funciones ni datos: fondo gris Apple plano, tarjetas blancas radio 22 con sombra suave y más aire, jerarquía tipográfica (h2 24, matrícula 19, siguiente acción 17,5), hero Hoy oscuro sobrio con anillo verde, nav flotante con blur y pestaña activa azul, chips/botones píldora, estados vacíos centrados con borde suave y transición de vista solo opacidad 0,18 s (sin movimiento si el móvil pide reducirlo).
- Tocables ≥44 px forzados en botones, chips, enlaces de acción, cerrar/volver, filas y summary; acción de la bandeja a todo el ancho (52 px) y botón principal de recepción fijo 60 px.
- Hoy: lista corta de 3 coches por urgencia («Empieza por este» + 2) y el resto tras «Ver los N coches restantes» desplegable; ninguna acción se pierde.
- Seguridad auditada (onclick/innerHTML con texto de cliente): todo escapado con `esc()`/`srcSeguro`, WhatsApp con teléfono solo dígitos y texto codificado, ids uuid/offline generados, favorito validado contra lista. Único punto frágil confirmado: la consulta reciente de Piezas viajaba dentro de un `onclick` entre comillas; ahora va en `data-consulta-reciente` escapado con handler al pintar.
- Caché `asentra-v66`, service worker `sw.js?v=66`.

## v67 (2026-12-25): diseño Mister.M, calma y jerarquía
- Parche de diseño de Mister.M sobre v66 (solo presentación): variables de color/espacio/radio/sombra, tipografía 28/22/17/15/13/12, cabecera en una línea con sesión, superficies y tarjetas con una acción por bloque, barra inferior legible, foco visible y tocables ≥44 px.
- Hoy: hero oscuro con anillo y 4 cifras separadas, primera tarjeta destacada y resto en tarjetas claras, franja roja/naranja en bloqueados, «Ver 1 coche más» en singular. Piezas: «Piezas de tus coches» sube antes que el distribuidor. Coches: buscador más corto con aria-label. Accesibilidad: pantallas ≤360 px, transparencia reducida, contraste alto y movimiento reducido.
- Arreglo aviso sin cobertura: decía «1 1 cambio pendiente de enviar»; ahora «1 cambio pendiente de enviar» (plural igual).
- Caché `asentra-v67`, service worker `sw.js?v=67`.

## v68 (2026-12-25): ideas del dueño, sin promesas falsas
- Hoy con energía: tareas que pueden avanzar ya, tareas paradas a desbloquear, coches cerrados hoy y botón grande «Empieza por este» con la matrícula más urgente. Números reales de las tareas cargadas, sin azar ni urgencia falsa.
- Recepción que premia: barra de progreso 0-4 con texto del siguiente paso («Bien. Ahora el teléfono»), vibración corta al completar cada paso y celebración «Coche dentro» con los segundos reales de recepción. Dopamina ética: progreso visible y micro-victoria real, sin recompensas variables.
- Coches con orgullo: ranking del equipo del año (coches cerrados y tareas hechas por mecánico asignado, top 3) sobre el panel de cerrados/en taller/bloqueados/cobrado. Sin datos de mecánico lo dice y no inventa ranking. Registro ordenado para el gestor (resumen + CSV) sin prometer beneficio fiscal.
- Piezas España: los 3 distribuidores de confianza (AD Parts, Grupo Serca, Groupauto) con Comprar en su web, WhatsApp precio/stock y Llamar si el taller guardó su número; resultado claro con precio, cobrar al cliente, visitar web/WhatsApp/llamar/guardar. VIN visible ligado a la búsqueda y al mensaje al distribuidor, sin inventar compatibilidad (se confirma con referencia/TecDoc/distribuidor). La tarjeta de pieza ya no enseña un VIN de ejemplo como real.
- Seguro: correo de la aseguradora guardado en la ficha, «Correo al seguro listo» (mailto con parte, matrícula, VIN, total y reparto seguro/franquicia/cliente; lo envía el taller, nada automático) y «Avisar al cliente de su parte» por WhatsApp con total y su parte. Sin prometer autorización.
- TPV/datáfono: método «Tarjeta / datáfono» en el cobro rápido y en Registrar cobro (con método guardado en el pago y en el CSV del gestor), con aviso honesto: se cobra en el datáfono del taller y Asentra registra; no se conecta al TPV ni cobra por el taller.
- Caché `asentra-v68`, service worker `sw.js?v=68`.

## v69 (2026-12-25): parche Mister.M sobre v68
- Hoy: panel tocable Urgente/Entran hoy/Para salir/Por cobrar (terminados)/Bloqueados con filtro, «En marcha ahora» solo para el jefe con hora de los datos, y cobros anotados hoy por forma de pago con CSV (anotación a mano, no factura ni registro fiscal).
- Coches: filtros Todos/En taller/Bloqueados/Para salir/Cerrados con conteos; bloqueados arriba con motivo, responsable y acción directa sin saltar bloqueos (pedir aprobación, pieza recibida o abrir seguro/coche).
- Recepción: botón «Ir a» al siguiente paso que falta, pistas en vivo de matrícula y VIN sin inventar datos, y celebración con el número de coche de hoy.
- Piezas: comparativa de 3 proveedores con teléfono, devolución, Visitar web/WhatsApp/Llamar por oferta y registro honesto del contacto («web abierta», «WhatsApp preparado», «llamada preparada»; no compra nada). El WhatsApp/correo de Ajustes solo se usa para el distribuidor favorito, no para los demás.
- Cobros: forma de pago obligatoria y elegida a mano en cobro rápido, Registrar cobro y parte del cliente en Seguros Plus (antes caía en efectivo/tarjeta por defecto); añadida Transferencia al cobro rápido.
- Caché `asentra-v69`, service worker `sw.js?v=69`.

## v70 2026-12-25
Albarán foto/PDF OCR revisión 1 toque a Piezas, export clientes/coches Excel/CSV, factura preparada no emitida para socio VeriFactu/gestor.

## v71 dinero (2026-12-25)
- Calculadora coche parado (coste/día del jefe en Ajustes, sin inventar), semáforo rentabilidad, tiempo parado en vivo en ficha, presupuestos que se enfrían en Hoy con recordatorio WhatsApp, una pantalla por coche y revisión de entrega checklist+foto.

## v72 (2026-12-25 noche): sprint, arreglos verificados sobre v70/v71
- Albarán: precios con miles ya no se leen mal (1.234,56 antes entraba como 4,56; probado también 12.345,67 y línea 2 ud 12,50 → coste total 25,00). El campo se llama «Coste total línea €» porque el coste guardado es el total de la línea, no el unitario. Nombre de pieza sin «2 ud».
- Calculadora coche parado: el coste/día solo cuenta si el coche está parado de verdad (esperando seguro, aprobación, pieza o recogida). En trabajo o cerrado ya no cobra parado ni tiñe el semáforo; la ficha dice «Tiempo en el taller / No cuenta: está en trabajo o cerrado».
- Seguridad: exportar clientes/coches y factura preparada exigen jefe también en la función, no solo en el botón. Cabeceras en Vercel: nosniff, Referrer-Policy estricta y Permissions-Policy (cámara/micrófono solo la propia app, sin geolocalización).
- Probado: sintaxis JS app + APIs, JSON de Vercel y casos del parser de albarán. Sin probar en móvil real.
- Caché `asentra-v72`, service worker `sw.js?v=72`.

## v74 (2026-12-26): Foto/PDF → Presupuesto en un botón
- En Hoy, botón grande «📷 Foto/PDF → Presupuesto» (no mecánico): abre directo foto/PDF, lee valoración PDF en servidor o foto con OCR local, enseña total con IVA en grande editable por líneas y «Crear y enviar por WhatsApp» (o solo crear). Sin matrícula→VIN real. Caché `asentra-v74`, service worker `sw.js?v=74`. (v73 diseño Mister.M sigue parado, sin tocar.)


## v75 (2026-12-29): sistema de diseño en todo Asentra
- Pasada autorizada por Issam desde el reel de diseño: número importante grande primero (Hoy, panel, total Foto/PDF, precio Piezas, matrícula Mecánico), cuadrícula de 8 puntos, solo 4 tamaños principales (13/16/20/40), foto del coche protagonista en la ficha con datos en vidrio cuando hay foto, tarjetas/hojas/nav en vidrio y luz ambiental sutil azul/verde sobre fondo claro. Legible con luz, botones grandes, móvil primero y una acción principal por pantalla. Sin tocar flujos: Hoy Foto/PDF→Presupuesto, Recepción, Coches, Piezas Buscar/Guardar/Comprar en su web, ficha Hecho→Avisado→Cobrar→Resumen→Cerrar y mecánico sin precios. Caché `asentra-v75`, service worker `sw.js?v=75`. (v73 diseño Mister.M sigue parado, sin tocar.)

## v81 (2026-12-30): Equipo Asentra dentro del software
- Panel compacto «Equipo Asentra» en Hoy y pantalla completa en Más → Equipo Asentra: 4 especialistas con avatar, estado en vivo de datos reales, cola y siguiente acción de un toque. Seguros (v80: correos por preparar, esperando perito, autorizados por avisar), Piezas (por pedir, retrasadas, recibidas por montar; botón a la pieza exacta), Clientes (esperando aprobación, listos por avisar, presupuestos enfriándose; WhatsApp/ficha) y Agenda (citas hoy, huecos libres, solicitudes por confirmar; confirmar, abrir coche o crear cita en el hueco).
- Coordinador arriba: «Esto necesita tu decisión» solo con lo urgente real (máx. 3) o «Nada necesita tu decisión ahora». Nada se envía ni se confirma solo; no se lee correo.
- En Hoy el equipo sustituye al panel de seguros y al bloque de presupuestos enfriándose para no duplicar. Mecánico no ve el equipo ni precios (sigue en Mis tareas); recepción y jefe sí. Caché `asentra-v81`, service worker `sw.js?v=81`.

## v84 (2026-12-30): pulido Gemini, sin funciones nuevas
- Hoy primero y claro: número grande de coches parados y lista directa debajo con matrícula española, motivo del bloqueo (falta respuesta, falta pedir/esperando pieza, esperando perito, listo por avisar), días parado y una siguiente acción con botón concreto (Enviar presupuesto, Pedir pieza, Avisar para recoger, Correo al perito).
- Escondido, no borrado: panel de 4 agentes y anillo del día fuera de la primera fila de Hoy; Equipo Asentra sigue en Más y en Hoy → Todo lo demás, con «Lo que veo venir» solo en su pantalla completa.
- Lenguaje honesto: «Agente de seguros» pasa a «Correo al perito» (plantilla que se envía a mano; no lee ni envía solo). Avisos ITV/aceite como extra en Todo lo demás.
- Presupuesto rápido: botón «Crear presupuesto · Foto/PDF» en Hoy, total con IVA grande en revisión y «Crear presupuesto y enviar por WhatsApp» / «Crear presupuesto sin enviar»; parte por voz con total con IVA grande y «Crear presupuesto» / «Crear presupuesto y enviar por WhatsApp». Nada se envía solo.
- Ficha: cabecera con matrícula española, modelo/avería y fecha de entrada/días en taller; paso actual Hecho→Avisado→Cobrar→Resumen→Cerrar muy destacado; botones «Marcar avisado» y «Cerrar ficha»; mensaje de recogida ya redactado, envío manual.
- Sin tocar: capa ligera, mecánico sin precios ni equipo, voz sin inventar precios, agenda de elevadores 8:00-19:00, placa española v82, Foto/PDF→Presupuesto y permisos por rol. Caché `asentra-v84`, service worker `sw.js?v=84`.
