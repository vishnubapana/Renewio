-- Harden Security-Scanner for anonymous sign-ins.
-- Anonymous JWTs use the `authenticated` Postgres role; defend in depth beyond RLS.

-- 1) SECURITY DEFINER helpers must not be callable via Data API / RPC.
revoke all on function public.handle_new_user() from public, anon, authenticated;
grant execute on function public.handle_new_user() to postgres, service_role;

do $$
begin
  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'rls_auto_enable'
      and pg_get_function_identity_arguments(p.oid) = ''
  ) then
    execute 'revoke all on function public.rls_auto_enable() from public, anon, authenticated';
    execute 'grant execute on function public.rls_auto_enable() to postgres, service_role';
  end if;
end $$;

-- 2) Pin search_path on latest_report; hide from unauthenticated callers.
create or replace function public.latest_report(p_sha text, p_policy text default 'v1')
returns public.security_reports
language sql
stable
set search_path = public
as $$
  select *
  from public.security_reports
  where artifact_id = p_sha
    and policy_version = p_policy
    and revoked_at is null
    and (expires_at is null or expires_at > now())
  order by created_at desc
  limit 1;
$$;

revoke all on function public.latest_report(text, text) from public, anon;
grant execute on function public.latest_report(text, text) to authenticated, service_role;

-- 3) profiles UPDATE must not allow reassignment of user_id.
drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- Prefer (select auth.uid()) form on ownership policies (initplan-friendly).
drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own on public.profiles
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists profiles_insert_own on public.profiles;
create policy profiles_insert_own on public.profiles
  for insert to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists user_approvals_own_all on public.user_approvals;
create policy user_approvals_own_all on public.user_approvals
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists user_tracked_own_all on public.user_tracked_artifacts;
create policy user_tracked_own_all on public.user_tracked_artifacts
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists scan_quotas_own_select on public.scan_quotas;
create policy scan_quotas_own_select on public.scan_quotas
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists audit_read_own on public.audit_events;
create policy audit_read_own on public.audit_events
  for select to authenticated
  using (actor_user_id = (select auth.uid()));

-- 4) Table privileges: unauthenticated `anon` key gets nothing.
--    Signed-in (including anonymous JWT) only gets what RLS policies allow.
revoke all on all tables in schema public from anon;
revoke all on all tables in schema public from authenticated;

grant select on
  public.repos,
  public.releases,
  public.artifacts,
  public.policies,
  public.scan_jobs,
  public.security_reports,
  public.findings
to authenticated;

grant select, insert, update on public.profiles to authenticated;
grant select, insert, update, delete on public.user_approvals to authenticated;
grant select, insert, update, delete on public.user_tracked_artifacts to authenticated;
grant select on public.scan_quotas to authenticated;
grant select on public.audit_events to authenticated;
