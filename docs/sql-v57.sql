-- ============================================================
-- Asentra v57 (2026-12-24) · riesgos legales Grok
-- LISTO PARA PEGAR en Supabase SQL Editor. NO aplicado desde Muse
-- (sin conector Supabase autorizado): no afirmar aplicado.
-- Idempotente. Aplicar DESPUÉS de sql-v45-v54.sql.
-- Sin asesoramiento legal definitivo: revisar aviso con gestor/abogado.
-- ============================================================
begin;

-- Caducado solo si hay fecha, pasó, y el coche no está ya aprobado/cerrado
-- (la prueba de aprobación y el resumen no se rompen). Sin fecha: no caduca.
create or replace function public.cliente_enlace_caducado(o public.ordenes)
returns boolean language sql stable set search_path=public,extensions as $$
 select coalesce(o.datos->>'enlace_caduca_at','') ~ '^\d{4}-\d{2}-\d{2}'
   and (o.datos->>'enlace_caduca_at')::timestamptz <= now()
   and not coalesce(o.aprobado_cliente,false)
   and coalesce(o.factura_numero,'')=''
   and o.estado not in ('cobrado','entregado');
$$;
revoke execute on function public.cliente_enlace_caducado(public.ordenes) from public,anon,authenticated;

-- Borrar coche: solo jefe (sesión válida + rol jefe en servidor).
create or replace function public.panel_borrar_orden(p_sesion text,p_orden_id uuid)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_matricula text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'jefe' then raise exception 'Solo el jefe puede borrar un coche'; end if;
 delete from ordenes where id=p_orden_id returning matricula into v_matricula;
 if not found then raise exception 'Coche no encontrado'; end if;
 return jsonb_build_object('borrado',true,'matricula',v_matricula);
end $$;
grant execute on function public.panel_borrar_orden(text,uuid) to anon,authenticated;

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
  'enlace_caducado',public.cliente_enlace_caducado(o))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

create or replace function public.cliente_aprobar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; o public.ordenes; v_nuevas jsonb;
begin
 select * into o from ordenes where token=<redacted> for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if public.cliente_enlace_caducado(o) then raise exception 'Enlace caducado: pide al taller que te lo renueve'; end if;
 if o.estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 select coalesce(jsonb_agg(l),'[]'::jsonb) into v_nuevas from jsonb_array_elements(coalesce(o.lineas,'[]'::jsonb)) l
  where coalesce((l->>'requiere_aprobacion')::boolean,false)
     or not coalesce((l->>'aprobada')::boolean,false);
 if jsonb_array_length(v_nuevas)=0 and o.aprobado_cliente then select cliente_ver(p_token) into v; return v; end if;
 update ordenes set aprobado_cliente=true,aprobado_at=now(),
  estado=case when estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  datos=(datos-'rechazado_at')||jsonb_build_object('aprobaciones_snapshot',
    coalesce(datos->'aprobaciones_snapshot','[]'::jsonb)||jsonb_build_array(snapshot_aprobacion(v_nuevas,'Cliente desde su enlace'))),
  lineas=coalesce((select jsonb_agg(l||jsonb_build_object('aprobada',true,'requiere_aprobacion',false,'aprobada_por','Cliente','aprobada_at',now())) from jsonb_array_elements(lineas) l),'[]'::jsonb),
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente','que','Aprobó el presupuesto','porque','Link mágico · copia guardada')),
  updated_at=now() where id=o.id;
 select cliente_ver(p_token) into v; return v;
end $$;

create or replace function public.cliente_aprobar_tarea(p_token text,p_indice int) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; o public.ordenes; v_lineas jsonb; v_concepto text; v_todas boolean;
begin
 select * into o from ordenes where token=<redacted> for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if public.cliente_enlace_caducado(o) then raise exception 'Enlace caducado: pide al taller que te lo renueve'; end if;
 if o.estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 v_lineas=coalesce(o.lineas,'[]'::jsonb);
 if p_indice is null or p_indice<0 or p_indice>=jsonb_array_length(v_lineas) then raise exception 'Tarea no encontrada'; end if;
 v_concepto=coalesce(v_lineas->p_indice->>'concepto','tarea');
 if coalesce((v_lineas->p_indice->>'aprobada')::boolean,false)
    and not coalesce((v_lineas->p_indice->>'requiere_aprobacion')::boolean,false) then
   select cliente_ver(p_token) into v; return v; end if;
 v_lineas=jsonb_set(v_lineas,array[p_indice::text],(v_lineas->p_indice)||jsonb_build_object(
   'aprobada',true,'requiere_aprobacion',false,'aprobada_por','Cliente','aprobada_at',now()));
 select not exists(select 1 from jsonb_array_elements(v_lineas) l
   where coalesce((l->>'requiere_aprobacion')::boolean,false)
      or not coalesce((l->>'aprobada')::boolean,false)) into v_todas;
 update ordenes set lineas=v_lineas,aprobado_cliente=v_todas,
  aprobado_at=case when v_todas then now() else aprobado_at end,
  estado=case when v_todas and estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  datos=(datos-'rechazado_at')||jsonb_build_object('aprobaciones_snapshot',
    coalesce(datos->'aprobaciones_snapshot','[]'::jsonb)||jsonb_build_array(
      snapshot_aprobacion(jsonb_build_array(v_lineas->p_indice),'Cliente desde su enlace'))),
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente',
    'que','Aprobó solo esta tarea: '||v_concepto,'porque','Link mágico · copia guardada')),
  updated_at=now() where id=o.id;
 select cliente_ver(p_token) into v; return v;
end $$;

create or replace function public.cliente_rechazar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; v_estado text; o public.ordenes;
begin
 select * into o from ordenes where token=p_token;
 v_estado=o.estado;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if public.cliente_enlace_caducado(o) then raise exception 'Enlace caducado: pide al taller que te lo renueve'; end if;
 if v_estado in ('en_reparacion','esperando_pieza','listo','facturado','cobrado','entregado') then
   raise exception 'El coche ya está en marcha: llama al taller'; end if;
 update ordenes set aprobado_cliente=false,aprobado_at=null,estado='presupuesto_listo',
  datos=datos||jsonb_build_object('rechazado_at',now()),
  lineas=coalesce((select jsonb_agg(l||jsonb_build_object('aprobada',false,'estado_tarea','pendiente')) from jsonb_array_elements(lineas) l),'[]'::jsonb),
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente','que','No aprobó el presupuesto','porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 select cliente_ver(p_token) into v; return v;
end $$;

create or replace function public.cliente_recordatorios(p_token text,p_acepta boolean)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; o public.ordenes;
begin
 if p_acepta is null then raise exception 'Elige si aceptas recordatorios'; end if;
 select * into o from ordenes where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if public.cliente_enlace_caducado(o) then raise exception 'Enlace caducado: pide al taller que te lo renueve'; end if;

 update ordenes set
  datos=datos||jsonb_build_object('facturacion',
   coalesce(datos->'facturacion','{}'::jsonb)||jsonb_build_object(
    'recordatorios_optin',p_acepta,
    'recordatorios_optin_at',case when p_acepta then now() else null end,
    'recordatorios_canal','link_magico')),
  historial=historial||jsonb_build_array(jsonb_build_object(
   'cuando',now(),'quien','Cliente',
   'que',case when p_acepta then 'Aceptó recordatorios ITV/aceite' else 'Rechazó recordatorios ITV/aceite' end,
   'porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 select cliente_ver(p_token) into v;
 return v;
end $$;

-- Cita nueva desde enlace caducado: freno por trigger (confirmar/rechazar
-- una solicitud existente desde el panel no cambia creada_at y pasa).
create or replace function public.ordenes_enlace_caducado_v57() returns trigger
language plpgsql set search_path=public,extensions as $$
begin
 if public.cliente_enlace_caducado(old)
    and coalesce(new.datos->'cita_solicitud'->>'creada_at','')
        is distinct from coalesce(old.datos->'cita_solicitud'->>'creada_at','')
    and coalesce(new.datos->'cita_solicitud'->>'estado','')='pendiente' then
   raise exception 'Enlace caducado: pide al taller que te lo renueve';
 end if;
 return new;
end $$;
drop trigger if exists ordenes_enlace_caducado_v57 on public.ordenes;
create trigger ordenes_enlace_caducado_v57 before update on public.ordenes
 for each row execute function public.ordenes_enlace_caducado_v57();

grant execute on function public.cliente_ver(text),public.cliente_aprobar(text),
 public.cliente_aprobar_tarea(text,int),public.cliente_rechazar(text),
 public.cliente_recordatorios(text,boolean) to anon,authenticated;
commit;
