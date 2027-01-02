-- ============================================================
-- Asentra v111 · margen por coche e historial por matrícula
--
-- NO ejecutar desde el agente. Lo aplica el dueño en Supabase:
--   1. Abre el proyecto de Asentra → SQL Editor.
--   2. Pega TODO este archivo.
--   3. Pulsa Run. Debe terminar sin error.
--   4. No borra coches ni cambia importes ya guardados.
--
-- Qué hace:
--   - El mecánico sigue sin recibir euros (panel_listar ya los quitaba).
--   - Recepción deja de recibir costes de piezas, horas y coste/hora.
--   - Recepción no puede cambiar precios de un coche ya creado.
--   - El coste/hora y el margen mínimo no salen en taller_estado público.
--     Solo el jefe los recibe al abrir su sesión.
--   - Historial por matrícula: solo visitas cerradas o entregadas, nunca la
--     visita abierta actual. Recepción ve fecha, km y trabajo, sin importes.
--   - Coste de pieza a base: si incluye IVA se quita el 21 % (u otro % de la pieza).
--     Coste 0, vacío o negativo cuenta como coste que falta.
--   - Ajustar presupuesto: solo jefe. Deja auditoría y el coche
--     vuelve a esperar la aprobación del cliente.
-- ============================================================

begin;

-- Quita del estado público el coste interno y el margen mínimo.
create or replace function public.taller_estado() returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
   'nombre', nombre,
   'pin_creado', pin_hash is not null,
   'modulos', (coalesce(modulos,'{}'::jsonb)
     #- '{comercial,coste_hora_interno}'
     #- '{comercial,margen_minimo_pct}')
 ) from taller_config where id=1;
$$;

create or replace function public.panel_sesion(p_sesion text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; t jsonb; c jsonb;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 t := taller_estado();
 if u.rol='jefe' then
   select modulos into c from taller_config where id=1;
   t := jsonb_set(t, '{modulos,comercial}',
     coalesce(t->'modulos'->'comercial','{}'::jsonb)
     || jsonb_build_object(
          'coste_hora_interno', c->'comercial'->'coste_hora_interno',
          'margen_minimo_pct', coalesce(c->'comercial'->'margen_minimo_pct', '15'::jsonb)
        ), true);
 end if;
 return jsonb_build_object('usuario', jsonb_build_object(
   'id', u.empleado_id, 'nombre', u.nombre, 'rol', u.rol, 'es_pin_jefe', u.es_pin_jefe),
   'taller', t);
end $$;

-- Recepción: mismos coches que ahora, sin datos de coste ni margen.
create or replace function public.orden_sin_costes(o public.ordenes) returns jsonb
language sql stable as $$
 select (to_jsonb(o)
   #- '{datos,horas}'
   #- '{datos,coste_hora}'
   #- '{datos,margen}'
   || jsonb_build_object(
        'piezas', coalesce((
          select jsonb_agg(p - 'coste' - 'ofertas' - 'oferta_elegida' order by ord)
          from jsonb_array_elements(coalesce(o.piezas,'[]'::jsonb)) with ordinality as x(p, ord)
        ), '[]'::jsonb)
      ));
$$;

create or replace function public.panel_listar(p_sesion text) returns setof jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='jefe' then
   return query
   (select to_jsonb(o) from ordenes o
    where o.estado<>'entregado'
       or coalesce((select sum(round((p->>'importe')::numeric,2)) from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0) < o.total)
   union all
   (select to_jsonb(o) from ordenes o
    where o.estado='entregado'
      and coalesce((select sum(round((p->>'importe')::numeric,2)) from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0) >= o.total
    order by o.created_at desc limit 100);
   return;
 end if;
 if u.rol='recepcion' then
   return query
   (select public.orden_sin_costes(o) from ordenes o
    where o.estado<>'entregado'
       or coalesce((select sum(round((p->>'importe')::numeric,2)) from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0) < o.total)
   union all
   (select public.orden_sin_costes(o) from ordenes o
    where o.estado='entregado'
      and coalesce((select sum(round((p->>'importe')::numeric,2)) from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0) >= o.total
    order by o.created_at desc limit 100);
   return;
 end if;
 -- Mecánico: igual que v61, sin precios, costes ni historial.
 return query
 select jsonb_build_object(
   'id',o.id,'token','','taller',o.taller,'matricula',o.matricula,
   'cliente',o.cliente,'telefono','','averia',o.averia,'foto_url',null,
   'lineas',coalesce((select jsonb_agg(
      case when coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text
        then jsonb_build_object('concepto',l->>'concepto','precio',0,
          'aprobada',coalesce((l->>'aprobada')::boolean,false),
          'requiere_aprobacion',coalesce((l->>'requiere_aprobacion')::boolean,false),
          'estado_tarea',coalesce(l->>'estado_tarea','pendiente'),
          'asignado_id',u.empleado_id,'asignado_nombre',u.nombre)
        else jsonb_build_object('concepto','Otra tarea','precio',0,'aprobada',false,
          'requiere_aprobacion',false,
          'estado_tarea',coalesce(l->>'estado_tarea','pendiente'),
          'asignado_id',l->>'asignado_id','asignado_nombre',l->>'asignado_nombre')
      end order by ord)
     from jsonb_array_elements(coalesce(o.lineas,'[]'::jsonb)) with ordinality as x(l,ord)),'[]'::jsonb),
   'base',0,'iva',0,'total',0,'estado',o.estado,
   'aprobado_cliente',o.aprobado_cliente,'aprobado_at',null,
   'created_at',o.created_at,'updated_at',o.updated_at,
   'datos',jsonb_build_object('vin',o.datos->>'vin',
     'vehiculo',coalesce(o.datos->'vehiculo','null'::jsonb),
     'km',o.datos->>'km',
     'combustible',o.datos->>'combustible','cita',o.datos->>'cita',
     'elevador',o.datos->>'elevador','mecanico',o.datos->>'mecanico',
     'seguro',jsonb_build_object('activo',coalesce((o.datos->'seguro'->>'activo')::boolean,false),'estado',coalesce(o.datos->'seguro'->>'estado','')),
     'mecanico_id',o.datos->>'mecanico_id','fotos',coalesce(o.datos->'fotos','[]'::jsonb)),
   'historial','[]'::jsonb,
   'piezas',coalesce((select jsonb_agg(p-'coste'-'proveedor'-'ofertas'-'oferta_elegida' order by ord)
     from jsonb_array_elements(coalesce(o.piezas,'[]'::jsonb)) with ordinality as x(p,ord)
     where p->>'tarea' is null or p->>'tarea'=''
        or coalesce(nullif(o.lineas->(p->>'tarea')::int->>'asignado_id',''),
                    o.datos->>'mecanico_id')=u.empleado_id::text),'[]'::jsonb),
   'pagos','[]'::jsonb,'autorizacion',o.autorizacion,'factura_numero',null)
 from ordenes o
 where exists(select 1 from jsonb_array_elements(coalesce(o.lineas,'[]'::jsonb)) l
   where coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text)
 and o.estado<>'entregado'
 order by o.created_at desc;
end $$;

-- Recepción no cambia precios de un coche ya creado, ni pisa costes que no recibe.
create or replace function public.panel_guardar_orden(p_sesion text,p_orden jsonb) returns public.ordenes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.ordenes; v_id uuid; v_base numeric; u record; v_mec public.empleados; v_iva numeric; v_total numeric;
 v_lineas jsonb; v_pagos jsonb; v_pagado numeric; v_cobro jsonb; v_estado text; v_linea jsonb; v_pago jsonb; v_parte numeric;
 v_antes public.ordenes;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'El mecánico solo actúa desde su pantalla de tareas'; end if;
 v_id=nullif(p_orden->>'id','')::uuid;
 if u.rol='recepcion' and v_id is not null then
   select * into v_antes from ordenes where id=v_id;
   if not found then raise exception 'Orden no encontrada'; end if;
   if jsonb_array_length(coalesce(p_orden->'lineas','[]'::jsonb)) <> jsonb_array_length(coalesce(v_antes.lineas,'[]'::jsonb))
      or exists (
        select 1
        from jsonb_array_elements(coalesce(p_orden->'lineas','[]'::jsonb)) with ordinality as n(l,ord)
        join jsonb_array_elements(coalesce(v_antes.lineas,'[]'::jsonb)) with ordinality as a(l,ord) using (ord)
        where round(coalesce((n.l->>'precio')::numeric,0),2) <> round(coalesce((a.l->>'precio')::numeric,0),2)
      ) then
     raise exception 'Recepción no puede cambiar precios. Pídeselo al jefe.';
   end if;
   -- Conserva costes y horas que recepción no debe ver ni reescribir.
   p_orden := jsonb_set(p_orden, '{piezas}', coalesce((
     select jsonb_agg(
       case when a.p is null then n.p - 'coste'
            else n.p || jsonb_build_object('coste', a.p->'coste', 'coste_con_iva', a.p->'coste_con_iva', 'iva_pct', a.p->'iva_pct') end
       order by n.ord)
     from jsonb_array_elements(coalesce(p_orden->'piezas','[]'::jsonb)) with ordinality as n(p,ord)
     left join jsonb_array_elements(coalesce(v_antes.piezas,'[]'::jsonb)) with ordinality as a(p,ord) using (ord)
   ), '[]'::jsonb));
   p_orden := jsonb_set(p_orden, '{datos}', coalesce(p_orden->'datos','{}'::jsonb)
     || jsonb_build_object('horas', v_antes.datos->'horas', 'coste_hora', v_antes.datos->'coste_hora'));
 end if;
 if coalesce(trim(p_orden->>'matricula'),'')='' then raise exception 'Pon la matrícula'; end if;
 v_lineas=coalesce(p_orden->'lineas','[]'::jsonb);
 if jsonb_typeof(v_lineas)<>'array' then raise exception 'Presupuesto no válido'; end if;
 v_base=0;
 for v_linea in select * from jsonb_array_elements(v_lineas) loop
   if coalesce((v_linea->>'precio')::numeric,0)<0 then raise exception 'Una línea no puede ser negativa'; end if;
   v_base=v_base+round(coalesce((v_linea->>'precio')::numeric,0),2);
 end loop;
 v_base=round(v_base,2); v_iva=round(v_base*0.21,2); v_total=round(v_base+v_iva,2);
 v_pagos=coalesce(p_orden->'pagos','[]'::jsonb); v_pagado=0;
 for v_pago in select * from jsonb_array_elements(v_pagos) loop
   if coalesce((v_pago->>'importe')::numeric,0)<=0 then raise exception 'Un cobro debe ser mayor que 0'; end if;
   v_pagado=v_pagado+round((v_pago->>'importe')::numeric,2);
 end loop;
 if round(v_pagado,2)>v_total then raise exception 'Lo cobrado pasa del total'; end if;
 v_cobro=coalesce(p_orden->'datos'->'cobro',null);
 if v_cobro is not null then
   if coalesce((v_cobro->>'aseguradora')::numeric,0)<0 or coalesce((v_cobro->>'franquicia')::numeric,0)<0 or coalesce((v_cobro->>'cliente')::numeric,0)<0 then
     raise exception 'El reparto no puede tener cantidades negativas'; end if;
   if round(coalesce((v_cobro->>'aseguradora')::numeric,0)+coalesce((v_cobro->>'franquicia')::numeric,0)+coalesce((v_cobro->>'cliente')::numeric,0),2)<>v_total then
     raise exception 'El reparto no cuadra con el total'; end if;
   for v_pago in select * from jsonb_array_elements(v_pagos) loop
     v_parte=coalesce((v_cobro->>(v_pago->>'de'))::numeric,0);
     if (select coalesce(sum(round((x->>'importe')::numeric,2)),0) from jsonb_array_elements(v_pagos) x where x->>'de'=v_pago->>'de')>v_parte then
       raise exception 'Ese cobro pasa de la parte de %',v_pago->>'de'; end if;
   end loop;
 end if;

 if coalesce((p_orden->'datos'->'seguro'->>'activo')::boolean,false) then
   if coalesce(p_orden->'datos'->'seguro'->>'estado','sin_enviar')
        not in ('sin_enviar','enviado','autorizado','rechazado')
     then raise exception 'Estado de seguro no válido'; end if;
   if v_cobro is null then raise exception 'Seguro activo sin reparto de cobro'; end if;
   if round(coalesce((p_orden->'datos'->'seguro'->>'importe_seguro')::numeric,0),2)
        <>round(coalesce((v_cobro->>'aseguradora')::numeric,0),2)
      or round(coalesce((p_orden->'datos'->'seguro'->>'franquicia')::numeric,0),2)
        <>round(coalesce((v_cobro->>'franquicia')::numeric,0),2)
     then raise exception 'El reparto del seguro no cuadra con el cobro'; end if;
 end if;

 select coalesce(jsonb_agg(
   case when coalesce(linea->>'asignado_id','')='' then linea-'asignado_id'-'asignado_nombre'
        else linea||jsonb_build_object('asignado_nombre',
          (select nombre from empleados where id=(linea->>'asignado_id')::uuid and activo and rol='mecanico'))
   end order by ord),'[]'::jsonb)
  into v_lineas
  from jsonb_array_elements(v_lineas) with ordinality as x(linea,ord);
 if exists(select 1 from jsonb_array_elements(v_lineas) linea
           where coalesce(linea->>'asignado_id','')<>'' and coalesce(linea->>'asignado_nombre','')='') then
   raise exception 'El mecánico asignado no existe o no está activo';
 end if;
 if coalesce(p_orden->'datos'->>'mecanico_id','')<>'' then
   select * into v_mec from empleados
    where id=(p_orden->'datos'->>'mecanico_id')::uuid and activo and rol='mecanico';
   if not found then raise exception 'El mecánico asignado no existe o no está activo'; end if;
   p_orden=jsonb_set(p_orden,'{datos,mecanico}',to_jsonb(v_mec.nombre));
 end if;
 v_estado=coalesce(p_orden->>'estado','recepcion');
 if v_estado not in ('recepcion','presupuesto_listo','aprobado','en_reparacion','esperando_pieza','listo','facturado','cobrado','entregado') then
   raise exception 'Estado no válido'; end if;
 if v_estado='cobrado' and round(v_pagado,2)<>v_total then raise exception 'No se puede marcar cobrado sin cobrar todo'; end if;
 v_id=nullif(p_orden->>'id','')::uuid;
 if v_id is null then
  if length(coalesce(p_orden->>'token',''))<32 then raise exception 'Link mágico no válido'; end if;
  insert into ordenes(token,taller,matricula,cliente,telefono,averia,foto_url,lineas,base,iva,total,estado,datos,historial,piezas,pagos,autorizacion,factura_numero)
  values(p_orden->>'token',coalesce(p_orden->>'taller','Taller Demo'),trim(p_orden->>'matricula'),p_orden->>'cliente',p_orden->>'telefono',p_orden->>'averia',nullif(p_orden->>'foto_url',''),
   v_lineas,v_base,v_iva,v_total,v_estado,coalesce(p_orden->'datos','{}'),coalesce(p_orden->'historial','[]'),coalesce(p_orden->'piezas','[]'),v_pagos,
   coalesce((p_orden->>'autorizacion')::boolean,false),nullif(p_orden->>'factura_numero',''))
  returning * into v;
 else
  update ordenes set matricula=trim(p_orden->>'matricula'),cliente=p_orden->>'cliente',telefono=p_orden->>'telefono',averia=p_orden->>'averia',
   foto_url=nullif(p_orden->>'foto_url',''),lineas=v_lineas,base=v_base,iva=v_iva,total=v_total,estado=v_estado,
   datos=coalesce(p_orden->'datos',datos),historial=coalesce(p_orden->'historial',historial),piezas=coalesce(p_orden->'piezas',piezas),
   pagos=v_pagos,autorizacion=coalesce((p_orden->>'autorizacion')::boolean,autorizacion),
   factura_numero=coalesce(nullif(p_orden->>'factura_numero',''),factura_numero),updated_at=now()
  where id=v_id returning * into v;
  if v.id is null then raise exception 'Orden no encontrada'; end if;
 end if;
 return v;
end $$;

-- Coste de pieza pasado a base. 0, vacío o negativo = coste que falta (null).
-- Si coste_con_iva es falso, el importe ya es base. Si es verdadero o no viene
-- marcado, se trata como con IVA (así se apuntan hoy los precios de proveedor)
-- y se quita el IVA de la pieza, 21 % si no hay otro porcentaje.
create or replace function public.coste_pieza_base(p jsonb) returns numeric
language plpgsql immutable as $$
declare v numeric; v_iva numeric;
begin
 v := nullif(p->>'coste','')::numeric;
 if v is null or v <= 0 then return null; end if;
 if coalesce((p->>'coste_con_iva')::boolean, true) is not true then return round(v, 2); end if;
 v_iva := coalesce(nullif(p->>'iva_pct','')::numeric, 21);
 if v_iva < 0 then v_iva := 21; end if;
 return round(v / (1 + v_iva/100), 2);
end $$;

create or replace function public.panel_historial_matricula(p_sesion text, p_matricula text, p_orden_id uuid default null) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_mat text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'Sin permiso'; end if;
 v_mat := upper(regexp_replace(coalesce(p_matricula,''), '[^A-Za-z0-9]', '', 'g'));
 return coalesce((
   select jsonb_agg(jsonb_build_object(
     'id', o.id,
     'estado', o.estado,
     'cerrada', true,
     'cuando', coalesce(o.datos->>'cerrado_at', o.created_at),
     'km', o.datos->>'km',
     'trabajo', coalesce(o.averia, ''),
     'lineas', coalesce((select jsonb_agg(l->>'concepto') from jsonb_array_elements(coalesce(o.lineas,'[]'::jsonb)) l), '[]'::jsonb),
     'base', case when u.rol='jefe' then o.base else null end,
     'total', case when u.rol='jefe' then o.total else null end
   ) order by o.created_at desc)
   from ordenes o
   where upper(regexp_replace(coalesce(o.matricula,''), '[^A-Za-z0-9]', '', 'g')) = v_mat
     and (p_orden_id is null or o.id <> p_orden_id)
     and (o.estado = 'entregado' or coalesce(o.datos->>'cerrado_at','') <> '')
 ), '[]'::jsonb);
end $$;

create or replace function public.panel_ajustar_presupuesto(p_sesion text, p_orden_id uuid, p_base numeric) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; v_base numeric; v_iva numeric; v_total numeric; v_lineas jsonb; v_delta numeric; v_i int;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'jefe' then raise exception 'Solo el jefe puede ajustar el presupuesto'; end if;
 if p_base is null or p_base < 0 then raise exception 'Pon el nuevo presupuesto sin IVA'; end if;
 select * into o from ordenes where id=p_orden_id for update;
 if not found then raise exception 'Coche no encontrado'; end if;
 if o.factura_numero is not null then raise exception 'Ya hay resumen emitido: el presupuesto no se cambia'; end if;
 v_base := round(p_base, 2);
 v_delta := v_base - round(coalesce(o.base,0), 2);
 v_lineas := coalesce(o.lineas, '[]'::jsonb);
 if jsonb_array_length(v_lineas)=0 then
   v_lineas := jsonb_build_array(jsonb_build_object('concepto', coalesce(nullif(o.averia,''),'Trabajo'), 'precio', v_base, 'aprobada', false, 'requiere_aprobacion', true, 'estado_tarea', 'pendiente'));
 else
   v_i := jsonb_array_length(v_lineas) - 1;
   v_lineas := jsonb_set(v_lineas, array[v_i::text, 'precio'], to_jsonb(round(coalesce((v_lineas->v_i->>'precio')::numeric,0) + v_delta, 2)));
   if (v_lineas->v_i->>'precio')::numeric < 0 then raise exception 'El ajuste dejaría una línea negativa. Reparte el cambio a mano.'; end if;
 end if;
 select coalesce(jsonb_agg(l || jsonb_build_object('aprobada', false, 'requiere_aprobacion', true) order by ord), '[]'::jsonb)
   into v_lineas
   from jsonb_array_elements(v_lineas) with ordinality as x(l, ord);
 v_iva := round(v_base * 0.21, 2);
 v_total := round(v_base + v_iva, 2);
 update ordenes set
   lineas = v_lineas,
   base = v_base,
   iva = v_iva,
   total = v_total,
   estado = 'presupuesto_listo',
   aprobado_cliente = false,
   aprobado_at = null,
   historial = coalesce(historial, '[]'::jsonb) || jsonb_build_array(jsonb_build_object(
     'cuando', now(),
     'quien', u.nombre,
     'que', 'Presupuesto ajustado: ' || trim(to_char(o.base, '9999990.00')) || ' → ' || trim(to_char(v_base, '9999990.00')) || ' sin IVA',
     'porque', 'Vuelve a esperar la aprobación del cliente'
   )),
   updated_at = now()
 where id = o.id
 returning * into o;
 return to_jsonb(o);
end $$;

grant execute on function public.taller_estado() to anon, authenticated;
grant execute on function public.panel_sesion(text) to anon, authenticated;
grant execute on function public.panel_listar(text) to anon, authenticated;
grant execute on function public.panel_guardar_orden(text, jsonb) to anon, authenticated;
grant execute on function public.panel_historial_matricula(text, text, uuid) to anon, authenticated;
grant execute on function public.coste_pieza_base(jsonb) to anon, authenticated;
grant execute on function public.panel_ajustar_presupuesto(text, uuid, numeric) to anon, authenticated;
revoke all on function public.orden_sin_costes(public.ordenes) from public, anon, authenticated;

commit;
