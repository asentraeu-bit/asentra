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
