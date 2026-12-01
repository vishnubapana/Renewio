-- Edge-only client access + atomic scan quotas for anonymous abuse resistance.
-- All macOS traffic goes through Edge Functions (service_role); PostgREST gets nothing.

-- 1) No direct table / RPC access for API roles (defense in depth beyond RLS).
revoke all on all tables in schema public from anon, authenticated;
revoke all on function public.latest_report(text, text) from public, anon, authenticated;
grant execute on function public.latest_report(text, text) to service_role;

-- Keep ownership RLS policies intact as belt-and-suspenders if grants are ever restored.

-- 2) Skip unused profiles for anonymous users (avoid auth.users churn bloat).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if coalesce(new.is_anonymous, false) then
    return new;
  end if;
  insert into public.profiles (user_id) values (new.id)
  on conflict do nothing;
  return new;
end;
$$;

revoke all on function public.handle_new_user() from public, anon, authenticated;
grant execute on function public.handle_new_user() to postgres, service_role;

-- 3) Atomic per-user + global scan quota consumption (service_role only).
create table if not exists public.global_scan_rate_limits (
  bucket text primary key,
  request_count int not null default 0,
  updated_at timestamptz not null default now()
);

alter table public.global_scan_rate_limits enable row level security;
-- No policies for anon/authenticated — only service_role (bypasses RLS) writes.

create or replace function public.consume_scan_quota(
  p_user_id uuid,
  p_user_limit int default 20,
  p_global_hourly_limit int default 30,
  p_global_daily_limit int default 100
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_day date := (timezone('utc', now()))::date;
  v_hour text := to_char(timezone('utc', now()), 'YYYY-MM-DD"T"HH24');
  v_day_bucket text := 'day:' || v_day::text;
  v_hour_bucket text := 'hour:' || v_hour;
  v_user_count int;
  v_hour_count int;
  v_day_count int;
begin
  if p_user_id is null then
    return jsonb_build_object('ok', false, 'error', 'missing_user');
  end if;

  -- Global hourly cap
  insert into public.global_scan_rate_limits (bucket, request_count)
  values (v_hour_bucket, 0)
  on conflict (bucket) do nothing;

  select request_count into v_hour_count
  from public.global_scan_rate_limits
  where bucket = v_hour_bucket
  for update;

  if v_hour_count >= p_global_hourly_limit then
    return jsonb_build_object(
      'ok', false,
      'error', 'global_hourly_quota_exceeded',
      'limit', p_global_hourly_limit
    );
  end if;

  -- Global daily cap
  insert into public.global_scan_rate_limits (bucket, request_count)
  values (v_day_bucket, 0)
  on conflict (bucket) do nothing;

  select request_count into v_day_count
  from public.global_scan_rate_limits
  where bucket = v_day_bucket
  for update;

  if v_day_count >= p_global_daily_limit then
    return jsonb_build_object(
      'ok', false,
      'error', 'global_daily_quota_exceeded',
      'limit', p_global_daily_limit
    );
  end if;

  -- Per-user daily quota
  insert into public.scan_quotas (user_id, day, request_count)
  values (p_user_id, v_day, 0)
  on conflict (user_id) do nothing;

  select request_count into v_user_count
  from public.scan_quotas
  where user_id = p_user_id
  for update;

  -- Reset if calendar day rolled over
  update public.scan_quotas
  set day = v_day, request_count = 0
  where user_id = p_user_id and day is distinct from v_day;

  select request_count into v_user_count
  from public.scan_quotas
  where user_id = p_user_id
  for update;

  if v_user_count >= p_user_limit then
    return jsonb_build_object(
      'ok', false,
      'error', 'daily_quota_exceeded',
      'limit', p_user_limit
    );
  end if;

  update public.scan_quotas
  set request_count = request_count + 1, day = v_day
  where user_id = p_user_id;

  update public.global_scan_rate_limits
  set request_count = request_count + 1, updated_at = now()
  where bucket = v_hour_bucket;

  update public.global_scan_rate_limits
  set request_count = request_count + 1, updated_at = now()
  where bucket = v_day_bucket;

  return jsonb_build_object(
    'ok', true,
    'user_count', v_user_count + 1,
    'hour_count', v_hour_count + 1,
    'day_count', v_day_count + 1
  );
end;
$$;

revoke all on function public.consume_scan_quota(uuid, int, int, int) from public, anon, authenticated;
grant execute on function public.consume_scan_quota(uuid, int, int, int) to service_role;

-- Ensure new tables also have no API-role grants.
revoke all on table public.global_scan_rate_limits from anon, authenticated;
