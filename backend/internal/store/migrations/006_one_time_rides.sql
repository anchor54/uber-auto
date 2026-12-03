-- R6 + D6: one-time rides. A one-time ride is a rides row with no series
-- (kind = 'one_time') that carries its own route, type and trip time; the
-- ride lifecycle, R2 tracking, payment and rating are unchanged. Offers get
-- their window and radius per round; drivers get the one-time switch; riders
-- get saved places.

alter table rides
  add column kind text not null default 'series' check (kind in ('series', 'one_time')),
  add column city text,
  add column pickup_lat double precision,
  add column pickup_lng double precision,
  add column pickup_label text,
  add column drop_lat double precision,
  add column drop_lng double precision,
  add column drop_label text,
  -- The ride type as in ride_type_config ('auto', 'cab_sedan', ...), and
  -- the cab class split out ('sedan') for cabs.
  add column vehicle_type text,
  add column cab_class text check (cab_class in ('hatchback', 'sedan', 'suv')),
  add column distance_km numeric(6, 1),
  add column trip_minutes int,
  add column usual_payment text check (usual_payment in ('upi', 'cash')),
  add column booked_for text check (booked_for in ('now', 'later')),
  add column cancel_reason text,
  add column cancelled_at timestamptz,
  add column cancelled_by text check (cancelled_by in ('rider', 'driver', 'support')),
  -- "Try again" after a failed ride makes a new ride; it points back here.
  add column retry_of uuid references rides (id);

-- Series rides keep reading their series (the columns above stay null);
-- a one-time ride has no series and carries everything itself.
alter table rides add constraint rides_one_time_fields check (
  kind = 'series'
  or (series_id is null and slot_id is null and city is not null
      and pickup_lat is not null and pickup_lng is not null and drop_lat is not null and drop_lng is not null
      and vehicle_type is not null and trip_minutes is not null and booked_for is not null));

-- One now-ride at a time per rider, searching or on the way (backs up
-- 409 active_one_time_exists).
create unique index rides_one_active_now on rides (rider_id)
  where kind = 'one_time' and booked_for = 'now' and status in ('needs_driver', 'on_the_way');
create index rides_kind_idx on rides (kind, status) where kind = 'one_time';

-- A one-time ride isn't a cover: is_cover is only for series rides driven
-- by someone other than the slot's driver.
create or replace function rides_cover_fields() returns trigger language plpgsql as $$
begin
  if new.driver_id is null or new.kind = 'one_time' then
    new.is_cover := false;
  elsif tg_op = 'INSERT' or new.driver_id is distinct from old.driver_id then
    new.is_cover := new.slot_id is null
      or not exists (select 1 from series_slots s where s.id = new.slot_id and s.driver_id = new.driver_id);
  end if;
  if new.status not in ('needs_driver', 'failed') then
    new.needs_driver_reason := null;
  end if;
  return new;
end $$;

-- Window and radius, set per round (one-time now-rides: 30 s and 5/8/12 km;
-- everything else: the 5- or 15-minute window and no radius).
alter table offers
  add column window_seconds int,
  add column radius_km numeric(5, 1);

-- The one-time switch (D6.0). Turned off by On my way and by the sweeper
-- when the location is over 10 minutes old.
alter table drivers
  add column one_time_on boolean not null default false,
  add column one_time_on_at timestamptz;
create index drivers_one_time_idx on drivers (vehicle_type) where one_time_on;

-- Home, Office and up to 5 more.
create table saved_places (
  id uuid primary key default gen_random_uuid(),
  rider_id uuid not null references users (id),
  label text not null,
  lat double precision not null,
  lng double precision not null,
  address text not null default '',
  created_at timestamptz not null default now(),
  unique (rider_id, label)
);
