-- ============================================================
-- Asentra v59 (2026-12-25) · auditoría Grok v58
-- Pegar DESPUÉS de v45-v58 (o usar paquete sql-v45-v59.sql).
-- Idempotente. No cambia el PIN actual de nadie.
-- 1) panel_validar_pin_jefe con límite de intentos.
-- 2) Una fecha de autorización enviada por el móvil ya no aprueba
--    una línea nueva o con precio cambiado: solo aprueba el
--    servidor (enlace cliente o panel_aprobar_presencial).
-- 3) Borrar una línea no desaprueba la siguiente (empareja por
--    contenido, no por posición).
-- 4) Marcar tarea hecha con resumen emitido ya no da error.
-- 5) Aviso correo: un solo envío reclamado, sin exponer correo.
-- ============================================================
begin;

create table if not exists public.pin_intentos_v58(
 clave text primary key, intentos int not null default 0,
 ventana_inicio timestamptz not null default now(),
 bloqueado_hasta timestamptz,
 actualizado_at timestamptz not null default now());
revoke all on public.pin_intentos_v58 from anon,authenticated;

-- ---------- 1) PIN jefe: límite por sesión + IP + total ----------
create or replace function public.panel_validar_pin_jefe(p_sesion text,p_pin text)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; c public.taller_config; e public.empleados;
 v_ip text; v_sesion text; v_nombre text; v_total_bloqueado boolean;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 v_ip=split_part(coalesce(
   (nullif(current_setting('request.headers',true),'')::jsonb->>'x-forwarded-for'),''),
   ',',1);
 v_sesion='jefe-sesion:'||encode(digest(coalesce(p_sesion,''),'sha256'),'hex');
 if pin_clave_bloqueada(v_sesion)
    or (v_ip<>'' and pin_clave_bloqueada('jefe-ip:'||v_ip)) then
   return jsonb_build_object('ok',false,
     'error','Demasiados intentos de PIN del jefe. Espera unos minutos.');
 end if;
 v_total_bloqueado=pin_clave_bloqueada('jefe-total');
 if coalesce(p_pin,'') ~ '^[0-9]{4,8}$' then
   select * into c from taller_config where id=1;
   if c.pin_hash is not null
      and c.pin_hash=encode(digest(p_pin,'sha256'),'hex') then
     v_nombre='Jefe';
   else
     select * into e from empleados
      where activo and rol='jefe'
        and pin_busqueda=encode(digest(p_pin,'sha256'),'hex')
        and pin_hash=crypt(p_pin,pin_hash) limit 1;
     if found then v_nombre=e.nombre; end if;
   end if;
 end if;
 if v_nombre is not null then
   delete from pin_intentos_v58 where clave=v_sesion;
   return jsonb_build_object('ok',true,'nombre',v_nombre);
 end if;
 perform pin_registrar_fallo(v_sesion,5,interval '10 minutes',interval '5 minutes');
 if v_ip<>'' then
   perform pin_registrar_fallo('jefe-ip:'||v_ip,5,interval '10 minutes',interval '5 minutes');
 end if;
 perform pin_registrar_fallo('jefe-total',30,interval '10 minutes',interval '5 minutes');
 if v_total_bloqueado then
   return jsonb_build_object('ok',false,
     'error','Demasiados intentos de PIN del jefe. Espera unos minutos.');
 end if;
 return jsonb_build_object('ok',false,'error','Ese PIN no es de un jefe');
end $$;
grant execute on function public.panel_validar_pin_jefe(text,text)
 to anon,authenticated;

-- ---------- 2) Aprobación presencial la sella el servidor ----------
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
   if not coalesce((v_jefe->>'ok')::boolean,false) then
     raise exception '%',coalesce(v_jefe->>'error','Ese PIN no es de un jefe'); end if;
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

-- ---------- 3+4) Trigger: contenido, no posición; tarea hecha ok ----------
create or replace function public.ordenes_proteger_v59() returns trigger
language plpgsql set search_path=public,extensions as $$
declare
 v_lineas jsonb; l jsonb; i int; j int; v_evidencia boolean;
 v_usadas int[]; v_match boolean;
 v_snap_old jsonb; v_snap_new jsonb; v_hist_old jsonb; v_hist_new jsonb;
 v_old_sin_estado jsonb; v_new_sin_estado jsonb;
begin
 if tg_op='UPDATE' and coalesce(old.factura_numero,'')<>'' then
   -- Con resumen emitido solo puede cambiar el avance de la tarea
   -- (estado/horas/asignado), nunca concepto, precio ni aprobación.
   select coalesce(jsonb_agg(x - 'estado_tarea' - 'iniciada_at'
       - 'terminada_at' - 'pausada_at' - 'asignado_id' - 'asignado_nombre'
       order by ord),'[]'::jsonb) into v_old_sin_estado
    from jsonb_array_elements(coalesce(old.lineas,'[]'::jsonb))
      with ordinality as t(x,ord);
   select coalesce(jsonb_agg(x - 'estado_tarea' - 'iniciada_at'
       - 'terminada_at' - 'pausada_at' - 'asignado_id' - 'asignado_nombre'
       order by ord),'[]'::jsonb) into v_new_sin_estado
    from jsonb_array_elements(coalesce(new.lineas,'[]'::jsonb))
      with ordinality as t(x,ord);
   if v_new_sin_estado is distinct from v_old_sin_estado then
     raise exception 'Ya hay resumen emitido (%): el presupuesto no se cambia',
       old.factura_numero;
   end if;
 end if;

 -- Solo el servidor aprueba en un coche que ya existe. Una fecha de
 -- autorización que mande el móvil no vale como evidencia.
 v_evidencia :=
   coalesce(current_setting('asentra.aprobacion_servidor',true),'')='1';
 if tg_op='INSERT' then
   -- Coche nuevo con firma en recepción: no hay precio anterior que
   -- proteger; la fecha sola, sin firma ni autorización, no aprueba.
   v_evidencia := v_evidencia
     or coalesce((new.autorizacion)::boolean,false)
     or coalesce(new.datos->>'firma','') like 'data:image/%'
     or coalesce(new.datos->'aprobacion_presencial'->>'firma','') like 'data:image/%';
 end if;

 v_lineas='[]'::jsonb; v_usadas='{}'::int[];
 for l in select * from jsonb_array_elements(coalesce(new.lineas,'[]'::jsonb)) loop
   if coalesce((l->>'aprobada')::boolean,false)
      and not coalesce((l->>'requiere_aprobacion')::boolean,false) then
     v_match:=false;
     if tg_op='UPDATE' then
       -- Empareja con una línea aprobada anterior igual en concepto y
       -- precio, sin reusarla: borrar la primera no desaprueba la
       -- siguiente, y subir el precio no encuentra pareja.
       for j in 0..greatest(jsonb_array_length(coalesce(old.lineas,'[]'::jsonb))-1,-1) loop
         if j = any(v_usadas) then continue; end if;
         if coalesce((old.lineas->j->>'aprobada')::boolean,false)
            and not coalesce((old.lineas->j->>'requiere_aprobacion')::boolean,false)
            and coalesce(old.lineas->j->>'concepto','')=coalesce(l->>'concepto','')
            and round(coalesce((old.lineas->j->>'precio')::numeric,0),2)
                =round(coalesce((l->>'precio')::numeric,0),2)
            and (coalesce(old.lineas->j->>'id','')=''
                 or coalesce(l->>'id','')=''
                 or old.lineas->j->>'id'=l->>'id') then
           v_usadas:=v_usadas||j; v_match:=true; exit;
         end if;
       end loop;
     end if;
     if not v_match and not v_evidencia then
       l := l||jsonb_build_object('aprobada',false,'requiere_aprobacion',true)
            -'aprobada_por'-'aprobada_at'-'aprobada_evidencia';
     end if;
   end if;
   v_lineas := v_lineas||jsonb_build_array(l);
 end loop;
 new.lineas := v_lineas;
 if exists(select 1 from jsonb_array_elements(v_lineas) x
           where coalesce((x->>'requiere_aprobacion')::boolean,false)) then
   new.aprobado_cliente := false;
 end if;

 if tg_op='UPDATE' then
   v_snap_old:=coalesce(old.datos->'aprobaciones_snapshot','[]'::jsonb);
   v_snap_new:=coalesce(new.datos->'aprobaciones_snapshot','[]'::jsonb);
   if jsonb_array_length(v_snap_new)<jsonb_array_length(v_snap_old)
      or (jsonb_array_length(v_snap_old)>0
          and (select jsonb_agg(x order by ord)
               from jsonb_array_elements(v_snap_new) with ordinality as t(x,ord)
               where ord<=jsonb_array_length(v_snap_old)) is distinct from v_snap_old) then
     new.datos:=coalesce(new.datos,'{}'::jsonb)
       ||jsonb_build_object('aprobaciones_snapshot',v_snap_old);
   end if;
   v_hist_old:=coalesce(old.historial,'[]'::jsonb);
   v_hist_new:=coalesce(new.historial,'[]'::jsonb);
   if jsonb_array_length(v_hist_new)<jsonb_array_length(v_hist_old)
      or (jsonb_array_length(v_hist_old)>0
          and (select jsonb_agg(x order by ord)
               from jsonb_array_elements(v_hist_new) with ordinality as t(x,ord)
               where ord<=jsonb_array_length(v_hist_old)) is distinct from v_hist_old) then
     new.historial:=v_hist_old||coalesce(
       (select jsonb_agg(x order by ord)
        from jsonb_array_elements(v_hist_new) with ordinality as t(x,ord)
        where not exists(select 1 from jsonb_array_elements(v_hist_old) y
                         where y=x)),'[]'::jsonb);
   end if;
 end if;
 return new;
end $$;
drop trigger if exists ordenes_proteger_v54 on public.ordenes;
drop trigger if exists ordenes_proteger_v58 on public.ordenes;
drop trigger if exists ordenes_proteger_v59 on public.ordenes;
create trigger ordenes_proteger_v59 before insert or update on public.ordenes
 for each row execute function public.ordenes_proteger_v59();

-- ---------- 5) Aviso correo: reclamar una vez, sin correo ----------
-- El destino vive solo en el servidor de la API (AVISO_CORREO_JEFE);
-- ninguna RPC devuelve el correo del jefe a quien tenga el enlace.
drop function if exists public.aviso_aprobacion_datos(text);
create or replace function public.aviso_aprobacion_reclamar(p_token text)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare o public.ordenes; c public.taller_config;
begin
 select * into o from ordenes where token = p_token for update;
 if not found or not o.aprobado_cliente
    or coalesce(o.datos->'aviso_jefe'->>'tipo','')<>'aprobado'
    or coalesce(o.datos->'aviso_jefe'->>'correo_enviado_at','')<>''
    or nullif(o.datos->'aviso_jefe'->>'correo_reclamado_at','')::timestamptz
       > now()-interval '10 minutes' then
   return jsonb_build_object('reclamado',false);
 end if;
 select * into c from taller_config where id=1;
 update ordenes set datos=coalesce(datos,'{}'::jsonb)||jsonb_build_object(
   'aviso_jefe',coalesce(datos->'aviso_jefe','{}'::jsonb)
     ||jsonb_build_object('correo_reclamado_at',now())),
  updated_at=now() where id=o.id;
 return jsonb_build_object('reclamado',true,
   'taller',case when c.nombre is null or c.nombre='Taller Demo'
                 then 'Tu taller' else c.nombre end,
   'matricula',o.matricula,'cliente',o.cliente,'total',o.total,
   'aprobado_at',o.aprobado_at);
end $$;
create or replace function public.aviso_aprobacion_confirmar(p_token text)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare o public.ordenes;
begin
 select * into o from ordenes where token = p_token for update;
 if not found
    or coalesce(o.datos->'aviso_jefe'->>'correo_enviado_at','')<>''
    or coalesce(o.datos->'aviso_jefe'->>'correo_reclamado_at','')='' then
   return jsonb_build_object('ok',false);
 end if;
 update ordenes set datos=coalesce(datos,'{}'::jsonb)||jsonb_build_object(
   'aviso_jefe',coalesce(datos->'aviso_jefe','{}'::jsonb)
     ||jsonb_build_object('correo_enviado_at',now())),
  updated_at=now() where id=o.id;
 return jsonb_build_object('ok',true);
end $$;
grant execute on function public.aviso_aprobacion_reclamar(text),
 public.aviso_aprobacion_confirmar(text) to anon,authenticated;

commit;
