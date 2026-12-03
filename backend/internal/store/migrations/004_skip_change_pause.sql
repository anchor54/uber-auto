-- R3: skip, change and pause. Why a ride was skipped, the pauses, and the
-- driver a slot offer must not go back to.

alter table rides
  add column skip_reason text check (skip_reason in ('rider', 'pause'));
alter table rides add constraint rides_skip_reason_only_skipped
  check (skip_reason is null or status = 'skipped');

-- A pause covers from_date up to the day before back_on (local dates).
-- closed_at is set once it is over (back_on reached, or cancelled), so the
-- partial unique index allows one running or future pause per series.
create table series_pauses (
  id uuid primary key default gen_random_uuid(),
  series_id uuid not null references series (id),
  from_date date not null,
  back_on date not null,
  created_by uuid references users (id),
  created_at timestamptz not null default now(),
  ended_early_at timestamptz,
  cancelled_at timestamptz,
  closed_at timestamptz,
  check (back_on > from_date)
);
create unique index series_pauses_one_open on series_pauses (series_id) where closed_at is null;
create index series_pauses_series_idx on series_pauses (series_id, from_date);

-- A slot offer (a weekday's time changed and its driver can't make it) is
-- not offered to the driver who had the slot.
alter table offers add column exclude_driver_id uuid references drivers (user_id);

create index rides_slot_date_idx on rides (slot_id, local_date);
