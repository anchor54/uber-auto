-- D5: subscription renewal. A live driver whose month isn't paid by the 4th
-- is paused on the first sweep after the grace; their rides in the next 7
-- days go to covers and their slots are held for them until hold_until,
-- then released. The renewal timeline is found from drivers.subscription_until
-- and these markers (no deadlines table).

-- Set on pause; cleared on reactivation.
alter table drivers
  add column paused_at timestamptz,
  add column hold_until date;
create index drivers_paused_idx on drivers (hold_until) where status = 'paused';

-- One row per reminder sent: the key makes each reminder go once.
create table subscription_reminders (
  driver_id uuid not null references drivers (user_id),
  -- The month the fee is for (its first day).
  period_start date not null,
  kind text not null check (kind in ('before_due', 'due', 'last_day')),
  sent_at timestamptz not null,
  primary key (driver_id, period_start, kind)
);

-- A paused driver's rides and slots go to other drivers: reason driver_paused.
alter table offers drop constraint offers_reason_check;
alter table offers add constraint offers_reason_check check (reason in ('leave', 'gave_up', 'no_on_my_way', 'rider_change',
  'no_slot_driver', 'slot_released', 'day_off_change', 'driver_paused'));
alter table rides drop constraint rides_needs_driver_reason_check;
alter table rides add constraint rides_needs_driver_reason_check check (needs_driver_reason in ('leave', 'gave_up', 'no_on_my_way',
  'rider_change', 'no_slot_driver', 'slot_released', 'day_off_change', 'driver_paused'));
