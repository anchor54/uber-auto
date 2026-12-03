-- R5: account and ending a series. A scheduled end keeps the series active
-- until its last ride (ends_on is that ride's local date; the sweeper's
-- end_series makes it ended after local midnight). The end reason is kept
-- so drop-outs can be explained; ended_at is when the series became ended.
-- Rides cancelled by an end keep their row with cancel_reason
-- 'series_ended', so an undo ("Keep my commute") can restore them and the
-- unique (slot_id, local_date) stops generation recreating them.

alter table series
  add column ends_on date,
  add column end_reason text,
  add column ended_at timestamptz,
  -- The ride chosen as the last one (null for "End now"): "Keep my
  -- commute" is allowed until it starts.
  add column end_last_ride_id uuid references rides (id),
  add column end_requested_at timestamptz;
create index series_ends_on_idx on series (ends_on) where ends_on is not null and status in ('active', 'paused', 'no_driver_found');

-- How a sent outbox row went: 'delivered', or 'no_device' when the user
-- had no registered device (e.g. signed out), so the push went nowhere.
alter table notification_outbox add column outcome text;
