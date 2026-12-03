-- R4 + D4: a driver can't make it, and time off. Drivers' leave, why an
-- offer was opened (and who it must not go to), whether a ride is driven by
-- a cover driver, and why a ride needs a driver (the rider's R4.1 line).

-- Leave covers from_date to to_date (local dates, both included). No two
-- active (not cancelled) leaves of one driver may overlap.
create table driver_leave (
  id uuid primary key default gen_random_uuid(),
  driver_id uuid not null references drivers (user_id),
  from_date date not null,
  to_date date not null,
  created_at timestamptz not null default now(),
  changed_at timestamptz,
  cancelled_at timestamptz,
  check (to_date >= from_date),
  constraint driver_leave_no_overlap exclude using gist
    (driver_id with =, daterange(from_date, to_date, '[]') with &&)
    where (cancelled_at is null)
);
create index driver_leave_driver_idx on driver_leave (driver_id, from_date);

-- Why an offer was opened. exclude_driver_id (R3) is the driver who gave the
-- ride or slot up; the spec calls it excluded_driver_id, kept as an alias.
alter table offers add column reason text check (reason in ('leave', 'gave_up', 'no_on_my_way', 'rider_change',
  'no_slot_driver', 'slot_released', 'day_off_change'));
alter table offers add column excluded_driver_id uuid generated always as (exclude_driver_id) stored;

-- A ride driven by someone other than its slot's driver (set at assignment).
alter table rides add column is_cover boolean not null default false;
-- Why the ride went to needs_driver: same values as offers.reason.
alter table rides add column needs_driver_reason text check (needs_driver_reason in ('leave', 'gave_up', 'no_on_my_way',
  'rider_change', 'no_slot_driver', 'slot_released', 'day_off_change'));

create index rides_previous_driver_idx on rides (previous_driver_id, local_date) where previous_driver_id is not null;

-- Kept by the database so every path that hands a ride to a driver gets it
-- right: is_cover is worked out whenever the ride's driver changes (true
-- when that driver isn't the slot's driver), and the needs-driver reason is
-- dropped once the ride has a driver again (or is skipped or cancelled).
create function rides_cover_fields() returns trigger language plpgsql as $$
begin
  if new.driver_id is null then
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

create trigger rides_cover_fields before insert or update on rides
  for each row execute function rides_cover_fields();
