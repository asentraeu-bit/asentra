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
