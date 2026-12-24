-- ============================================================
-- Asentra v60 (2026-12-25) · auditoría Grok v59
-- Pegar DESPUÉS de v45-v59 (o usar paquete sql-v45-v60.sql).
-- Idempotente. No cambia el PIN actual de nadie.
-- 1) panel_aprobar_presencial y panel_tarea_excepcion_jefe
--    devuelven el error de PIN en JSON sin lanzar excepción:
--    lanzar deshacía el contador de fallos y permitía probar
--    PIN de jefe sin bloqueo (300 seguidos en local).
-- 2) Aviso correo: reclamar/confirmar solo con la clave de
--    servidor (service_role). Quien tenga el enlace del cliente
--    ya no puede reclamar ni confirmar el aviso para impedirlo.
--    /api/aviso-aprobacion necesita SUPABASE_SERVICE_ROLE_KEY.
-- ============================================================
begin;

create or replace function public.panel_aprobar_presencial(
 p_sesion text,p_orden_id uuid,p_indices int[],p_tipo text,
 p_firma text default '',p_pin_jefe text default '',p_motivo text default '')
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; v_jefe jsonb; v_por text;
 v_lineas jsonb; v_conceptos text[]; v_todas boolean; i int;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'El mecánico no aprueba presupuestos'; end if;
 if p_tipo='firma_presencial' then
   if coalesce(p_firma,'') not like 'data:image/%' or length(p_firma)>900000 then
     raise exception 'Falta la firma del cliente en pantalla'; end if;
   v_por='Cliente en persona (firma)';
 elsif p_tipo='pin_jefe' then
   if length(coalesce(trim(p_motivo),''))<10 then
     raise exception 'Motivo demasiado corto'; end if;
   v_jefe=panel_validar_pin_jefe(p_sesion,p_pin_jefe);
   -- v60: devolver, no lanzar: lanzar deshacía el contador de fallos
   -- que panel_validar_pin_jefe acababa de guardar (300 PIN sin bloqueo).
   if not coalesce((v_jefe->>'ok')::boolean,false) then
     return jsonb_build_object('ok',false,
       'error',coalesce(v_jefe->>'error','Ese PIN no es de un jefe')); end if;
   v_por='PIN jefe: '||(v_jefe->>'nombre');
 else
   raise exception 'Evidencia no válida';
 end if;
 select * into o from ordenes where id=p_orden_id for update;
 if not found then raise exception 'Coche no encontrado'; end if;
 if coalesce(o.factura_numero,'')<>'' then
   raise exception 'Ya hay resumen emitido (%): el presupuesto no se cambia',o.factura_numero; end if;
 if p_indices is null or array_length(p_indices,1) is null then
   raise exception 'Ninguna tarea elegida'; end if;
 v_lineas=coalesce(o.lineas,'[]'::jsonb);
 foreach i in array p_indices loop
   if i is null or i<0 or i>=jsonb_array_length(v_lineas) then
     raise exception 'Tarea no encontrada'; end if;
 end loop;
 select array_agg(distinct v_lineas->x->>'concepto') into v_conceptos
  from unnest(p_indices) as x;
 v_lineas=coalesce((select jsonb_agg(
   case when ord-1 = any(p_indices)
     then l||jsonb_build_object('aprobada',true,'requiere_aprobacion',false,
       'aprobada_at',now(),'aprobada_por',v_por,'aprobada_evidencia',p_tipo)
     else l end order by ord)
  from jsonb_array_elements(v_lineas) with ordinality as t(l,ord)),'[]'::jsonb);
 select not exists(select 1 from jsonb_array_elements(v_lineas) l
   where coalesce((l->>'requiere_aprobacion')::boolean,false)
      or not coalesce((l->>'aprobada')::boolean,false)) into v_todas;
 perform set_config('asentra.aprobacion_servidor','1',true);
 update ordenes set lineas=v_lineas,autorizacion=true,
  aprobado_cliente=v_todas,
  aprobado_at=case when v_todas then now() else aprobado_at end,
  estado=case when v_todas and estado in ('recepcion','presupuesto_listo')
              then 'aprobado' else estado end,
  datos=coalesce(datos,'{}'::jsonb)||jsonb_build_object(
    'autorizacion_evidencia',jsonb_build_object('tipo',p_tipo,'cuando',now(),
      'quien_taller',u.nombre,'conceptos',to_jsonb(v_conceptos))
      ||case when p_tipo='pin_jefe'
          then jsonb_build_object('autorizadoPor',v_jefe->>'nombre','motivo',trim(p_motivo))
          else '{}'::jsonb end,
    'aprobaciones_snapshot',
      coalesce(datos->'aprobaciones_snapshot','[]'::jsonb)
      ||jsonb_build_array(snapshot_aprobacion(
        coalesce((select jsonb_agg(l order by ord)
          from jsonb_array_elements(v_lineas) with ordinality as t(l,ord)
          where ord-1 = any(p_indices)),'[]'::jsonb),v_por)))
    ||case when p_tipo='firma_presencial'
        then jsonb_build_object('aprobacion_presencial',jsonb_build_object(
          'cuando',now(),'quien_taller',u.nombre,'cliente',o.cliente,
          'tareas',to_jsonb(p_indices),'conceptos',to_jsonb(v_conceptos),
          'firma',p_firma))
        else '{}'::jsonb end,
  historial=historial||jsonb_build_array(jsonb_build_object(
    'cuando',now(),'quien',u.nombre,
    'que','Aprobación con evidencia: '||array_to_string(v_conceptos,', '),
    'porque',case when p_tipo='pin_jefe'
      then 'PIN del jefe ('||(v_jefe->>'nombre')||'): '||trim(p_motivo)
      else 'Firma del cliente en pantalla' end)),
  updated_at=now() where id=o.id;
 return jsonb_build_object('ok',true,'aprobado_cliente',v_todas);
end $$;
grant execute on function public.panel_aprobar_presencial(text,uuid,int[],text,text,text,text)
 to anon,authenticated;

create or replace function public.panel_tarea_excepcion_jefe(
 p_sesion text,p_orden_id uuid,p_indice int,p_motivo text,p_pin_jefe text)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; l jsonb; v_concepto text; v_jefe jsonb; v_autorizado text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if length(coalesce(trim(p_motivo),''))<10 then raise exception 'Motivo demasiado corto'; end if;
 -- Revalidar el PIN jefe aquí dentro: no fiarse de lo que diga el cliente.
 v_jefe=panel_validar_pin_jefe(p_sesion,p_pin_jefe);
 -- v60: devolver, no lanzar (ver panel_aprobar_presencial).
 if not coalesce((v_jefe->>'ok')::boolean,false) then
   return jsonb_build_object('ok',false,
     'error',coalesce(v_jefe->>'error','Ese PIN no es de un jefe')); end if;
 v_autorizado=v_jefe->>'nombre';
 select * into o from ordenes where id=p_orden_id for update;
 if not found then raise exception 'Coche no encontrado'; end if;
 if p_indice is null or p_indice<0 or p_indice>=jsonb_array_length(coalesce(o.lineas,'[]'::jsonb)) then
   raise exception 'Tarea no encontrada'; end if;
 l=o.lineas->p_indice; v_concepto=coalesce(l->>'concepto','tarea');
 if u.rol='mecanico'
    and coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')<>u.empleado_id::text then
   raise exception 'Esa tarea no es tuya'; end if;
 update ordenes set
   lineas=jsonb_set(jsonb_set(lineas,array[p_indice::text,'estado_tarea'],'"en_curso"'::jsonb),
                    array[p_indice::text,'iniciada_at'],to_jsonb(now()::text)),
   estado='en_reparacion',
   historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien',u.nombre,
     'que','Fichaje en tarea con excepción: '||v_concepto,
     'porque','Autorizado por jefe '||v_autorizado||': '||trim(p_motivo))),
   updated_at=now()
  where id=o.id;
 return jsonb_build_object('ok',true,'tarea',v_concepto);
end $$;
grant execute on function public.panel_tarea_excepcion_jefe(text,uuid,int,text,text)
  to anon,authenticated;

-- ---------- 2) Aviso correo solo servidor ----------
do $$ begin
 if not exists(select 1 from pg_roles where rolname='service_role') then
   create role service_role; end if;
end $$;
revoke all on function public.aviso_aprobacion_reclamar(text),
 public.aviso_aprobacion_confirmar(text) from public,anon,authenticated;
grant execute on function public.aviso_aprobacion_reclamar(text),
 public.aviso_aprobacion_confirmar(text) to service_role;

commit;
