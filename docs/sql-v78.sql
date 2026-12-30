-- v78: parte por voz del mecánico (acción nota). Aplicar en Supabase SQL Editor.
create or replace function public.panel_mecanico_tarea(
 p_sesion text,p_orden_id uuid,p_indice int,p_accion text,p_pieza jsonb default null)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; l jsonb; v_aprobada boolean; v_bloqueo text;
        v_lineas jsonb; v_piezas jsonb; v_estado text; v_concepto text; v_datos jsonb;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'mecanico' then raise exception 'Esta acción es de la pantalla mecánico'; end if;
 select * into o from ordenes where id=p_orden_id for update;
 if not found then raise exception 'Coche no encontrado'; end if;
 if p_indice is null or p_indice<0 or p_indice>=jsonb_array_length(coalesce(o.lineas,'[]'::jsonb)) then
   raise exception 'Tarea no encontrada';
 end if;
 l=o.lineas->p_indice; v_concepto=coalesce(l->>'concepto','tarea');
 if coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')<>u.empleado_id::text then
   raise exception 'Esa tarea no es tuya';
 end if;
 v_aprobada=coalesce((l->>'aprobada')::boolean,false) or o.aprobado_cliente or o.autorizacion;
 select string_agg(p->>'nombre',', ') into v_bloqueo
  from jsonb_array_elements(coalesce(o.piezas,'[]'::jsonb)) p
  where coalesce(p->>'condicion','nueva')<>'rota'
    and coalesce(p->>'estado','pendiente') in ('pendiente','pedida','en_camino')
    and (p->>'tarea' is null or p->>'tarea'='' or (p->>'tarea')::int=p_indice);
 if p_accion in ('empezar','terminar') then
   if not v_aprobada then raise exception 'Bloqueada: falta aprobación del cliente'; end if;
   if v_bloqueo is not null then raise exception 'Bloqueada: esperando pieza: %',v_bloqueo; end if;
 end if;
 v_lineas=o.lineas; v_piezas=coalesce(o.piezas,'[]'::jsonb); v_estado=o.estado; v_datos=coalesce(o.datos,'{}'::jsonb);
 if p_accion='empezar' then
   if coalesce(l->>'estado_tarea','pendiente')='hecha' then raise exception 'Esa tarea ya está hecha'; end if;
   v_lineas=jsonb_set(v_lineas,array[p_indice::text,'estado_tarea'],'"en_curso"'::jsonb);
   v_lineas=jsonb_set(v_lineas,array[p_indice::text,'iniciada_at'],to_jsonb(now()::text));
   v_estado='en_reparacion';
 elsif p_accion='pausar' then
   if coalesce(l->>'estado_tarea','pendiente')<>'en_curso' then raise exception 'Esa tarea no está en curso'; end if;
   v_lineas=jsonb_set(v_lineas,array[p_indice::text,'estado_tarea'],'"pausada"'::jsonb);
   v_lineas=jsonb_set(v_lineas,array[p_indice::text,'pausada_at'],to_jsonb(now()::text));
 elsif p_accion='terminar' then
   v_lineas=jsonb_set(v_lineas,array[p_indice::text,'estado_tarea'],'"hecha"'::jsonb);
   v_lineas=jsonb_set(v_lineas,array[p_indice::text,'terminada_at'],to_jsonb(now()::text));
   if not exists(select 1 from jsonb_array_elements(v_lineas) x
                  where coalesce(x->>'estado_tarea','pendiente')<>'hecha') then
     v_estado='listo';
   end if;
 elsif p_accion='falta_pieza' then
   if coalesce(trim(p_pieza->>'nombre'),'')='' then raise exception 'Pon qué pieza falta'; end if;
   v_piezas=v_piezas||jsonb_build_array(jsonb_build_object(
     'id',gen_random_uuid(),'nombre',trim(p_pieza->>'nombre'),
     'referencia',upper(coalesce(p_pieza->>'referencia','')),
     'zona',coalesce(p_pieza->>'zona','Otro'),'lado','','ubicacion','',
     'foto','','condicion','nueva','coste',0,'proveedor','',
     'fecha_pedida',null,'fecha_prometida',nullif(p_pieza->>'fecha_prometida',''),
     'fecha_llegada',null,'estado','pendiente','tarea',p_indice,
     'creada_at',now()));
   if coalesce(l->>'estado_tarea','pendiente')='en_curso' then
     v_lineas=jsonb_set(v_lineas,array[p_indice::text,'estado_tarea'],'"pausada"'::jsonb);
   end if;
   if v_estado not in ('listo','facturado','cobrado','entregado') then v_estado='esperando_pieza'; end if;
 elsif p_accion='nota' then
   if coalesce(trim(p_pieza->>'nota'),'')='' and p_pieza->'audio' is null then raise exception 'Dicta o escribe el parte'; end if;
   v_datos=jsonb_set(v_datos,'{partes}',coalesce(v_datos->'partes','[]'::jsonb)||jsonb_build_array(jsonb_build_object(
     'texto',coalesce(nullif(trim(p_pieza->>'nota'),''),'Parte en audio'),'quien',u.nombre,'cuando',now(),'origen','voz','audio',p_pieza->'audio')));
 else
   raise exception 'Acción no válida';
 end if;
 update ordenes set lineas=v_lineas,piezas=v_piezas,estado=v_estado,datos=v_datos,
   historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien',u.nombre,
     'que',case p_accion when 'empezar' then 'Tarea en curso: '||v_concepto
                          when 'pausar' then 'Tarea en pausa: '||v_concepto
                          when 'terminar' then 'Tarea terminada: '||v_concepto
                          when 'nota' then 'Parte por voz: '||coalesce(nullif(trim(p_pieza->>'nota'),''),'audio') else 'Falta pieza: '||trim(p_pieza->>'nombre') end,
     'porque',case when p_accion='falta_pieza' then 'Para '||v_concepto else '' end)),
   updated_at=now()
 where id=o.id;
 return jsonb_build_object('ok',true,'accion',p_accion,'tarea',v_concepto);
end $$;
