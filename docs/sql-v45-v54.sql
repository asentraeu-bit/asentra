-- ============================================================
-- Asentra · Paquete SQL único v45-v49 (listo para pegar en Supabase)
-- Generado 2026-12-24 (pasada 5). NO aplicado desde Muse: sin conector
-- Supabase autorizado. Lo pega el jefe en Supabase -> SQL Editor -> Run.
--
-- ORDEN (ya viene en este orden, no reordenar):
--   1) v45/v46 factura atómica + PIN jefe en servidor
--   2) v47 anti-duplicados al crear coche (índices únicos)
--   3) v49 cita desde enlace del cliente (cliente_ver + cliente_solicitar_cita)
--   v48 no necesita SQL. La app funciona antes de aplicarlo con los
--   respaldos honestos de cada versión; al aplicarlo se activan las RPC.
--
-- IDEMPOTENTE: se puede ejecutar varias veces. Todo va en una transacción:
-- si algo falla (p. ej. tokens duplicados antiguos), no se aplica nada.
-- ============================================================

-- COMPROBACIONES ANTES (deben salir 0 filas; si sale algo, NO sigas:
-- hay duplicados antiguos que resolver a mano antes de los índices únicos)
select 'token duplicado' as aviso, token, count(*) as veces
  from public.ordenes where token is not null and token<>''
  group by token having count(*)>1;
select 'factura duplicada' as aviso, factura_numero, count(*) as veces
  from public.ordenes where factura_numero is not null
  group by factura_numero having count(*)>1;

begin;

-- Freno de seguridad: aborta toda la transacción si hay duplicados.
do $$
begin
 if exists(select 1 from public.ordenes where token is not null and token<>''
           group by token having count(*)>1) then
   raise exception 'Hay tokens de cliente duplicados: resuélvelos antes de aplicar v47';
 end if;
 if exists(select 1 from public.ordenes where factura_numero is not null
           group by factura_numero having count(*)>1) then
   raise exception 'Hay números de factura duplicados: resuélvelos antes de aplicar v45';
 end if;
end $$;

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

commit;

-- COMPROBACIONES DESPUÉS (deben salir las 5 funciones y los 3 índices)
select proname as funcion_ok from pg_proc
 where proname in ('panel_emitir_factura','panel_validar_pin_jefe',
   'panel_tarea_excepcion_jefe','cliente_ver','cliente_solicitar_cita')
 order by proname;
select indexname as indice_ok from pg_indexes
 where schemaname='public' and indexname in
   ('ordenes_factura_unica','ordenes_token_unico','ordenes_matricula_abierta')
 order by indexname;

-- ============================================================
-- ROLLBACK (solo si hiciera falta; NO ejecutar por defecto)
-- La app sigue funcionando sin estas RPC con sus respaldos, así que
-- revertir es seguro para v45-v47. OJO con cliente_ver: no lo borres,
-- porque el enlace del cliente lo necesita; para revertir v49 hay que
-- restaurar la definición anterior de cliente_ver (está en supabase.sql,
-- bloque "audio corto del taller", justo antes del bloque v45/v46).
--
-- drop function if exists public.cliente_solicitar_cita(text,jsonb);
-- drop function if exists public.panel_tarea_excepcion_jefe(text,uuid,int,text,text);
-- drop function if exists public.panel_validar_pin_jefe(text,text);
-- drop function if exists public.panel_emitir_factura(text,uuid);
-- drop index if exists public.ordenes_matricula_abierta;
-- drop index if exists public.ordenes_token_unico;
-- -- ordenes_factura_unica existía de antes como respaldo: no borrarlo.
-- ============================================================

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
   select to_jsonb(o) from ordenes o
    where o.estado<>'entregado'
       or coalesce((select sum(round((p->>'importe')::numeric,2)) from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0) < o.total
   union all
   select to_jsonb(o) from ordenes o
    where o.estado='entregado'
      and coalesce((select sum(round((p->>'importe')::numeric,2)) from jsonb_array_elements(coalesce(o.pagos,'[]'::jsonb)) p),0) >= o.total
    order by o.created_at desc limit 100;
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
 select * into o from ordenes where token=<redacted> for update;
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
 select * into o from ordenes where token=<redacted> for update;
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
