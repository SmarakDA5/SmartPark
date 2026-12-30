-- 1. Registered ESP32-CAM nodes (with GPS coordinates for proximity search)
create table if not exists public.devices (
  device_id text primary key,
  location text not null,
  latitude double precision not null default 0.0,
  longitude double precision not null default 0.0,
  board_aspect real not null default 1.5,
  active_slots int not null default 8,
  occupied_mask int not null default 0,
  cam_online boolean not null default false,
  last_scan_id int not null default 0,
  updated_at timestamptz not null default now()
);

alter table public.devices
  add column if not exists latitude double precision not null default 0.0,
  add column if not exists longitude double precision not null default 0.0,
  add column if not exists board_aspect real not null default 1.5;

-- 2. Per-device parking slots with full layout geometry
create table if not exists public.parking_slots (
  device_id text not null references public.devices(device_id) on delete cascade,
  slot_index int not null check (slot_index between 0 and 7),
  status text not null check (status in ('empty', 'parked')) default 'empty',
  is_occupied boolean not null default false,
  pos_x real not null default 0.0,
  pos_y real not null default 0.0,
  slot_w real not null default 0.12,
  slot_h real not null default 0.22,
  angle_deg real not null default 0.0,
  updated_at timestamptz not null default now(),
  primary key (device_id, slot_index)
);

alter table public.parking_slots
  add column if not exists slot_w real not null default 0.12,
  add column if not exists slot_h real not null default 0.22,
  add column if not exists angle_deg real not null default 0.0;

-- Drop redundant index (primary key (device_id, slot_index) already indexes these exact columns)
drop index if exists public.idx_parking_slots_device;

-- 3. Atomic write RPC called directly by each ESP32-CAM
drop function if exists public.sync_device_parking_state(text, text, int, text, boolean, int);
drop function if exists public.sync_device_parking_state(text, text, double precision, double precision, int, text, boolean, int);

create or replace function public.sync_device_parking_state(
  p_device_id text,
  p_location text,
  p_lat double precision,
  p_lng double precision,
  p_mask int,
  p_slots_json text,
  p_cam_online boolean,
  p_scan_id int
)
returns void
language plpgsql
as $$
declare
  slot_arr jsonb;
  slot_el jsonb;
  i int;
  occ boolean;
  px real;
  py real;
  sw real;
  sh real;
  ang real;
begin
  -- Status-only update (e.g., boot-time camera fault) preserves existing slot rows
  if p_slots_json is null then
    insert into public.devices (
      device_id, location, latitude, longitude, cam_online, updated_at
    )
    values (p_device_id, p_location, p_lat, p_lng, p_cam_online, now())
    on conflict (device_id) do update
      set location   = excluded.location,
          latitude   = excluded.latitude,
          longitude  = excluded.longitude,
          cam_online = excluded.cam_online,
          updated_at = now();
    return;
  end if;

  slot_arr := p_slots_json::jsonb;
  if jsonb_typeof(slot_arr) <> 'array' or jsonb_array_length(slot_arr) <> 8 then
    raise exception 'p_slots_json must be a JSON array with 8 slot entries';
  end if;

  insert into public.devices (
    device_id, location, latitude, longitude,
    board_aspect, active_slots, occupied_mask, cam_online, last_scan_id, updated_at
  )
  values (p_device_id, p_location, p_lat, p_lng, 1.5, 8, p_mask, p_cam_online, p_scan_id, now())
  on conflict (device_id) do update
    set location      = excluded.location,
        latitude      = excluded.latitude,
        longitude     = excluded.longitude,
        board_aspect  = excluded.board_aspect,
        occupied_mask = excluded.occupied_mask,
        cam_online    = excluded.cam_online,
        last_scan_id  = excluded.last_scan_id,
        updated_at    = now();

  for i in 0..7 loop
    occ     := ((p_mask >> i) & 1) = 1;
    slot_el := slot_arr -> i;
    px      := ((slot_el ->> 0)::real) / 1000.0;
    py      := ((slot_el ->> 1)::real) / 1000.0;
    sw      := coalesce((slot_el ->> 2)::real / 1000.0, 0.12);
    sh      := coalesce((slot_el ->> 3)::real / 1000.0, 0.22);
    ang     := coalesce((slot_el ->> 4)::real, 0.0);

    insert into public.parking_slots (
      device_id, slot_index, status, is_occupied,
      pos_x, pos_y, slot_w, slot_h, angle_deg, updated_at
    )
    values (
      p_device_id,
      i,
      case when occ then 'parked' else 'empty' end,
      occ,
      px, py, sw, sh, ang,
      now()
    )
    on conflict (device_id, slot_index) do update
      set status      = excluded.status,
          is_occupied = excluded.is_occupied,
          pos_x       = excluded.pos_x,
          pos_y       = excluded.pos_y,
          slot_w      = excluded.slot_w,
          slot_h      = excluded.slot_h,
          angle_deg   = excluded.angle_deg,
          updated_at  = now();
  end loop;
end;
$$;

-- 4. Single-query proximity RPC called by Render
--    Returns online lots with >= 1 free slot within straight-line radius,
--    bundled with full slot geometry & occupancy for offline tap rendering.
create or replace function public.find_nearby_available_lots(
  p_user_lat double precision,
  p_user_lng double precision,
  p_max_radius_m double precision,
  p_limit int default 25
)
returns jsonb
language sql
stable
as $$
  with candidates as (
    select
      d.device_id,
      d.location,
      d.latitude,
      d.longitude,
      d.cam_online,
      d.board_aspect,
      d.active_slots,
      st.occ_cnt,
      st.free_cnt,
      d.last_scan_id,
      d.updated_at,
      st.slots_json,
      round(
        2.0 * 6371000.0 * asin(
          sqrt(
            least(1.0, greatest(0.0,
              power(sin(radians(d.latitude - p_user_lat) / 2.0), 2) +
              cos(radians(p_user_lat)) * cos(radians(d.latitude)) *
              power(sin(radians(d.longitude - p_user_lng) / 2.0), 2)
            ))
          )
        )
      )::int as straight_line_m
    from public.devices d
    join lateral (
      select
        count(*)::int as total_cnt,
        count(*) filter (where s.is_occupied)::int as occ_cnt,
        count(*) filter (where not s.is_occupied)::int as free_cnt,
        jsonb_agg(
          jsonb_build_object(
            'slot_index',  s.slot_index,
            'status',      s.status,
            'is_occupied', s.is_occupied,
            'pos_x',       s.pos_x,
            'pos_y',       s.pos_y,
            'slot_w',      s.slot_w,
            'slot_h',      s.slot_h,
            'angle_deg',   s.angle_deg
          )
          order by s.slot_index
        ) as slots_json
      from public.parking_slots s
      where s.device_id = d.device_id
    ) st on true
    where d.cam_online = true
      and st.total_cnt > 0
      and st.free_cnt > 0
      and d.latitude between -90.0 and 90.0
      and d.longitude between -180.0 and 180.0
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'device_id',       c.device_id,
        'location',        c.location,
        'latitude',        c.latitude,
        'longitude',       c.longitude,
        'cam_online',      c.cam_online,
        'board_aspect',    c.board_aspect,
        'active_slots',    c.active_slots,
        'occupied_count',  c.occ_cnt,
        'free_count',      c.free_cnt,
        'last_scan_id',    c.last_scan_id,
        'updated_at',      c.updated_at,
        'straight_line_m', c.straight_line_m,
        'slots',           c.slots_json
      )
      order by c.straight_line_m asc
    ),
    '[]'::jsonb
  )
  from (
    select *
    from candidates
    where straight_line_m <= p_max_radius_m
    order by straight_line_m asc
    limit greatest(1, least(coalesce(p_limit, 25), 25))
  ) c;
$$;

-- 5. Single-lot manual refresh RPC (Neon only, zero ORS API cost)
create or replace function public.get_lot_snapshot(p_device_id text)
returns jsonb
language sql
stable
as $$
  select jsonb_build_object(
    'device_id',      d.device_id,
    'location',       d.location,
    'latitude',       d.latitude,
    'longitude',      d.longitude,
    'cam_online',     d.cam_online,
    'board_aspect',   d.board_aspect,
    'active_slots',   d.active_slots,
    'occupied_count', coalesce(st.occ_cnt, 0),
    'free_count',     coalesce(st.free_cnt, 0),
    'last_scan_id',   d.last_scan_id,
    'updated_at',     d.updated_at,
    'slots',          coalesce(st.slots_json, '[]'::jsonb)
  )
  from public.devices d
  left join lateral (
    select
      count(*) filter (where s.is_occupied)::int as occ_cnt,
      count(*) filter (where not s.is_occupied)::int as free_cnt,
      jsonb_agg(
        jsonb_build_object(
          'slot_index',  s.slot_index,
          'status',      s.status,
          'is_occupied', s.is_occupied,
          'pos_x',       s.pos_x,
          'pos_y',       s.pos_y,
          'slot_w',      s.slot_w,
          'slot_h',      s.slot_h,
          'angle_deg',   s.angle_deg
        )
        order by s.slot_index
      ) as slots_json
    from public.parking_slots s
    where s.device_id = d.device_id
  ) st on true
  where d.device_id = p_device_id;
$$;
