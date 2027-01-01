-- ============================================================
-- Asentra v96 (2027-01-01) · enlace cliente una pantalla
-- Pegar en Supabase SQL Editor DESPUÉS de sql-v45-v61.sql.
-- Solo expone al cliente, con su token: si rechazó (rechazado_at)
-- y el Bizum del taller que el jefe puso en Ajustes, para que tras
-- coche listo pueda pagar por Bizum manual desde el mismo enlace.
-- Sin pasarela: nada marca pagado solo; el taller comprueba su banco.
-- Sin aplicar este SQL, el enlace v96 funciona igual pero no muestra
-- el número de Bizum (dice pagar en el taller) ni el estado rechazado.
-- ============================================================
begin;
create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
  'matricula',o.matricula,'cliente',o.cliente,'averia',o.averia,'taller',case when c.nombre is null or c.nombre='Taller Demo' then 'Tu taller' else c.nombre end,
  'foto_url',o.foto_url,'lineas',o.lineas,'base',o.base,'iva',o.iva,'total',o.total,
  'estado',o.estado,'aprobado_cliente',o.aprobado_cliente,'aprobado_at',o.aprobado_at,
  'factura_numero',o.factura_numero,
  'factura_at',o.datos->>'factura_at',
  'pagado',coalesce((select sum(round((p->>'importe')::numeric,2))
    from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0),
  'fotos',coalesce(o.datos->'fotos','[]'::jsonb),
  'cobro',coalesce(o.datos->'cobro','{}'::jsonb),
  'cita_solicitud',coalesce(o.datos->'cita_solicitud','null'::jsonb),
  'cita_confirmada',o.datos->>'cita',
  'audio',case
    when coalesce(o.datos->'audio_cliente'->>'data','') like 'data:audio/%;base64,%'
     and length(o.datos->'audio_cliente'->>'data')<=1200000
    then jsonb_build_object(
      'data',o.datos->'audio_cliente'->>'data',
      'duracion',coalesce((o.datos->'audio_cliente'->>'duracion')::numeric,0),
      'cuando',o.datos->'audio_cliente'->>'cuando')
    else null end,
  'seguro',case when coalesce((o.datos->'seguro'->>'activo')::boolean,false)
    then jsonb_build_object('activo',true,
      'aseguradora',coalesce(o.datos->'seguro'->>'aseguradora',''),
      'parte',coalesce(o.datos->'seguro'->>'parte',''),
      'estado',coalesce(o.datos->'seguro'->>'estado','sin_enviar'))
    else jsonb_build_object('activo',false) end,
  'recordatorios_optin',coalesce((o.datos->'facturacion'->>'recordatorios_optin')::boolean,false),
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10),
  'enlace_caduca_at',o.datos->>'enlace_caduca_at',
  'rechazado_at',o.datos->>'rechazado_at',
  'bizum_taller',coalesce(c.modulos->'comercial'->>'bizum_taller',''),
  'enlace_caducado',public.cliente_enlace_caducado(o))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

grant execute on function public.cliente_ver(text) to anon,authenticated;
commit;
