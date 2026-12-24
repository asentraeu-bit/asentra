-- ============================================================
-- Asentra v61 (2026-12-25) · auditoría Grok v60
-- Pegar DESPUÉS de v45-v60 (o usar paquete sql-v45-v61.sql).
-- Idempotente. No cambia el PIN actual de nadie.
-- 1) El empleado ya NO elige ni cambia su PIN: lo asigna solo
--    quien entra con el PIN general del jefe, en Equipo.
--    empleado_cambiar_mi_pin era un oráculo: con sesión de
--    recepción/mecánico se probaban PIN sin límite y la
--    respuesta «Ese PIN ya es el del jefe» revelaba el PIN
--    general. La función se elimina, no solo se revoca.
-- 2) Otra puerta del mismo tipo: empleado_guardar y
--    empleados_listar aceptaban a un empleado con rol jefe,
--    que podía probar PIN al asignarlos y notar la colisión
--    con el PIN general sin límite. Ahora Equipo exige el
--    PIN general (es_pin_jefe), igual que cambiarlo.
-- 3) Colisiones con mensaje genérico («no está disponible»):
--    ni siquiera el jefe general distingue si el PIN choca
--    con el general o con el de un empleado.
-- 4) taller_crear_pin (alta inicial) exige 6-8 dígitos.
-- Auditoría de oráculos PIN (v61): taller_login y
-- panel_validar_pin_jefe (y sus llamantes panel_aprobar_
-- presencial / panel_tarea_excepcion_jefe) ya tienen límite
-- de intentos v58-v60; taller_cambiar_pin exige PIN general;
-- taller_crear_pin responde igual exista o no el PIN que se
-- pruebe; tablas de PIN sin acceso anon/authenticated y
-- ayudantes internos revocados. No queda otra función que
-- compare un PIN candidato con el del jefe o de empleados.
-- ============================================================
begin;

-- ---------- 1) Fuera el oráculo: el empleado no elige PIN ----------
drop function if exists public.empleado_cambiar_mi_pin(text,text);

-- ---------- 2) Equipo solo con el PIN general del jefe ----------
create or replace function public.empleados_listar(p_sesion text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if not u.es_pin_jefe then
   raise exception 'Solo quien entra con el PIN general del jefe puede ver el equipo'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
   'id',id,'nombre',nombre,'rol',rol,'activo',activo,
   'created_at',created_at,'updated_at',updated_at) order by activo desc,nombre)
   from empleados),'[]'::jsonb);
end $$;
grant execute on function public.empleados_listar(text) to anon,authenticated;

create or replace function public.empleado_guardar(
 p_sesion text,p_id uuid default null,p_nombre text default '',
 p_rol text default 'mecanico',p_pin text default '',p_activo boolean default true)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; e public.empleados; v_busqueda text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 -- v61: asignar PIN es solo del PIN general. Un empleado con rol
 -- jefe probando PIN aquí notaba la colisión con el general.
 if not u.es_pin_jefe then
   raise exception 'Solo quien entra con el PIN general del jefe puede gestionar usuarios y PIN'; end if;
 if coalesce(trim(p_nombre),'')='' then raise exception 'Pon el nombre del empleado'; end if;
 if p_rol not in ('jefe','recepcion','mecanico') then raise exception 'Rol no válido'; end if;
 if p_id is not null then
   select * into e from empleados where id=p_id;
   if not found then raise exception 'Empleado no encontrado'; end if;
 end if;
 if p_id is null and coalesce(p_pin,'')='' then raise exception 'Pon un PIN para el empleado'; end if;
 if coalesce(p_pin,'')<>'' then
   if p_pin !~ '^[0-9]{6,8}$' then raise exception 'PIN nuevo de 6 a 8 dígitos, solo números'; end if;
   v_busqueda=encode(digest(p_pin,'sha256'),'hex');
   -- Mensaje genérico: no dice con quién choca.
   if exists(select 1 from taller_config where id=1 and pin_hash=v_busqueda)
      or exists(select 1 from empleados where activo and pin_busqueda=v_busqueda
                and (p_id is null or id<>p_id)) then
     raise exception 'Ese PIN no está disponible: pon otro distinto';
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
   -- Si cambia PIN o se desactiva, sus sesiones viejas dejan de valer.
   if coalesce(p_pin,'')<>'' or not e.activo then
     delete from sesiones_taller where empleado_id=e.id;
   else
     update sesiones_taller set empleado_nombre=e.nombre,empleado_rol=e.rol
      where empleado_id=e.id;
   end if;
 end if;
 return jsonb_build_object('id',e.id,'nombre',e.nombre,'rol',e.rol,'activo',e.activo);
end $$;
grant execute on function public.empleado_guardar(text,uuid,text,text,text,boolean)
 to anon,authenticated;

-- ---------- 3) Cambiar el PIN general: colisión genérica ----------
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
   raise exception 'Ese PIN no está disponible: pon otro distinto';
 end if;
 update taller_config set pin_hash=v_busqueda,pin_intentos=0,pin_bloqueado_hasta=null,updated_at=now() where id=1;
 delete from sesiones_taller where empleado_id is null and token <> p_sesion;
 return jsonb_build_object('ok',true);
end $$;
grant execute on function public.taller_cambiar_pin(text,text) to anon,authenticated;

-- ---------- 4) Alta inicial: PIN general de 6-8 dígitos ----------
create or replace function public.taller_crear_pin(p_pin text,p_nombre text default 'Taller Demo') returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text;
begin
 if coalesce(p_pin,'') !~ '^[0-9]{6,8}$' then raise exception 'PIN de 6 a 8 dígitos, solo números'; end if;
 if exists(select 1 from taller_config where id=1 and pin_hash is not null) then raise exception 'El PIN ya existe'; end if;
 update taller_config set pin_hash=encode(digest(p_pin,'sha256'),'hex'),
   nombre=coalesce(nullif(p_nombre,''),nombre),updated_at=now() where id=1;
 v_token=encode(gen_random_bytes(32),'hex');
 insert into sesiones_taller(token) values(v_token);
 return jsonb_build_object('sesion',v_token,'usuario',
   jsonb_build_object('id',null,'nombre','Jefe','rol','jefe','es_pin_jefe',true));
end $$;
grant execute on function public.taller_crear_pin(text,text) to anon,authenticated;

-- ---------- 5) Ayudantes internos y tablas de PIN: sin acceso ----------
revoke execute on function public.sesion_usuario(text),
 public.pin_clave_bloqueada(text),
 public.pin_registrar_fallo(text,int,interval,interval),
 public.snapshot_aprobacion(jsonb,text),
 public.cliente_enlace_caducado(public.ordenes)
 from public,anon,authenticated;
revoke all on public.empleados,public.taller_config,public.sesiones_taller,
 public.pin_intentos_v58 from anon,authenticated;

commit;
