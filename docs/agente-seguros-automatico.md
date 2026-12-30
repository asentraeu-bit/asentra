# Agente de seguros automático — especificación profesional

Estado actual: **v79 prepara el correo y el taller lo envía desde su app**. No es automático todavía: no hay buzón conectado, ni webhook, ni envío saliente desde servidor configurados. Este documento define cómo hacerlo bien, sin juguetes.

## Objetivo

Que el taller no persiga al seguro: Asentra envía el expediente, recibe la respuesta del perito, la entiende, avisa al taller y prepara el siguiente paso. La reparación y el dinero nunca se mueven solo por lo que diga una IA.

## 1. Correo dedicado por taller

- Cada taller tiene una dirección propia, por ejemplo `seguros+<taller>@asentra.es` o un buzón de su dominio conectado con permiso.
- Opción A (rápida): reenvío. El taller reenvía las respuestas del seguro a esa dirección, o pone esa dirección en copia al enviar.
- Opción B (profesional): conectar el buzón del taller (Google Workspace/Microsoft 365) con OAuth y permisos mínimos de lectura/envío solo para la carpeta/etiqueta de seguros.
- Nunca pedir la contraseña del correo por chat. Conexión por OAuth o por reenvío.

## 2. Recepción de respuestas (webhook)

- Proveedor de correo entrante (p. ej. Resend, SendGrid Inbound, Mailgun o Microsoft/Google push) recibe el correo y llama a un webhook de Asentra.
- El webhook verifica firma del proveedor, guarda el correo crudo, remitente, asunto, cuerpo, adjuntos y fecha, y responde rápido; el proceso pesado va en cola.
- Anti-duplicados: idempotencia por `Message-ID`; si el proveedor reintenta, no se procesa dos veces.
- Reintentos con espera creciente y cola de fallos visible para el jefe.

## 3. Identificación del coche

Orden de búsqueda, de más a menos fiable:

1. Referencia oculta en el asunto/cuerpo al enviar: `[ASENTRA-<id>]`.
2. Número de siniestro exacto.
3. Matrícula exacta.
4. Remitente + importe + fecha cercana.

Si hay más de un coche posible o ninguno claro: no se asigna solo. Queda en bandeja «Sin identificar» para que recepción lo enlace en un toque.

## 4. Clasificación de la respuesta del perito

La IA clasifica y extrae, con confianza:

- Autorizado total / autorizado parcial / rechazado / piden más fotos / piden presupuesto desglosado / perito viene al taller / otro.
- Importe autorizado, franquicia, condiciones y fecha.
- Qué falta exactamente si piden algo.

Reglas duras:

- Confianza baja o importe distinto al presupuesto: no cambia el estado solo; propone y espera confirmación humana.
- «Autorizado» solo pone el semáforo verde tras confirmación del taller, salvo que el correo sea inequívoco y el taller haya activado esa regla.
- Nunca se marca cobrado ni se repara por clasificación IA.

## 5. Confirmación humana antes de dinero y reparación

- Al detectar autorización: aviso en Hoy y notificación al jefe/recepción con resumen: coche, siniestro, importe, franquicia y texto original del perito.
- Botones: **Confirmar autorización** / **No es eso** / **Ver correo original**.
- Al confirmar: semáforo verde, historial con fecha y quién confirmó, y botón para enviar presupuesto al cliente por WhatsApp con reparto seguro/franquicia.
- Si rechazan: aviso, semáforo rojo y mensaje listo para el cliente explicando opciones.

## 6. Envío saliente profesional

- Enviar desde dominio verificado del taller o subdominio de Asentra con SPF, DKIM y DMARC correctos.
- Asunto estable con siniestro y matrícula para que el hilo se mantenga: `Siniestro <nº> · <matrícula> · autorización [ASENTRA-<id>]`.
- Adjuntos: fotos comprimidas, presupuesto PDF y resumen. Límite de tamaño y tipos seguros; enlaces firmados con caducidad si el adjunto es grande.
- Registro de envío: a quién, cuándo, qué adjuntos y respuesta del proveedor. Si rebota, aviso al taller el mismo día.

## 7. Adjuntos seguros

- Escaneo antivirus, tipos permitidos (imagen/PDF), tamaño máximo y renombrado interno.
- Almacenamiento privado por taller, enlaces firmados de corta duración.
- Las fotos del golpe no se hacen públicas en el enlace del cliente sin que el taller lo decida.

## 8. Auditoría

Cada paso queda registrado: correo enviado, correo recibido, clasificación IA con confianza, quién confirmó, cambios de estado, avisos al cliente y cobros. El historial del coche muestra la línea de tiempo completa y permite ver el correo original.

## 9. Privacidad y legal

- Contrato de encargado de tratamiento con el taller y con el proveedor de correo/IA.
- Datos mínimos: solo lo necesario para el siniestro. Retención definida y borrado a petición.
- El cliente debe saber que sus datos y fotos se envían a su aseguradora.
- Nada de entrenar modelos con correos de talleres sin permiso expreso.

## 10. Qué falta contratar/configurar

1. Dominio y DNS: SPF, DKIM, DMARC para envío saliente.
2. Proveedor de correo entrante/saliente con webhook firmado.
3. Buzón o reenvío por taller y consentimiento de conexión.
4. Cola de proceso y reintentos en servidor.
5. Clasificador IA con umbrales y bandeja de revisión humana.
6. Notificaciones al taller (push/WhatsApp oficial si se contrata).
7. Prueba real con una aseguradora/perito antes de venderlo como automático.

## Frase honesta para vender hoy

«Asentra te prepara el correo completo y te avisa en cuanto marcas la autorización. La versión que lee sola las respuestas del perito está especificada y se activa con buzón conectado; no te la vendo como hecha hasta probarla con tu seguro.»
