-- ============================================================
-- Asentra v58 (2026-12-24) · auditoría Grok v57
-- LISTO PARA PEGAR en Supabase SQL Editor DESPUÉS de v45-v54 y v57.
-- NO aplicado desde Muse (sin conector Supabase autorizado).
-- Idempotente. No cambia el PIN actual de nadie: el mínimo de 6
-- dígitos solo se exige al CAMBIAR/crear un PIN nuevo.
-- ============================================================
begin;

-- ---------- 1) Rate limit PIN: dispositivo + IP + total ----------
create table if not exists public.pin_intentos_v58(
 clave text primary key, intentos int not null default 0,
 ventana_inicio timestamptz not null default now(),
 bloqueado_hasta timestamptz,
 actualizado_at timestamptz not null default now());
revoke all on public.pin_intentos_v58 from anon,authenticated;

create or replace function public.pin_clave_bloqueada(p_clave text)
returns boolean language sql stable set search_path=public,extensions as $$
 select coalesce((select bloqueado_hasta>now() from pin_intentos_v58
  where clave=p_clave),false);
$$;
revoke execute on function public.pin_clave_bloqueada(text) from public,anon,authenticated;

create or replace function public.pin_registrar_fallo(
 p_clave text,p_max int,p_ventana interval,p_bloqueo interval)
returns void language plpgsql set search_path=public,extensions as $$
begin
 insert into pin_intentos_v58(clave,intentos,ventana_inicio,actualizado_at)
 values(p_clave,1,now(),now())
 on conflict(clave) do update set
  intentos=case when pin_intentos_v58.ventana_inicio<now()-p_ventana
                then 1 else pin_intentos_v58.intentos+1 end,
  ventana_inicio=case when pin_intentos_v58.ventana_inicio<now()-p_ventana
                then now() else pin_intentos_v58.ventana_inicio end,
  bloqueado_hasta=case
    when (case when pin_intentos_v58.ventana_inicio<now()-p_ventana
               then 1 else pin_intentos_v58.intentos+1 end)>=p_max
    then now()+p_bloqueo else pin_intentos_v58.bloqueado_hasta end,
  actualizado_at=now();
end $$;
revoke execute on function public.pin_registrar_fallo(text,int,interval,interval)
 from public,anon,authenticated;

-- Login con dispositivo (id aleatorio del móvil, no personal) + IP de
-- la petición (x-forwarded-for de Supabase) + contador total.
-- Bloqueo duro por dispositivo/IP (5 fallos/10 min -> 5 min). El total
-- (30 fallos/10 min) bloquea intentos ERRÓNEOS nuevos, pero un PIN
-- correcto sigue entrando: así un atacante no deja fuera al dueño.
drop function if exists public.taller_login(text);
create or replace function public.taller_login(p_pin text,p_dispositivo text default '')
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare v_token text; e public.empleados; v_es_jefe boolean;
 v_ip text; v_disp text; v_total_bloqueado boolean;
begin
 v_ip=split_part(coalesce(
   (nullif(current_setting('request.headers',true),'')::jsonb->>'x-forwarded-for'),''),
   ',',1);
 v_disp=left(regexp_replace(coalesce(p_dispositivo,''),'[^A-Za-z0-9_-]','','g'),64);
 if (v_disp<>'' and pin_clave_bloqueada('disp:'||v_disp))
    or (v_ip<>'' and pin_clave_bloqueada('ip:'||v_ip)) then
   return jsonb_build_object('error','Demasiados intentos. Espera unos minutos.');
 end if;
 v_total_bloqueado=pin_clave_bloqueada('total');
 select exists(select 1 from taller_config where id=1
   and pin_hash=encode(digest(coalesce(p_pin,''),'sha256'),'hex')) into v_es_jefe;
 if not v_es_jefe then
   select * into e from empleados
    where activo and pin_busqueda=encode(digest(coalesce(p_pin,''),'sha256'),'hex')
      and pin_hash=crypt(coalesce(p_pin,''),pin_hash)
    limit 1;
 end if;
 if not v_es_jefe and e.id is null then
   if v_disp<>'' then perform pin_registrar_fallo('disp:'||v_disp,5,interval '10 minutes',interval '5 minutes'); end if;
   if v_ip<>'' then perform pin_registrar_fallo('ip:'||v_ip,5,interval '10 minutes',interval '5 minutes'); end if;
   perform pin_registrar_fallo('total',30,interval '10 minutes',interval '5 minutes');
   if v_total_bloqueado then
     return jsonb_build_object('error','Demasiados intentos en el taller. Espera unos minutos.');
   end if;
   return jsonb_build_object('error','PIN incorrecto');
 end if;
 if v_disp<>'' then delete from pin_intentos_v58 where clave='disp:'||v_disp; end if;
 v_token=encode(gen_random_bytes(32),'hex');
 if v_es_jefe then
   insert into sesiones_taller(token) values(v_token);
   delete from sesiones_taller where expira<now();
   return jsonb_build_object('sesion',v_token,'usuario',
     jsonb_build_object('id',null,'nombre','Jefe','rol','jefe','es_pin_jefe',true));
 else
   insert into sesiones_taller(token,empleado_id,empleado_nombre,empleado_rol)
   values(v_token,e.id,e.nombre,e.rol);
   delete from sesiones_taller where expira<now();
   return jsonb_build_object('sesion',v_token,'usuario',
     jsonb_build_object('id',e.id,'nombre',e.nombre,'rol',e.rol,'es_pin_jefe',false));
 end if;
end $$;
grant execute on function public.taller_login(text,text) to anon,authenticated;

-- PIN nuevo: mínimo 6 dígitos (el actual no se toca).
create or replace function public.taller_cambiar_pin(p_sesion text,p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_busqueda text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if not u.es_pin_jefe then raise exception 'Solo el PIN del jefe puede cambiar el PIN general'; end if;
 if coalesce(p_pin,'') !~ '^[0-9]{6,8}$' then raise exception 'PIN nuevo de 6 a 8 dígitos, solo números'; end if;
 v_busqueda=encode(digest(p_pin,'sha256'),'hex');
 if exists(select 1 from empleados where activo and pin_busqueda=v_busqueda) then
   raise exception 'Ese PIN ya lo usa un empleado: pon otro distinto';
 end if;
 update taller_config set pin_hash=v_busqueda,pin_intentos=0,pin_bloqueado_hasta=null,updated_at=now() where id=1;
 delete from sesiones_taller where empleado_id is null and token <> p_sesion;
 return jsonb_build_object('ok',true);
end $$;

create or replace function public.empleado_cambiar_mi_pin(p_sesion text,p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_busqueda text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.empleado_id is null then raise exception 'El PIN del jefe se cambia en Ajustes'; end if;
 if coalesce(p_pin,'') !~ '^[0-9]{6,8}$' then raise exception 'PIN nuevo de 6 a 8 dígitos, solo números'; end if;
 v_busqueda=encode(digest(p_pin,'sha256'),'hex');
 if exists(select 1 from taller_config where id=1 and pin_hash=v_busqueda) then
   raise exception 'Ese PIN ya es el del jefe: pon otro distinto';
 end if;
 if exists(select 1 from empleados where activo and pin_busqueda=v_busqueda and id<>u.empleado_id) then
   raise exception 'Ese PIN ya lo usa otro empleado';
 end if;
 update empleados set pin_hash=crypt(p_pin,gen_salt('bf',6)),pin_busqueda=v_busqueda,updated_at=now()
  where id=u.empleado_id;
 delete from sesiones_taller where empleado_id=u.empleado_id and token <> p_sesion;
 return jsonb_build_object('ok',true);
end $$;
grant execute on function public.taller_cambiar_pin(text,text),
 public.empleado_cambiar_mi_pin(text,text) to anon,authenticated;

-- ---------- 2) panel_listar: paréntesis en union all ----------
create or replace function public.panel_listar(p_sesion text) returns setof jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'mecanico' then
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
grant execute on function public.panel_listar(text) to anon,authenticated;

-- ---------- 3) Aprobar desde enlace: línea nueva, pieza, sin líneas ----------
-- cliente_aprobar / cliente_aprobar_tarea de v57 ya aprueban líneas con
-- requiere_aprobacion o sin marca aprobada, también si aprobado_cliente
-- ya era true (trabajo añadido después). Aquí se redefinen iguales pero
-- con token correcto y aviso al jefe pendiente en datos.
create or replace function public.cliente_aprobar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; o public.ordenes; v_nuevas jsonb;
begin
 select * into o from ordenes where token = p_token for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if public.cliente_enlace_caducado(o) then raise exception 'Enlace caducado: pide al taller que te lo renueve'; end if;
 if o.estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 select coalesce(jsonb_agg(l),'[]'::jsonb) into v_nuevas
  from jsonb_array_elements(coalesce(o.lineas,'[]'::jsonb)) l
  where coalesce((l->>'requiere_aprobacion')::boolean,false)
     or not coalesce((l->>'aprobada')::boolean,false);
 if jsonb_array_length(v_nuevas)=0 and o.aprobado_cliente then
   select cliente_ver(p_token) into v; return v; end if;
 perform set_config('asentra.aprobacion_servidor','1',true);
 update ordenes set aprobado_cliente=true,aprobado_at=now(),
  estado=case when estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  datos=(datos-'rechazado_at')||jsonb_build_object(
    'aprobaciones_snapshot',
      coalesce(datos->'aprobaciones_snapshot','[]'::jsonb)
      ||jsonb_build_array(snapshot_aprobacion(v_nuevas,'Cliente desde su enlace')),
    'aviso_jefe',jsonb_build_object('tipo','aprobado','cuando',now(),'visto',false)),
  lineas=coalesce((select jsonb_agg(l||jsonb_build_object(
      'aprobada',true,'requiere_aprobacion',false,
      'aprobada_por','Cliente','aprobada_at',now()))
    from jsonb_array_elements(lineas) l),'[]'::jsonb),
  historial=historial||jsonb_build_array(jsonb_build_object(
    'cuando',now(),'quien','Cliente','que','Aprobó el presupuesto',
    'porque','Link mágico · copia guardada')),
  updated_at=now() where id=o.id;
 select cliente_ver(p_token) into v; return v;
end $$;

create or replace function public.cliente_aprobar_tarea(p_token text,p_indice int) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; o public.ordenes; v_lineas jsonb; v_concepto text; v_todas boolean;
begin
 select * into o from ordenes where token = p_token for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if public.cliente_enlace_caducado(o) then raise exception 'Enlace caducado: pide al taller que te lo renueve'; end if;
 if o.estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 v_lineas=coalesce(o.lineas,'[]'::jsonb);
 if p_indice is null or p_indice<0 or p_indice>=jsonb_array_length(v_lineas) then
   raise exception 'Tarea no encontrada'; end if;
 v_concepto=coalesce(v_lineas->p_indice->>'concepto','tarea');
 if coalesce((v_lineas->p_indice->>'aprobada')::boolean,false)
    and not coalesce((v_lineas->p_indice->>'requiere_aprobacion')::boolean,false) then
   select cliente_ver(p_token) into v; return v; end if;
 v_lineas=jsonb_set(v_lineas,array[p_indice::text],
   (v_lineas->p_indice)||jsonb_build_object(
     'aprobada',true,'requiere_aprobacion',false,
     'aprobada_por','Cliente','aprobada_at',now()));
 select not exists(select 1 from jsonb_array_elements(v_lineas) l
   where coalesce((l->>'requiere_aprobacion')::boolean,false)
      or not coalesce((l->>'aprobada')::boolean,false)) into v_todas;
 perform set_config('asentra.aprobacion_servidor','1',true);
 update ordenes set lineas=v_lineas,aprobado_cliente=v_todas,
  aprobado_at=case when v_todas then now() else aprobado_at end,
  estado=case when v_todas and estado in ('recepcion','presupuesto_listo')
              then 'aprobado' else estado end,
  datos=(datos-'rechazado_at')||jsonb_build_object(
    'aprobaciones_snapshot',
      coalesce(datos->'aprobaciones_snapshot','[]'::jsonb)
      ||jsonb_build_array(snapshot_aprobacion(
           jsonb_build_array(v_lineas->p_indice),'Cliente desde su enlace')),
    'aviso_jefe',jsonb_build_object('tipo','aprobado','cuando',now(),'visto',false)),
  historial=historial||jsonb_build_array(jsonb_build_object(
    'cuando',now(),'quien','Cliente',
    'que','Aprobó solo esta tarea: '||v_concepto,
    'porque','Link mágico · copia guardada')),
  updated_at=now() where id=o.id;
 select cliente_ver(p_token) into v; return v;
end $$;
grant execute on function public.cliente_aprobar(text),
 public.cliente_aprobar_tarea(text,int) to anon,authenticated;

-- Datos para aviso correo al jefe (solo si lo configuró en Ajustes).
-- Lo llama /api/aviso-aprobacion tras aprobar; sin correo configurado
-- devuelve null y no se envía nada.
create or replace function public.aviso_aprobacion_datos(p_token text)
returns jsonb language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
   'correo_jefe',nullif(c.modulos->'comercial'->>'correo_jefe',''),
   'taller',case when c.nombre is null or c.nombre='Taller Demo'
                 then 'Tu taller' else c.nombre end,
   'matricula',o.matricula,'cliente',o.cliente,'total',o.total,
   'aprobado_at',o.aprobado_at)
 from ordenes o cross join taller_config c
 where o.token = p_token and c.id=1 and o.aprobado_cliente;
$$;
grant execute on function public.aviso_aprobacion_datos(text) to anon,authenticated;

-- ---------- 4) Servidor no se fía del móvil ----------
-- Trigger: línea nueva o con concepto/precio cambiado pierde la
-- aprobación (requiere_aprobacion=true) salvo evidencia presencial
-- nueva (firma/PIN jefe con fecha posterior a la guardada).
-- Snapshot e historial: solo append; lo anterior no se reescribe.
create or replace function public.ordenes_proteger_v58() returns trigger
language plpgsql set search_path=public,extensions as $$
declare
 v_lineas jsonb; l jsonb; vieja jsonb; i int; v_evidencia boolean;
 v_snap_old jsonb; v_snap_new jsonb; v_hist_old jsonb; v_hist_new jsonb;
begin
 if tg_op='UPDATE' and old.factura_numero is not null and old.factura_numero<>''
    and new.lineas is distinct from old.lineas then
   raise exception 'Ya hay resumen emitido (%): el presupuesto no se cambia',old.factura_numero;
 end if;

 -- Evidencia presencial nueva en este guardado
 v_evidencia :=
   coalesce(current_setting('asentra.aprobacion_servidor',true),'')='1'
   or coalesce(new.datos->'aprobacion_presencial'->>'cuando','')
     > coalesce(old.datos->'aprobacion_presencial'->>'cuando','')
   or coalesce(new.datos->'autorizacion_evidencia'->>'cuando','')
     > coalesce(old.datos->'autorizacion_evidencia'->>'cuando','');

 if tg_op='INSERT' then
   v_evidencia := coalesce((new.autorizacion)::boolean,false)
     or coalesce(new.datos->>'firma','') like 'data:image/%'
     or coalesce(new.datos->'aprobacion_presencial'->>'cuando','')<>'';
 end if;

 v_lineas='[]'::jsonb; i=0;
 for l in select * from jsonb_array_elements(coalesce(new.lineas,'[]'::jsonb)) loop
   vieja := case when tg_op='UPDATE' then old.lineas->i else null end;
   if coalesce((l->>'aprobada')::boolean,false)
      and not coalesce((l->>'requiere_aprobacion')::boolean,false) then
     if vieja is not null
        and coalesce((vieja->>'aprobada')::boolean,false)
        and not coalesce((vieja->>'requiere_aprobacion')::boolean,false)
        and coalesce(vieja->>'concepto','')=coalesce(l->>'concepto','')
        and round(coalesce((vieja->>'precio')::numeric,0),2)
            =round(coalesce((l->>'precio')::numeric,0),2) then
       null; -- misma línea aprobada: se queda
     elsif v_evidencia then
       null; -- aprobación presencial con evidencia nueva
     else
       l := l||jsonb_build_object('aprobada',false,'requiere_aprobacion',true)
            -'aprobada_por'-'aprobada_at';
     end if;
   end if;
   v_lineas := v_lineas||jsonb_build_array(l); i:=i+1;
 end loop;
 new.lineas := v_lineas;
 if exists(select 1 from jsonb_array_elements(v_lineas) x
           where coalesce((x->>'requiere_aprobacion')::boolean,false)) then
   new.aprobado_cliente := false;
 end if;

 if tg_op='UPDATE' then
   -- Snapshot: prefijo intacto o se restaura el anterior (append-only)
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
   -- Historial: prefijo intacto o se restaura + entradas nuevas al final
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
create trigger ordenes_proteger_v58 before insert or update on public.ordenes
 for each row execute function public.ordenes_proteger_v58();

-- Nombre interno: nada de Taller Demo en coches nuevos
update public.taller_config set nombre='Tu taller'
 where id=1 and nombre='Taller Demo';
update public.ordenes set taller='Tu taller' where taller='Taller Demo';

-- empleado_guardar: PIN nuevo mínimo 6 dígitos
create or replace function public.empleado_guardar(
 p_sesion text,p_id uuid default null,p_nombre text default '',
 p_rol text default 'mecanico',p_pin text default '',p_activo boolean default true)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; e public.empleados; v_busqueda text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'jefe' then raise exception 'Solo el jefe puede gestionar usuarios'; end if;
 if coalesce(trim(p_nombre),'')='' then raise exception 'Pon el nombre del empleado'; end if;
 if p_rol not in ('jefe','recepcion','mecanico') then raise exception 'Rol no válido'; end if;
 if p_id is not null then
   select * into e from empleados where id=p_id;
   if not found then raise exception 'Empleado no encontrado'; end if;
   if u.empleado_id=p_id and (not coalesce(p_activo,true) or p_rol<>'jefe') then
     raise exception 'No puedes desactivarte ni quitarte el rol de jefe';
   end if;
 end if;
 if p_id is null and coalesce(p_pin,'')='' then raise exception 'Pon un PIN para el empleado'; end if;
 if coalesce(p_pin,'')<>'' then
   if p_pin !~ '^[0-9]{6,8}$' then raise exception 'PIN nuevo de 6 a 8 dígitos, solo números'; end if;
   v_busqueda=encode(digest(p_pin,'sha256'),'hex');
   if exists(select 1 from taller_config where id=1 and pin_hash=v_busqueda) then
     raise exception 'Ese PIN ya es el del jefe: pon otro distinto';
   end if;
   if exists(select 1 from empleados where activo and pin_busqueda=v_busqueda
             and (p_id is null or id<>p_id)) then
     raise exception 'Ese PIN ya lo usa otro empleado';
   end if;
 end if;
 if p_id is null then
   insert into empleados(nombre,rol,pin_hash,pin_busqueda,activo)
   values(trim(p_nombre),p_rol,crypt(p_pin,gen_salt('bf',6)),v_busqueda,coalesce(p_activo,true))
   returning * into e;
 else
   update empleados set nombre=trim(p_nombre),rol=p_rol,activo=coalesce(p_activo,true),
     pin_hash=case when coalesce(p_pin,'')<>'' then crypt(p_pin,gen_salt('bf',6)) else pin_hash end,
     pin_busqueda=case when coalesce(p_pin,'')<>'' then v_busqueda else pin_busqueda end,
     updated_at=now()
   where id=p_id returning * into e;
   -- Si cambia PIN, rol o se desactiva, sus sesiones viejas dejan de valer.
   if coalesce(p_pin,'')<>'' or not e.activo then
     delete from sesiones_taller where empleado_id=e.id;
   else
     update sesiones_taller set empleado_nombre=e.nombre,empleado_rol=e.rol
      where empleado_id=e.id;
   end if;
 end if;
 return jsonb_build_object('id',e.id,'nombre',e.nombre,'rol',e.rol,'activo',e.activo);
end $$;
grant execute on function public.empleado_guardar(text,uuid,text,text,text,boolean) to anon,authenticated;

commit;
