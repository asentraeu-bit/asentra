create extension if not exists pgcrypto;
alter table public.ordenes add column if not exists datos jsonb not null default '{}'::jsonb;
alter table public.ordenes add column if not exists historial jsonb not null default '[]'::jsonb;
alter table public.ordenes add column if not exists piezas jsonb not null default '[]'::jsonb;
alter table public.ordenes add column if not exists pagos jsonb not null default '[]'::jsonb;
alter table public.ordenes add column if not exists autorizacion boolean not null default false;
alter table public.ordenes add column if not exists factura_numero text;
alter table public.ordenes add column if not exists updated_at timestamptz not null default now();

create table if not exists public.taller_config(
 id int primary key default 1 check(id=1),
 nombre text not null default 'Taller Demo',
 pin_hash text,
 modulos jsonb not null default '{"agenda":true,"fichaje":true,"rentabilidad":true,"seguros":true}'::jsonb,
 updated_at timestamptz not null default now());
insert into public.taller_config(id) values(1) on conflict(id) do nothing;

create table if not exists public.sesiones_taller(
 token text primary key,
 expira timestamptz not null default now()+interval '12 hours',
 created_at timestamptz not null default now());

create table if not exists public.fichajes(
 id uuid primary key default gen_random_uuid(),
 empleado text not null,
 tipo text not null check(tipo in ('entrada','salida')),
 created_at timestamptz not null default now());

alter table public.taller_config enable row level security;
alter table public.sesiones_taller enable row level security;
alter table public.fichajes enable row level security;
alter table public.ordenes enable row level security;

create or replace function public.sesion_valida(p_sesion text) returns boolean
language sql security definer set search_path=public,extensions as $$
 select exists(select 1 from sesiones_taller where token=p_sesion and expira>now());
$$;

create or replace function public.taller_estado() returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object('nombre',nombre,'pin_creado',pin_hash is not null,'modulos',modulos) from taller_config where id=1;
$$;

create or replace function public.taller_crear_pin(p_pin text,p_nombre text default 'Taller Demo') returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text;
begin
 if length(coalesce(p_pin,''))<4 then raise exception 'PIN de al menos 4 dígitos'; end if;
 if exists(select 1 from taller_config where id=1 and pin_hash is not null) then raise exception 'El PIN ya existe'; end if;
 update taller_config set pin_hash=encode(digest(p_pin,'sha256'),'hex'),nombre=coalesce(nullif(p_nombre,''),nombre),updated_at=now() where id=1;
 v_token=encode(gen_random_bytes(32),'hex');
 insert into sesiones_taller(token) values(v_token);
 return jsonb_build_object('sesion',v_token);
end $$;

create or replace function public.taller_login(p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text;
begin
 if not exists(select 1 from taller_config where id=1 and pin_hash=encode(digest(coalesce(p_pin,''),'sha256'),'hex')) then
   raise exception 'PIN incorrecto';
 end if;
 v_token=encode(gen_random_bytes(32),'hex');
 insert into sesiones_taller(token) values(v_token);
 delete from sesiones_taller where expira<now();
 return jsonb_build_object('sesion',v_token);
end $$;

create or replace function public.panel_listar(p_sesion text) returns setof public.ordenes
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 return query select * from ordenes order by created_at desc limit 100;
end $$;

create or replace function public.panel_guardar_orden(p_sesion text,p_orden jsonb) returns public.ordenes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.ordenes; v_id uuid;
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 v_id=nullif(p_orden->>'id','')::uuid;
 if v_id is null then
  insert into ordenes(token,taller,matricula,cliente,telefono,averia,foto_url,lineas,base,iva,total,estado,datos,historial,piezas,pagos,autorizacion,factura_numero)
  values(p_orden->>'token',coalesce(p_orden->>'taller','Taller Demo'),p_orden->>'matricula',p_orden->>'cliente',p_orden->>'telefono',p_orden->>'averia',nullif(p_orden->>'foto_url',''),
   coalesce(p_orden->'lineas','[]'),coalesce((p_orden->>'base')::numeric,0),coalesce((p_orden->>'iva')::numeric,0),coalesce((p_orden->>'total')::numeric,0),
   coalesce(p_orden->>'estado','recepcion'),coalesce(p_orden->'datos','{}'),coalesce(p_orden->'historial','[]'),coalesce(p_orden->'piezas','[]'),coalesce(p_orden->'pagos','[]'),
   coalesce((p_orden->>'autorizacion')::boolean,false),nullif(p_orden->>'factura_numero',''))
  returning * into v;
 else
  update ordenes set matricula=p_orden->>'matricula',cliente=p_orden->>'cliente',telefono=p_orden->>'telefono',averia=p_orden->>'averia',
   foto_url=nullif(p_orden->>'foto_url',''),lineas=coalesce(p_orden->'lineas',lineas),base=coalesce((p_orden->>'base')::numeric,base),
   iva=coalesce((p_orden->>'iva')::numeric,iva),total=coalesce((p_orden->>'total')::numeric,total),estado=coalesce(p_orden->>'estado',estado),
   datos=coalesce(p_orden->'datos',datos),historial=coalesce(p_orden->'historial',historial),piezas=coalesce(p_orden->'piezas',piezas),
   pagos=coalesce(p_orden->'pagos',pagos),autorizacion=coalesce((p_orden->>'autorizacion')::boolean,autorizacion),
   factura_numero=nullif(p_orden->>'factura_numero',''),updated_at=now()
  where id=v_id returning * into v;
  if v.id is null then raise exception 'Orden no encontrada'; end if;
 end if;
 return v;
end $$;

create or replace function public.panel_fichar(p_sesion text,p_empleado text,p_tipo text) returns public.fichajes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.fichajes;
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 insert into fichajes(empleado,tipo) values(p_empleado,p_tipo) returning * into v; return v;
end $$;

create or replace function public.panel_fichajes(p_sesion text) returns setof public.fichajes
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 return query select * from fichajes order by created_at desc limit 50;
end $$;

create or replace function public.panel_guardar_config(p_sesion text,p_nombre text,p_modulos jsonb) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 update taller_config set nombre=coalesce(nullif(p_nombre,''),nombre),modulos=coalesce(p_modulos,modulos),updated_at=now() where id=1;
 return taller_estado();
end $$;

create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object('matricula',matricula,'cliente',cliente,'averia',averia,'taller',taller,'foto_url',foto_url,
  'lineas',lineas,'base',base,'iva',iva,'total',total,'estado',estado,'aprobado_cliente',aprobado_cliente,'aprobado_at',aprobado_at,
  'fotos',coalesce(datos->'fotos','[]'::jsonb),'cobro',coalesce(datos->'cobro','{}'::jsonb))
 from ordenes where token=p_token;
$$;

create or replace function public.cliente_aprobar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb;
begin
 update ordenes set aprobado_cliente=true,aprobado_at=coalesce(aprobado_at,now()),
  estado=case when estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente','que','Aprobó el presupuesto','porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 select cliente_ver(p_token) into v; return v;
end $$;

-- Cerrar acceso directo anon a tablas; solo RPC.
revoke all on public.ordenes,public.taller_config,public.sesiones_taller,public.fichajes from anon,authenticated;
drop policy if exists "demo anon select" on public.ordenes;
drop policy if exists "demo anon insert" on public.ordenes;
drop policy if exists "demo anon update" on public.ordenes;
-- Borrar cualquier política previa de ordenes de forma segura
do $$ declare r record; begin
 for r in select policyname from pg_policies where schemaname='public' and tablename='ordenes' loop
  execute format('drop policy if exists %I on public.ordenes',r.policyname);
 end loop;
end $$;
grant execute on function public.taller_estado(),public.taller_crear_pin(text,text),public.taller_login(text),
 public.panel_listar(text),public.panel_guardar_orden(text,jsonb),public.panel_fichar(text,text,text),
 public.panel_fichajes(text),public.panel_guardar_config(text,text,jsonb),public.cliente_ver(text),public.cliente_aprobar(text)
 to anon,authenticated;
revoke execute on function public.sesion_valida(text) from public,anon,authenticated;

create or replace function public.taller_cambiar_pin(p_sesion text,p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 if length(coalesce(p_pin,''))<4 then raise exception 'PIN de al menos 4 dígitos'; end if;
 update taller_config set pin_hash=encode(digest(p_pin,'sha256'),'hex'),updated_at=now() where id=1;
 return jsonb_build_object('ok',true);
end $$;
grant execute on function public.taller_cambiar_pin(text,text) to anon,authenticated;

-- ===== Auditoría fase 2 (2026-12-15): validación en servidor =====
alter table public.taller_config add column if not exists pin_intentos int not null default 0;
alter table public.taller_config add column if not exists pin_bloqueado_hasta timestamptz;
create unique index if not exists ordenes_factura_unica on public.ordenes(factura_numero) where factura_numero is not null;

create or replace function public.taller_login(p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text; v_bloq timestamptz;
begin
 select pin_bloqueado_hasta into v_bloq from taller_config where id=1;
 if v_bloq is not null and v_bloq>now() then raise exception 'Demasiados intentos. Espera unos minutos.'; end if;
 if not exists(select 1 from taller_config where id=1 and pin_hash=encode(digest(coalesce(p_pin,''),'sha256'),'hex')) then
   update taller_config set pin_intentos=pin_intentos+1,
     pin_bloqueado_hasta=case when pin_intentos+1>=5 then now()+interval '5 minutes' else pin_bloqueado_hasta end where id=1;
   raise exception 'PIN incorrecto';
 end if;
 update taller_config set pin_intentos=0,pin_bloqueado_hasta=null where id=1;
 v_token=encode(gen_random_bytes(32),'hex');
 insert into sesiones_taller(token) values(v_token);
 delete from sesiones_taller where expira<now();
 return jsonb_build_object('sesion',v_token);
end $$;

create or replace function public.taller_cambiar_pin(p_sesion text,p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 if coalesce(p_pin,'') !~ '^[0-9]{4,8}$' then raise exception 'PIN de 4 a 8 dígitos, solo números'; end if;
 update taller_config set pin_hash=encode(digest(p_pin,'sha256'),'hex'),pin_intentos=0,pin_bloqueado_hasta=null,updated_at=now() where id=1;
 delete from sesiones_taller where token<>p_sesion;
 return jsonb_build_object('ok',true);
end $$;

create or replace function public.panel_guardar_orden(p_sesion text,p_orden jsonb) returns public.ordenes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.ordenes; v_id uuid; v_base numeric; v_iva numeric; v_total numeric;
 v_lineas jsonb; v_pagos jsonb; v_pagado numeric; v_cobro jsonb; v_estado text; l jsonb; p jsonb; v_parte numeric;
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 if coalesce(trim(p_orden->>'matricula'),'')='' then raise exception 'Pon la matrícula'; end if;
 v_lineas=coalesce(p_orden->'lineas','[]'::jsonb);
 if jsonb_typeof(v_lineas)<>'array' then raise exception 'Presupuesto no válido'; end if;
 v_base=0;
 for l in select * from jsonb_array_elements(v_lineas) loop
   if coalesce((l->>'precio')::numeric,0)<0 then raise exception 'Una línea no puede ser negativa'; end if;
   v_base=v_base+round(coalesce((l->>'precio')::numeric,0),2);
 end loop;
 v_base=round(v_base,2); v_iva=round(v_base*0.21,2); v_total=round(v_base+v_iva,2);
 v_pagos=coalesce(p_orden->'pagos','[]'::jsonb); v_pagado=0;
 for p in select * from jsonb_array_elements(v_pagos) loop
   if coalesce((p->>'importe')::numeric,0)<=0 then raise exception 'Un cobro debe ser mayor que 0'; end if;
   v_pagado=v_pagado+round((p->>'importe')::numeric,2);
 end loop;
 if round(v_pagado,2)>v_total then raise exception 'Lo cobrado pasa del total'; end if;
 v_cobro=coalesce(p_orden->'datos'->'cobro',null);
 if v_cobro is not null then
   if coalesce((v_cobro->>'aseguradora')::numeric,0)<0 or coalesce((v_cobro->>'franquicia')::numeric,0)<0 or coalesce((v_cobro->>'cliente')::numeric,0)<0 then
     raise exception 'El reparto no puede tener cantidades negativas'; end if;
   if round(coalesce((v_cobro->>'aseguradora')::numeric,0)+coalesce((v_cobro->>'franquicia')::numeric,0)+coalesce((v_cobro->>'cliente')::numeric,0),2)<>v_total then
     raise exception 'El reparto no cuadra con el total'; end if;
   for p in select * from jsonb_array_elements(v_pagos) loop
     v_parte=coalesce((v_cobro->>(p->>'de'))::numeric,0);
     if (select coalesce(sum(round((x->>'importe')::numeric,2)),0) from jsonb_array_elements(v_pagos) x where x->>'de'=p->>'de')>v_parte then
       raise exception 'Ese cobro pasa de la parte de %',p->>'de'; end if;
   end loop;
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

create or replace function public.cliente_aprobar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; v_estado text; v_aprob boolean;
begin
 select estado,aprobado_cliente into v_estado,v_aprob from ordenes where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if v_aprob then select cliente_ver(p_token) into v; return v; end if;
 if v_estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 update ordenes set aprobado_cliente=true,aprobado_at=now(),
  estado=case when estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  datos=datos-'rechazado_at',
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente','que','Aprobó el presupuesto','porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 select cliente_ver(p_token) into v; return v;
end $$;

create or replace function public.cliente_rechazar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; v_estado text;
begin
 select estado into v_estado from ordenes where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if v_estado in ('en_reparacion','esperando_pieza','listo','facturado','cobrado','entregado') then
   raise exception 'El coche ya está en marcha: llama al taller'; end if;
 update ordenes set aprobado_cliente=false,aprobado_at=null,estado='presupuesto_listo',
  datos=datos||jsonb_build_object('rechazado_at',now()),
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente','que','No aprobó el presupuesto','porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 select cliente_ver(p_token) into v; return v;
end $$;
grant execute on function public.cliente_rechazar(text) to anon,authenticated;

create or replace function public.panel_fichar(p_sesion text,p_empleado text,p_tipo text) returns public.fichajes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.fichajes; v_ultimo text;
begin
 if not sesion_valida(p_sesion) then raise exception 'Sesión caducada'; end if;
 if coalesce(trim(p_empleado),'')='' then raise exception 'Pon tu nombre'; end if;
 select tipo into v_ultimo from fichajes where lower(empleado)=lower(trim(p_empleado)) order by created_at desc limit 1;
 if p_tipo='entrada' and v_ultimo='entrada' then raise exception 'Ya estás fichado dentro'; end if;
 if p_tipo='salida' and coalesce(v_ultimo,'salida')='salida' then raise exception 'No consta tu entrada'; end if;
 insert into fichajes(empleado,tipo) values(trim(p_empleado),p_tipo) returning * into v; return v;
end $$;

-- ===== Fase 4 (2026-12-20): bandeja de siguiente acción + dependencias por tarea =====
-- Cada línea del presupuesto es una tarea: lineas[i].aprobada / estado_tarea.
-- Sin tablas nuevas: se guarda en el JSON existente de ordenes.lineas.
create or replace function public.cliente_aprobar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; v_estado text; v_aprob boolean;
begin
 select estado,aprobado_cliente into v_estado,v_aprob from ordenes where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if v_aprob then select cliente_ver(p_token) into v; return v; end if;
 if v_estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 update ordenes set aprobado_cliente=true,aprobado_at=now(),
  estado=case when estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  datos=datos-'rechazado_at',
  lineas=coalesce((select jsonb_agg(l||jsonb_build_object('aprobada',true,'aprobada_por','Cliente')) from jsonb_array_elements(lineas) l),'[]'::jsonb),
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente','que','Aprobó todo el presupuesto','porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 select cliente_ver(p_token) into v; return v;
end $$;

create or replace function public.cliente_aprobar_tarea(p_token text,p_indice int) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; v_estado text; v_lineas jsonb; v_concepto text; v_todas boolean;
begin
 select estado,lineas into v_estado,v_lineas from ordenes where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if v_estado in ('facturado','cobrado','entregado') then raise exception 'Este presupuesto ya está cerrado'; end if;
 if p_indice is null or p_indice<0 or p_indice>=jsonb_array_length(coalesce(v_lineas,'[]'::jsonb)) then
   raise exception 'Tarea no encontrada'; end if;
 v_concepto=coalesce(v_lineas->p_indice->>'concepto','tarea');
 if coalesce((v_lineas->p_indice->>'aprobada')::boolean,false) then
   select cliente_ver(p_token) into v; return v; end if;
 v_lineas=jsonb_set(v_lineas,array[p_indice::text,'aprobada'],'true'::jsonb);
 v_lineas=jsonb_set(v_lineas,array[p_indice::text,'aprobada_por'],'"Cliente"'::jsonb);
 select not exists(select 1 from jsonb_array_elements(v_lineas) l
   where not coalesce((l->>'aprobada')::boolean,false)) into v_todas;
 update ordenes set lineas=v_lineas,
  aprobado_cliente=v_todas,
  aprobado_at=case when v_todas then now() else aprobado_at end,
  estado=case when v_todas and estado in ('recepcion','presupuesto_listo') then 'aprobado' else estado end,
  datos=datos-'rechazado_at',
  historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien','Cliente',
    'que','Aprobó solo esta tarea: '||v_concepto,'porque','Link mágico')),
  updated_at=now()
 where token=p_token;
 select cliente_ver(p_token) into v; return v;
end $$;
grant execute on function public.cliente_aprobar_tarea(text,int) to anon,authenticated;

create or replace function public.cliente_rechazar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; v_estado text;
begin
 select estado into v_estado from ordenes where token=p_token;
 if not found then raise exception 'Enlace no encontrado'; end if;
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

-- ===== Fase 2026-12-20: usuarios por empleado (jefe / recepción / mecánico) =====
-- El PIN actual del taller sigue siendo el PIN del jefe (sesión sin empleado).
-- Cada empleado tiene su PIN propio y único; la sesión guarda quién es y su rol.
-- Permisos en servidor: mecánico solo ve sus tareas (sin precios/teléfonos/token)
-- y solo actúa con panel_mecanico_tarea; recepción opera coches pero no ajusta
-- ni gestiona usuarios; jefe ve y puede todo.
create table if not exists public.empleados(
 id uuid primary key default gen_random_uuid(),
 nombre text not null,
 rol text not null check(rol in ('jefe','recepcion','mecanico')),
 pin_hash text not null,
 pin_busqueda text not null,
 activo boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now());
create unique index if not exists empleados_pin_activo_unico
 on public.empleados(pin_busqueda) where activo;
alter table public.empleados enable row level security;
alter table public.sesiones_taller add column if not exists empleado_id uuid references public.empleados(id) on delete cascade;
alter table public.sesiones_taller add column if not exists empleado_nombre text;
alter table public.sesiones_taller add column if not exists empleado_rol text;
revoke all on public.empleados from anon,authenticated;

create or replace function public.sesion_usuario(p_sesion text)
returns table(empleado_id uuid,nombre text,rol text,es_pin_jefe boolean)
language sql security definer set search_path=public,extensions as $$
 select s.empleado_id,
        coalesce(s.empleado_nombre,'Jefe'),
        coalesce(s.empleado_rol,'jefe'),
        s.empleado_id is null
 from sesiones_taller s
 where s.token=p_sesion and s.expira>now()
   and (s.empleado_id is null or exists(select 1 from empleados e where e.id=s.empleado_id and e.activo));
$$;
revoke execute on function public.sesion_usuario(text) from public,anon,authenticated;

create or replace function public.panel_sesion(p_sesion text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 return jsonb_build_object('usuario',jsonb_build_object(
   'id',u.empleado_id,'nombre',u.nombre,'rol',u.rol,'es_pin_jefe',u.es_pin_jefe),
   'taller',taller_estado());
end $$;

create or replace function public.taller_crear_pin(p_pin text,p_nombre text default 'Taller Demo') returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text;
begin
 if coalesce(p_pin,'') !~ '^[0-9]{4,8}$' then raise exception 'PIN de 4 a 8 dígitos, solo números'; end if;
 if exists(select 1 from taller_config where id=1 and pin_hash is not null) then raise exception 'El PIN ya existe'; end if;
 update taller_config set pin_hash=encode(digest(p_pin,'sha256'),'hex'),
   nombre=coalesce(nullif(p_nombre,''),nombre),updated_at=now() where id=1;
 v_token=encode(gen_random_bytes(32),'hex');
 insert into sesiones_taller(token) values(v_token);
 return jsonb_build_object('sesion',v_token,'usuario',
   jsonb_build_object('id',null,'nombre','Jefe','rol','jefe','es_pin_jefe',true));
end $$;

create or replace function public.taller_login(p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text; v_bloq timestamptz; e public.empleados; v_es_jefe boolean;
begin
 select pin_bloqueado_hasta into v_bloq from taller_config where id=1;
 if v_bloq is not null and v_bloq>now() then raise exception 'Demasiados intentos. Espera unos minutos.'; end if;
 select exists(select 1 from taller_config where id=1
   and pin_hash=encode(digest(coalesce(p_pin,''),'sha256'),'hex')) into v_es_jefe;
 if not v_es_jefe then
   select * into e from empleados
    where activo and pin_busqueda=encode(digest(coalesce(p_pin,''),'sha256'),'hex')
      and pin_hash=crypt(coalesce(p_pin,''),pin_hash)
    limit 1;
 end if;
 if not v_es_jefe and e.id is null then
   update taller_config set pin_intentos=pin_intentos+1,
     pin_bloqueado_hasta=case when pin_intentos+1>=5 then now()+interval '5 minutes' else pin_bloqueado_hasta end
    where id=1;
   raise exception 'PIN incorrecto';
 end if;
 update taller_config set pin_intentos=0,pin_bloqueado_hasta=null where id=1;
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

create or replace function public.empleados_listar(p_sesion text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'jefe' then raise exception 'Solo el jefe puede ver el equipo'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
   'id',id,'nombre',nombre,'rol',rol,'activo',activo,
   'created_at',created_at,'updated_at',updated_at) order by activo desc,nombre)
   from empleados),'[]'::jsonb);
end $$;

create or replace function public.mecanicos_listar(p_sesion text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol not in ('jefe','recepcion') then raise exception 'Sin permiso'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',id,'nombre',nombre) order by nombre)
   from empleados where activo and rol='mecanico'),'[]'::jsonb);
end $$;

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
   if p_pin !~ '^[0-9]{4,8}$' then raise exception 'PIN de 4 a 8 dígitos, solo números'; end if;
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

create or replace function public.empleado_cambiar_mi_pin(p_sesion text,p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_busqueda text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.empleado_id is null then raise exception 'El PIN del jefe se cambia en Ajustes'; end if;
 if coalesce(p_pin,'') !~ '^[0-9]{4,8}$' then raise exception 'PIN de 4 a 8 dígitos, solo números'; end if;
 v_busqueda=encode(digest(p_pin,'sha256'),'hex');
 if exists(select 1 from taller_config where id=1 and pin_hash=v_busqueda) then
   raise exception 'Ese PIN ya es el del jefe: pon otro distinto';
 end if;
 if exists(select 1 from empleados where activo and pin_busqueda=v_busqueda and id<>u.empleado_id) then
   raise exception 'Ese PIN ya lo usa otro empleado';
 end if;
 update empleados set pin_hash=crypt(p_pin,gen_salt('bf',6)),pin_busqueda=v_busqueda,updated_at=now()
  where id=u.empleado_id;
 delete from sesiones_taller where empleado_id=u.empleado_id and token<>p_sesion;
 return jsonb_build_object('ok',true);
end $$;

create or replace function public.taller_cambiar_pin(p_sesion text,p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_busqueda text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if not u.es_pin_jefe then raise exception 'Solo el PIN del jefe puede cambiar el PIN general'; end if;
 if coalesce(p_pin,'') !~ '^[0-9]{4,8}$' then raise exception 'PIN de 4 a 8 dígitos, solo números'; end if;
 v_busqueda=encode(digest(p_pin,'sha256'),'hex');
 if exists(select 1 from empleados where activo and pin_busqueda=v_busqueda) then
   raise exception 'Ese PIN ya lo usa un empleado: pon otro distinto';
 end if;
 update taller_config set pin_hash=v_busqueda,pin_intentos=0,pin_bloqueado_hasta=null,updated_at=now() where id=1;
 delete from sesiones_taller where empleado_id is null and token<>p_sesion;
 return jsonb_build_object('ok',true);
end $$;

create or replace function public.panel_guardar_config(p_sesion text,p_nombre text,p_modulos jsonb) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'jefe' then raise exception 'Solo el jefe puede cambiar ajustes'; end if;
 update taller_config set nombre=coalesce(nullif(p_nombre,''),nombre),
   modulos=coalesce(p_modulos,modulos),updated_at=now() where id=1;
 return taller_estado();
end $$;

drop function if exists public.panel_listar(text);
create or replace function public.panel_listar(p_sesion text) returns setof jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'mecanico' then
   return query select to_jsonb(o) from ordenes o order by o.created_at desc limit 100;
   return;
 end if;
 -- Mecánico: solo coches con alguna tarea suya; sin token, teléfono, precios,
 -- pagos, factura, firma ni cobro. Las líneas ajenas quedan como hueco para
 -- no mover los índices de sus tareas.
 return query
 select jsonb_build_object(
   'id',o.id,'token','','taller',o.taller,'matricula',o.matricula,
   'cliente',o.cliente,'telefono','','averia',o.averia,'foto_url',null,
   'lineas',coalesce((select jsonb_agg(
      case when coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text
        then jsonb_build_object('concepto',l->>'concepto','precio',0,
          'aprobada',coalesce((l->>'aprobada')::boolean,false),
          'estado_tarea',coalesce(l->>'estado_tarea','pendiente'),
          'asignado_id',u.empleado_id,'asignado_nombre',u.nombre)
        else jsonb_build_object('concepto','Otra tarea','precio',0,'aprobada',false,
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
     'mecanico_id',o.datos->>'mecanico_id','fotos',coalesce(o.datos->'fotos','[]'::jsonb)),
   'historial','[]'::jsonb,
   'piezas',coalesce((select jsonb_agg(p-'coste'-'proveedor' order by ord)
     from jsonb_array_elements(coalesce(o.piezas,'[]'::jsonb)) with ordinality as x(p,ord)
     where p->>'tarea' is null or p->>'tarea'=''
        or coalesce(nullif(o.lineas->(p->>'tarea')::int->>'asignado_id',''),
                    o.datos->>'mecanico_id')=u.empleado_id::text),'[]'::jsonb),
   'pagos','[]'::jsonb,'autorizacion',o.autorizacion,'factura_numero',null)
 from ordenes o
 where exists(select 1 from jsonb_array_elements(coalesce(o.lineas,'[]'::jsonb)) l
   where coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text)
 order by o.created_at desc limit 100;
end $$;

create or replace function public.panel_mecanico_tarea(
 p_sesion text,p_orden_id uuid,p_indice int,p_accion text,p_pieza jsonb default null)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; l jsonb; v_aprobada boolean; v_bloqueo text;
        v_lineas jsonb; v_piezas jsonb; v_estado text; v_concepto text;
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
 v_lineas=o.lineas; v_piezas=coalesce(o.piezas,'[]'::jsonb); v_estado=o.estado;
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
 else
   raise exception 'Acción no válida';
 end if;
 update ordenes set lineas=v_lineas,piezas=v_piezas,estado=v_estado,
   historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien',u.nombre,
     'que',case p_accion when 'empezar' then 'Tarea en curso: '||v_concepto
                          when 'pausar' then 'Tarea en pausa: '||v_concepto
                          when 'terminar' then 'Tarea terminada: '||v_concepto
                          else 'Falta pieza: '||trim(p_pieza->>'nombre') end,
     'porque',case when p_accion='falta_pieza' then 'Para '||v_concepto else '' end)),
   updated_at=now()
 where id=o.id;
 return jsonb_build_object('ok',true,'accion',p_accion,'tarea',v_concepto);
end $$;

create or replace function public.panel_fichar(p_sesion text,p_empleado text,p_tipo text) returns public.fichajes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.fichajes; v_ultimo text; u record; v_nombre text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 -- Con usuario propio se ficha con su nombre, no con el que escriba otro.
 v_nombre=case when u.empleado_id is null then trim(coalesce(p_empleado,'')) else u.nombre end;
 if v_nombre='' then raise exception 'Pon tu nombre'; end if;
 if p_tipo not in ('entrada','salida') then raise exception 'Tipo de fichaje no válido'; end if;
 select tipo into v_ultimo from fichajes where lower(empleado)=lower(v_nombre)
  order by created_at desc limit 1;
 if p_tipo='entrada' and v_ultimo='entrada' then raise exception 'Ya estás fichado dentro'; end if;
 if p_tipo='salida' and coalesce(v_ultimo,'salida')='salida' then raise exception 'No consta tu entrada'; end if;
 insert into fichajes(empleado,tipo) values(v_nombre,p_tipo) returning * into v; return v;
end $$;

create or replace function public.panel_fichajes(p_sesion text) returns setof public.fichajes
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then
   return query select * from fichajes where lower(empleado)=lower(u.nombre)
    order by created_at desc limit 50;
 else
   return query select * from fichajes order by created_at desc limit 50;
 end if;
end $$;

grant execute on function public.panel_sesion(text),public.empleados_listar(text),
 public.mecanicos_listar(text),public.empleado_guardar(text,uuid,text,text,text,boolean),
 public.empleado_cambiar_mi_pin(text,text),public.panel_listar(text),
 public.panel_mecanico_tarea(text,uuid,int,text,jsonb)
 to anon,authenticated;
revoke execute on function public.sesion_usuario(text) from public,anon,authenticated;

create or replace function public.panel_guardar_orden(p_sesion text,p_orden jsonb) returns public.ordenes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.ordenes; v_id uuid; v_base numeric; u record; v_mec public.empleados; v_iva numeric; v_total numeric;
 v_lineas jsonb; v_pagos jsonb; v_pagado numeric; v_cobro jsonb; v_estado text; v_linea jsonb; v_pago jsonb; v_parte numeric;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'El mecánico solo actúa desde su pantalla de tareas'; end if;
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

 -- Asignación por tarea: el id debe ser un mecánico activo y el nombre lo pone el servidor.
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

-- ===== Autoref (2026-12-20): caché vehículo + límite consultas =====
create table if not exists public.vehiculos_cache(
 matricula text primary key,
 vin text,
 datos jsonb not null default '{}'::jsonb,
 fuente text not null default 'autoref',
 updated_at timestamptz not null default now());
create index if not exists vehiculos_cache_vin_idx on public.vehiculos_cache(vin) where vin is not null;
create table if not exists public.autoref_uso(
 mes text primary key,
 consultas int not null default 0,
 updated_at timestamptz not null default now());
alter table public.vehiculos_cache enable row level security;
alter table public.autoref_uso enable row level security;
revoke all on public.vehiculos_cache,public.autoref_uso from anon,authenticated;

create or replace function public.panel_vehiculo_cache(p_sesion text,p_matricula text default '',p_vin text default '')
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; v public.vehiculos_cache; o public.ordenes;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'Sin permiso'; end if;
 select * into v from vehiculos_cache
  where (nullif(upper(regexp_replace(coalesce(p_matricula,''),'[^A-Za-z0-9]','','g')),'') is not null
         and matricula=upper(regexp_replace(p_matricula,'[^A-Za-z0-9]','','g')))
     or (nullif(upper(regexp_replace(coalesce(p_vin,''),'[^A-Za-z0-9]','','g')),'') is not null
         and vin=upper(regexp_replace(p_vin,'[^A-Za-z0-9]','','g')))
  order by updated_at desc limit 1;
 if found then return jsonb_build_object('encontrado',true,'matricula',v.matricula,'vin',v.vin,'datos',v.datos,'fuente',v.fuente); end if;
 select * into o from ordenes
  where nullif(upper(regexp_replace(coalesce(p_matricula,''),'[^A-Za-z0-9]','','g')),'') is not null
    and upper(regexp_replace(matricula,'[^A-Za-z0-9]','','g'))=upper(regexp_replace(p_matricula,'[^A-Za-z0-9]','','g'))
    and coalesce(datos->>'vin','')<>''
  order by updated_at desc limit 1;
 if found then return jsonb_build_object('encontrado',true,'matricula',upper(regexp_replace(o.matricula,'[^A-Za-z0-9]','','g')),
   'vin',upper(o.datos->>'vin'),'datos',coalesce(o.datos->'vehiculo','{}'::jsonb),'fuente','asentra'); end if;
 return jsonb_build_object('encontrado',false);
end $$;

create or replace function public.panel_autoref_reservar(p_sesion text)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_mes text:=to_char(now(),'YYYY-MM'); v_n int;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'Sin permiso'; end if;
 insert into autoref_uso(mes,consultas) values(v_mes,0) on conflict(mes) do nothing;
 update autoref_uso set consultas=consultas+1,updated_at=now()
  where mes=v_mes and consultas<45 returning consultas into v_n;
 if v_n is null then
   select consultas into v_n from autoref_uso where mes=v_mes;
   return jsonb_build_object('permitido',false,'usadas',v_n,'limite',45);
 end if;
 return jsonb_build_object('permitido',true,'usadas',v_n,'limite',45);
end $$;

create or replace function public.panel_vehiculo_guardar(p_sesion text,p_matricula text,p_vin text,p_datos jsonb)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare u record; v_mat text:=upper(regexp_replace(coalesce(p_matricula,''),'[^A-Za-z0-9]','','g'));
 v_vin text:=nullif(upper(regexp_replace(coalesce(p_vin,''),'[^A-Za-z0-9]','','g')),'');
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'Sin permiso'; end if;
 if v_mat='' then raise exception 'Pon la matrícula'; end if;
 insert into vehiculos_cache(matricula,vin,datos,fuente,updated_at)
 values(v_mat,v_vin,coalesce(p_datos,'{}'::jsonb),'autoref',now())
 on conflict(matricula) do update set vin=coalesce(excluded.vin,vehiculos_cache.vin),
  datos=excluded.datos,fuente='autoref',updated_at=now();
 return jsonb_build_object('ok',true);
end $$;
grant execute on function public.panel_vehiculo_cache(text,text,text),
 public.panel_autoref_reservar(text),public.panel_vehiculo_guardar(text,text,text,jsonb)
 to anon,authenticated;

-- ===== Fases 2026-12-20: módulos, presencial, correo/opt-in, ofertas, Plus =====
-- Sin tablas nuevas: presencial/correo/llamada viven en ordenes.datos,
-- ofertas guardadas en ordenes.piezas[].ofertas y ajustes comerciales en
-- taller_config.modulos.comercial. Nada envía correo, compra ni llama solo.
-- El mecánico no recibe ofertas ni precios de proveedor.
drop function if exists public.panel_listar(text);
create or replace function public.panel_listar(p_sesion text) returns setof jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'mecanico' then
   return query select to_jsonb(o) from ordenes o order by o.created_at desc limit 100;
   return;
 end if;
 -- Mecánico: solo coches con alguna tarea suya; sin token, teléfono, precios,
 -- pagos, factura, firma ni cobro. Las líneas ajenas quedan como hueco para
 -- no mover los índices de sus tareas.
 return query
 select jsonb_build_object(
   'id',o.id,'token','','taller',o.taller,'matricula',o.matricula,
   'cliente',o.cliente,'telefono','','averia',o.averia,'foto_url',null,
   'lineas',coalesce((select jsonb_agg(
      case when coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text
        then jsonb_build_object('concepto',l->>'concepto','precio',0,
          'aprobada',coalesce((l->>'aprobada')::boolean,false),
          'estado_tarea',coalesce(l->>'estado_tarea','pendiente'),
          'asignado_id',u.empleado_id,'asignado_nombre',u.nombre)
        else jsonb_build_object('concepto','Otra tarea','precio',0,'aprobada',false,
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
 order by o.created_at desc limit 100;
end $$;


create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
  'matricula',o.matricula,'cliente',o.cliente,'averia',o.averia,'taller',o.taller,
  'foto_url',o.foto_url,'lineas',o.lineas,'base',o.base,'iva',o.iva,'total',o.total,
  'estado',o.estado,'aprobado_cliente',o.aprobado_cliente,'aprobado_at',o.aprobado_at,
  'factura_numero',o.factura_numero,
  'factura_at',o.datos->>'factura_at',
  'pagado',coalesce((select sum(round((p->>'importe')::numeric,2))
    from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0),
  'fotos',coalesce(o.datos->'fotos','[]'::jsonb),
  'cobro',coalesce(o.datos->'cobro','{}'::jsonb),
  'recordatorios_optin',coalesce((o.datos->'facturacion'->>'recordatorios_optin')::boolean,false),
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

create or replace function public.cliente_recordatorios(p_token text,p_acepta boolean)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb;
begin
 if p_acepta is null then raise exception 'Elige si aceptas recordatorios'; end if;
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
grant execute on function public.cliente_ver(text),public.cliente_recordatorios(text,boolean)
 to anon,authenticated;

-- ===== Seguros Plus (2026-12-21): semáforo y caja =====
-- datos.seguro {activo,aseguradora,parte,estado,importe_seguro,franquicia,
-- fotos,firma}. Rojo: el mecánico no puede empezar/terminar sin autorización.
-- El reparto vive en datos.cobro y ya se validaba que cuadrara al céntimo.

create or replace function public.panel_mecanico_tarea(
 p_sesion text,p_orden_id uuid,p_indice int,p_accion text,p_pieza jsonb default null)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; l jsonb; v_aprobada boolean; v_bloqueo text;
        v_lineas jsonb; v_piezas jsonb; v_estado text; v_concepto text;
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
   if coalesce((o.datos->'seguro'->>'activo')::boolean,false)
      and coalesce(o.datos->'seguro'->>'estado','')<>'autorizado'
     then raise exception 'Bloqueada: seguro sin autorizar, no reparar'; end if;
   if not v_aprobada then raise exception 'Bloqueada: falta aprobación del cliente'; end if;
   if v_bloqueo is not null then raise exception 'Bloqueada: esperando pieza: %',v_bloqueo; end if;
 end if;
 v_lineas=o.lineas; v_piezas=coalesce(o.piezas,'[]'::jsonb); v_estado=o.estado;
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
 else
   raise exception 'Acción no válida';
 end if;
 update ordenes set lineas=v_lineas,piezas=v_piezas,estado=v_estado,
   historial=historial||jsonb_build_array(jsonb_build_object('cuando',now(),'quien',u.nombre,
     'que',case p_accion when 'empezar' then 'Tarea en curso: '||v_concepto
                          when 'pausar' then 'Tarea en pausa: '||v_concepto
                          when 'terminar' then 'Tarea terminada: '||v_concepto
                          else 'Falta pieza: '||trim(p_pieza->>'nombre') end,
     'porque',case when p_accion='falta_pieza' then 'Para '||v_concepto else '' end)),
   updated_at=now()
 where id=o.id;
 return jsonb_build_object('ok',true,'accion',p_accion,'tarea',v_concepto);
end $$;

create or replace function public.panel_listar(p_sesion text) returns setof jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'mecanico' then
   return query select to_jsonb(o) from ordenes o order by o.created_at desc limit 100;
   return;
 end if;
 -- Mecánico: solo coches con alguna tarea suya; sin token, teléfono, precios,
 -- pagos, factura, firma ni cobro. Las líneas ajenas quedan como hueco para
 -- no mover los índices de sus tareas.
 return query
 select jsonb_build_object(
   'id',o.id,'token','','taller',o.taller,'matricula',o.matricula,
   'cliente',o.cliente,'telefono','','averia',o.averia,'foto_url',null,
   'lineas',coalesce((select jsonb_agg(
      case when coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text
        then jsonb_build_object('concepto',l->>'concepto','precio',0,
          'aprobada',coalesce((l->>'aprobada')::boolean,false),
          'estado_tarea',coalesce(l->>'estado_tarea','pendiente'),
          'asignado_id',u.empleado_id,'asignado_nombre',u.nombre)
        else jsonb_build_object('concepto','Otra tarea','precio',0,'aprobada',false,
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
 order by o.created_at desc limit 100;
end $$;

create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
  'matricula',o.matricula,'cliente',o.cliente,'averia',o.averia,'taller',o.taller,
  'foto_url',o.foto_url,'lineas',o.lineas,'base',o.base,'iva',o.iva,'total',o.total,
  'estado',o.estado,'aprobado_cliente',o.aprobado_cliente,'aprobado_at',o.aprobado_at,
  'factura_numero',o.factura_numero,
  'fotos',coalesce(o.datos->'fotos','[]'::jsonb),
  'cobro',coalesce(o.datos->'cobro','{}'::jsonb),
  'seguro',case when coalesce((o.datos->'seguro'->>'activo')::boolean,false)
    then jsonb_build_object('activo',true,
      'aseguradora',coalesce(o.datos->'seguro'->>'aseguradora',''),
      'parte',coalesce(o.datos->'seguro'->>'parte',''),
      'estado',coalesce(o.datos->'seguro'->>'estado','sin_enviar'))
    else jsonb_build_object('activo',false) end,
  'recordatorios_optin',coalesce((o.datos->'facturacion'->>'recordatorios_optin')::boolean,false),
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

create or replace function public.panel_guardar_orden(p_sesion text,p_orden jsonb) returns public.ordenes
language plpgsql security definer set search_path=public,extensions as $$
declare v public.ordenes; v_id uuid; v_base numeric; u record; v_mec public.empleados; v_iva numeric; v_total numeric;
 v_lineas jsonb; v_pagos jsonb; v_pagado numeric; v_cobro jsonb; v_estado text; v_linea jsonb; v_pago jsonb; v_parte numeric;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'El mecánico solo actúa desde su pantalla de tareas'; end if;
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

 -- Asignación por tarea: el id debe ser un mecánico activo y el nombre lo pone el servidor.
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

-- 2026-12-21: audio corto del taller en el link mágico del cliente.
-- Solo se expone si es audio en base64 y no pasa de ~900 KB; el resto de
-- datos internos (teléfono, costes, historial) sigue sin salir al cliente.
create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
  'matricula',o.matricula,'cliente',o.cliente,'averia',o.averia,'taller',o.taller,
  'foto_url',o.foto_url,'lineas',o.lineas,'base',o.base,'iva',o.iva,'total',o.total,
  'estado',o.estado,'aprobado_cliente',o.aprobado_cliente,'aprobado_at',o.aprobado_at,
  'factura_numero',o.factura_numero,
  'fotos',coalesce(o.datos->'fotos','[]'::jsonb),
  'cobro',coalesce(o.datos->'cobro','{}'::jsonb),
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
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

-- 2026-12-21 v26: si hay factura emitida, el link del cliente enseña FACTURA
-- (número, fecha y pagado) en vez del presupuesto de aprobación.
create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
  'matricula',o.matricula,'cliente',o.cliente,'averia',o.averia,'taller',o.taller,
  'foto_url',o.foto_url,'lineas',o.lineas,'base',o.base,'iva',o.iva,'total',o.total,
  'estado',o.estado,'aprobado_cliente',o.aprobado_cliente,'aprobado_at',o.aprobado_at,
  'factura_numero',o.factura_numero,
  'factura_at',o.datos->>'factura_at',
  'pagado',coalesce((select sum(round((p->>'importe')::numeric,2))
    from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0),
  'fotos',coalesce(o.datos->'fotos','[]'::jsonb),
  'cobro',coalesce(o.datos->'cobro','{}'::jsonb),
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
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

-- ===== v45/v46 (2026-12-24): factura atómica + PIN jefe en servidor =====
-- Idempotente: se puede ejecutar varias veces. La app funciona sin esto
-- (índice único + reintento, y taller_login para el PIN jefe); con esto,
-- el número lo asigna el servidor en una sola transacción bloqueada.
create unique index if not exists ordenes_factura_unica
  on public.ordenes(factura_numero) where factura_numero is not null;

create or replace function public.panel_emitir_factura(p_sesion text,p_orden_id uuid)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; o public.ordenes; v_ano text; v_num int; v_factura text;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol='mecanico' then raise exception 'El mecánico no emite facturas'; end if;
 -- Un solo emisor a la vez en todo el taller: sin duplicados entre móviles.
 perform pg_advisory_xact_lock(hashtext('asentra_emitir_factura'));
 select * into o from ordenes where id=p_orden_id for update;
 if not found then raise exception 'Orden no encontrada'; end if;
 if o.factura_numero is not null and o.factura_numero<>'' then
   return jsonb_build_object('factura_numero',o.factura_numero,'ya_existia',true);
 end if;
 v_ano=to_char(now(),'YYYY');
 select coalesce(max((substring(factura_numero from '^F-'||v_ano||'-([0-9]+)$'))::int),0)+1
   into v_num from ordenes where factura_numero like 'F-'||v_ano||'-%';
 v_factura='F-'||v_ano||'-'||lpad(v_num::text,4,'0');
 update ordenes set factura_numero=v_factura,
   datos=coalesce(datos,'{}'::jsonb)||jsonb_build_object('factura_at',now()),
   estado=case when estado in ('cobrado','entregado') then estado else 'facturado' end,
   updated_at=now()
  where id=o.id;
 return jsonb_build_object('factura_numero',v_factura,'ya_existia',false);
end $$;

-- Valida que un PIN es de un jefe (PIN del taller o empleado jefe activo)
-- sin crear sesión nueva. Recepción y mecánico nunca devuelven ok.
create or replace function public.panel_validar_pin_jefe(p_sesion text,p_pin text)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record; c public.taller_config; e public.empleados;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if coalesce(p_pin,'') !~ '^[0-9]{4,8}$' then
   return jsonb_build_object('ok',false,'error','PIN de 4 a 8 dígitos');
 end if;
 select * into c from taller_config where id=1;
 if c.pin_bloqueado_hasta is not null and c.pin_bloqueado_hasta>now() then
   return jsonb_build_object('ok',false,'error','Demasiados intentos. Espera unos minutos.');
 end if;
 if c.pin_hash is not null
    and c.pin_hash=encode(digest(p_pin,'sha256'),'hex') then
   return jsonb_build_object('ok',true,'nombre','Jefe');
 end if;
 select * into e from empleados
  where activo and rol='jefe'
    and pin_busqueda=encode(digest(p_pin,'sha256'),'hex')
    and pin_hash=crypt(p_pin,pin_hash) limit 1;
 if found then return jsonb_build_object('ok',true,'nombre',e.nombre); end if;
 return jsonb_build_object('ok',false,'error','Ese PIN no es de un jefe');
end $$;

grant execute on function public.panel_emitir_factura(text,uuid),
  public.panel_validar_pin_jefe(text,text) to anon,authenticated;

-- Excepción de tarea para el mecánico: el PIN del jefe ya se validó con
-- panel_validar_pin_jefe; esta RPC deja la tarea en curso y sella historial.
-- Solo la puede llamar la sesión del mecánico dueño de la tarea.
drop function if exists public.panel_tarea_excepcion_jefe(text,uuid,int,text,text);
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
 if not coalesce((v_jefe->>'ok')::boolean,false) then
   raise exception '%',coalesce(v_jefe->>'error','Ese PIN no es de un jefe'); end if;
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


-- ===== v47 (2026-12-24): anti-duplicados al crear coche =====
-- Idempotente. El token del cliente nace una vez por formulario en la app
-- (doble toque/reintento/cola reusan el mismo); este índice único lo hace
-- imposible de duplicar también entre móviles. Si hubiera tokens repetidos
-- de antes, la creación del índice fallará: revisar duplicados primero con
--   select token,count(*) from public.ordenes group by token having count(*)>1;
create unique index if not exists ordenes_token_unico
  on public.ordenes(token) where token is not null and token<>'';
-- Aviso de matrícula abierta: búsqueda rápida de coches no entregados.
create index if not exists ordenes_matricula_abierta
  on public.ordenes(upper(replace(matricula,' ',''))) where estado<>'entregado';

-- ===== v49 (2026-12-24): solicitud de cita desde el enlace del cliente =====
-- Idempotente. PENDIENTE DE APLICAR en Supabase (sin conector autorizado):
-- hasta aplicarlo, el cliente ve un aviso honesto y no se guarda ninguna
-- cita falsa. La cita vive en ordenes.datos.cita_solicitud del coche cuyo
-- token usa el cliente (enlace personal, no público abierto). El taller
-- confirma/rechaza desde Agenda con panel_guardar_orden (ya existente);
-- al confirmar pone datos.cita + elevador libre. Nada se envía solo.
create or replace function public.cliente_ver(p_token text) returns jsonb
language sql security definer set search_path=public,extensions as $$
 select jsonb_build_object(
  'matricula',o.matricula,'cliente',o.cliente,'averia',o.averia,'taller',o.taller,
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
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;

create or replace function public.cliente_solicitar_cita(p_token text,p_solicitud jsonb)
returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare o public.ordenes; v_nombre text; v_tel text; v_mat text; v_servicio text;
 v_cuando_txt text; v_cuando timestamp; v_ahora timestamp; v_ocupadas int; v_sol jsonb;
begin
 if p_token is null or length(p_token)<32 then raise exception 'Enlace no encontrado'; end if;
 select * into o from ordenes where token=p_token for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
 if coalesce(o.datos->'cita_solicitud'->>'estado','')='pendiente' then
   raise exception 'Ya tienes una solicitud de cita pendiente. El taller te confirmará; si necesitas cambiarla, llámale.';
 end if;
 -- Anti-spam suave: una solicitud cada 10 minutos por enlace.
 if coalesce(o.datos->'cita_solicitud'->>'creada_at','') ~ '^\d{4}-\d{2}-\d{2}'
    and (o.datos->'cita_solicitud'->>'creada_at')::timestamptz > now()-interval '10 minutes' then
   raise exception 'Espera unos minutos antes de pedir otra cita.';
 end if;
 v_nombre=trim(coalesce(p_solicitud->>'nombre',''));
 v_tel=regexp_replace(coalesce(p_solicitud->>'telefono',''),'\D','','g');
 if v_tel like '0034%' then v_tel=substring(v_tel from 5); end if;
 if length(v_tel)=11 and v_tel like '34%' then v_tel=substring(v_tel from 3); end if;
 v_mat=upper(regexp_replace(coalesce(p_solicitud->>'matricula',''),'[^A-Za-z0-9]','','g'));
 v_servicio=trim(coalesce(p_solicitud->>'servicio',''));
 v_cuando_txt=trim(coalesce(p_solicitud->>'cuando',''));
 if length(v_nombre)<2 or length(v_nombre)>80 then raise exception 'Pon tu nombre'; end if;
 if v_tel !~ '^[6789][0-9]{8}$' then raise exception 'Pon un teléfono español de 9 dígitos'; end if;
 if length(v_mat)<5 or length(v_mat)>10 then raise exception 'Pon la matrícula del coche'; end if;
 if v_servicio not in ('Aceite y filtros','Frenos','Pre-ITV','Diagnóstico / avería',
   'Neumáticos','Aire acondicionado','Revisión general','Otro') then
   raise exception 'Elige qué necesita el coche'; end if;
 if v_cuando_txt !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$' then
   raise exception 'Elige día y hora'; end if;
 v_cuando=v_cuando_txt::timestamp;
 v_ahora=(now() at time zone 'Europe/Madrid')::timestamp;
 if extract(minute from v_cuando) not in (0,30) then
   raise exception 'Elige hora en punto o y media'; end if;
 if extract(hour from v_cuando)<8 or extract(hour from v_cuando)>=20 then
   raise exception 'Las citas son de 8:00 a 19:30'; end if;
 if extract(dow from v_cuando)=0 then
   raise exception 'El domingo el taller está cerrado. Elige otro día.'; end if;
 if v_cuando < v_ahora+interval '30 minutes' then
   raise exception 'Elige una hora con al menos 30 minutos de margen'; end if;
 if v_cuando > v_ahora+interval '60 days' then
   raise exception 'Solo se puede pedir cita hasta dentro de 60 días'; end if;
 -- Sin solapes: dos elevadores. Cuentan citas confirmadas y solicitudes
 -- pendientes de otros coches en la misma hora (ventana de 60 minutos).
 select count(*) into v_ocupadas from ordenes x
  where x.id<>o.id and (
   (coalesce(x.datos->>'cita','') ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}'
     and abs(extract(epoch from ((x.datos->>'cita')::timestamp - v_cuando)))<3600)
   or (coalesce(x.datos->'cita_solicitud'->>'estado','')='pendiente'
     and coalesce(x.datos->'cita_solicitud'->>'cuando','') ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}'
     and abs(extract(epoch from ((x.datos->'cita_solicitud'->>'cuando')::timestamp - v_cuando)))<3600));
 if v_ocupadas>=2 then
   raise exception 'Esa hora ya está completa. Elige otra hora, por favor.'; end if;
 v_sol=jsonb_build_object('estado','pendiente','nombre',v_nombre,'telefono',v_tel,
  'matricula',v_mat,'servicio',v_servicio,'cuando',v_cuando_txt,
  'nota',left(trim(coalesce(p_solicitud->>'nota','')),300),
  'creada_at',now(),'canal','enlace_cliente');
 update ordenes set
  datos=coalesce(datos,'{}'::jsonb)||jsonb_build_object('cita_solicitud',v_sol),
  historial=coalesce(historial,'[]'::jsonb)||jsonb_build_array(jsonb_build_object(
   'cuando',now(),'quien','Cliente',
   'que','Solicitud de cita: '||v_servicio||' · '||v_cuando_txt||' · '||v_mat,
   'porque','Enlace del cliente, pendiente de confirmar')),
  updated_at=now()
 where id=o.id;
 return cliente_ver(p_token);
end $$;
grant execute on function public.cliente_ver(text),
  public.cliente_solicitar_cita(text,jsonb) to anon,authenticated;

-- ============================================================
-- Asentra v54 (2026-12-24) · auditoría Grok código
-- LISTO PARA PEGAR en Supabase SQL Editor. NO aplicado desde Muse
-- (sin conector Supabase autorizado): no afirmar aplicado.
-- Idempotente. Aplicar DESPUÉS de sql-v45-v49.sql (o usar el combinado
-- sql-v45-v54.sql). La app funciona antes con respaldos honestos.
-- ============================================================
begin;
create table if not exists public.pin_intentos_hash(
 pin_hash text primary key, intentos int not null default 0,
 bloqueado_hasta timestamptz, actualizado_at timestamptz not null default now());
revoke all on public.pin_intentos_hash from anon,authenticated;

create or replace function public.panel_listar(p_sesion text) returns setof jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare u record;
begin
 select * into u from sesion_usuario(p_sesion);
 if not found then raise exception 'Sesión caducada'; end if;
 if u.rol<>'mecanico' then
   -- v54: abiertos/sin cobrar SIEMPRE + últimos 100 cerrados/cobrados.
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
 -- Mecánico: solo coches con alguna tarea suya; sin token, teléfono, precios,
 -- pagos, factura, firma ni cobro. Las líneas ajenas quedan como hueco para
 -- no mover los índices de sus tareas.
 return query
 select jsonb_build_object(
   'id',o.id,'token','','taller',o.taller,'matricula',o.matricula,
   'cliente',o.cliente,'telefono','','averia',o.averia,'foto_url',null,
   'lineas',coalesce((select jsonb_agg(
      case when coalesce(nullif(l->>'asignado_id',''),o.datos->>'mecanico_id')=u.empleado_id::text
        then jsonb_build_object('concepto',l->>'concepto','precio',0,
          'aprobada',coalesce((l->>'aprobada')::boolean,false),
          'estado_tarea',coalesce(l->>'estado_tarea','pendiente'),
          'asignado_id',u.empleado_id,'asignado_nombre',u.nombre)
        else jsonb_build_object('concepto','Otra tarea','precio',0,'aprobada',false,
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

create or replace function public.taller_login(p_pin text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text; e public.empleados; v_es_jefe boolean; v_hash text;
begin
 -- v54: bloqueo por PIN intentado, nunca global del taller: un PIN
 -- correcto distinto nunca queda bloqueado por fallos de otro.
 v_hash=encode(digest(coalesce(p_pin,''),'sha256'),'hex');
 if exists(select 1 from pin_intentos_hash where pin_hash=v_hash and bloqueado_hasta>now()) then
   raise exception 'Demasiados intentos con ese PIN. Espera unos minutos.'; end if;
 select exists(select 1 from taller_config where id=1
   and pin_hash=encode(digest(coalesce(p_pin,''),'sha256'),'hex')) into v_es_jefe;
 if not v_es_jefe then
   select * into e from empleados
    where activo and pin_busqueda=encode(digest(coalesce(p_pin,''),'sha256'),'hex')
      and pin_hash=crypt(coalesce(p_pin,''),pin_hash)
    limit 1;
 end if;
 if not v_es_jefe and e.id is null then
   insert into pin_intentos_hash(pin_hash,intentos,bloqueado_hasta) values(v_hash,1,null)
    on conflict(pin_hash) do update set intentos=pin_intentos_hash.intentos+1,
     bloqueado_hasta=case when pin_intentos_hash.intentos+1>=5 then now()+interval '5 minutes' else pin_intentos_hash.bloqueado_hasta end,
     actualizado_at=now();
   raise exception 'PIN incorrecto';
 end if;
 delete from pin_intentos_hash where pin_hash=v_hash;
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

-- Snapshot inmutable de aprobación + líneas nuevas sin aprobar (servidor)
create or replace function public.snapshot_aprobacion(p_lineas jsonb,p_por text)
returns jsonb language sql immutable set search_path=public,extensions as $$
 select jsonb_build_object('cuando',now(),'por',p_por,
  'lineas',coalesce((select jsonb_agg(jsonb_build_object('concepto',l->>'concepto',
    'precio_sin_iva',round(coalesce((l->>'precio')::numeric,0),2))) from jsonb_array_elements(p_lineas) l),'[]'::jsonb),
  'base',round(coalesce((select sum(round(coalesce((l->>'precio')::numeric,0),2)) from jsonb_array_elements(p_lineas) l),0),2),
  'iva',round(coalesce((select sum(round(coalesce((l->>'precio')::numeric,0),2)) from jsonb_array_elements(p_lineas) l),0)*0.21,2),
  'total',round(coalesce((select sum(round(coalesce((l->>'precio')::numeric,0),2)) from jsonb_array_elements(p_lineas) l),0)*1.21,2));
$$;
revoke execute on function public.snapshot_aprobacion(jsonb,text) from public,anon,authenticated;

create or replace function public.cliente_aprobar(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare v jsonb; o public.ordenes; v_nuevas jsonb;
begin
 select * into o from ordenes where token=p_token for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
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
 select * into o from ordenes where token=p_token for update;
 if not found then raise exception 'Enlace no encontrado'; end if;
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

-- Proteger snapshot y presupuesto ya facturado ante guardados del panel
create or replace function public.ordenes_proteger_v54() returns trigger
language plpgsql set search_path=public,extensions as $$
declare v_old int; v_new int;
begin
 if old.factura_numero is not null and old.factura_numero<>''
    and new.lineas is distinct from old.lineas then
   raise exception 'Ya hay resumen emitido (%): el presupuesto no se cambia',old.factura_numero; end if;
 v_old=jsonb_array_length(coalesce(old.datos->'aprobaciones_snapshot','[]'::jsonb));
 v_new=jsonb_array_length(coalesce(new.datos->'aprobaciones_snapshot','[]'::jsonb));
 if v_new<v_old then
   new.datos=coalesce(new.datos,'{}'::jsonb)||jsonb_build_object(
     'aprobaciones_snapshot',old.datos->'aprobaciones_snapshot'); end if;
 return new;
end $$;
drop trigger if exists ordenes_proteger_v54 on public.ordenes;
create trigger ordenes_proteger_v54 before update on public.ordenes
 for each row execute function public.ordenes_proteger_v54();

grant execute on function public.taller_login(text),public.panel_listar(text),
 public.cliente_aprobar(text),public.cliente_aprobar_tarea(text,int) to anon,authenticated;
commit;

-- v54b: cliente ve nombre real configurado, nunca Taller Demo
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
  'descuento_recordatorios',coalesce((c.modulos->'comercial'->>'descuento_recordatorios')::numeric,10))
 from ordenes o cross join taller_config c
 where o.token=p_token and c.id=1;
$$;
grant execute on function public.cliente_ver(text) to anon,authenticated;
commit;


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
 select * into o from ordenes where token=p_token for update;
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
 select * into o from ordenes where token=p_token for update;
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
