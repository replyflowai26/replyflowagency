-- ReplyFlow AI: restrict run transitions and the approval gate to approvers
--
-- Why this migration exists
-- ------------------------
-- The lead-approval slice (20261005000000_workflow_run_approval_state.sql)
-- introduces a human-in-the-loop gate: a hot lead is stored as a `queued` run
-- with approval_state = 'pending' and is only delivered after an owner or admin
-- approves it. The application already enforces that policy in the authenticated
-- server action (src/app/dashboard/projects/[id]/runs/[runId]/approval-actions.ts,
-- backed by src/lib/automation/lead-approval-core.ts).
--
-- Two database-level gaps let a run be moved without going through that policy:
--
--   1. public.apply_workflow_run_transition() authorizes any active *member* of
--      the organization, not an approver. No application code calls the function
--      through the authenticated branch (every caller uses the service-role admin
--      client: src/lib/automation/callback-apply.ts and
--      src/lib/automation/lead-capture-run.ts), so the permissive branch is dead
--      weight that only widens the surface.
--
--   2. The workflow_runs UPDATE policy (workflow_runs_update_member, from
--      20260816000003_automation_execution_foundation.sql) lets a plain member
--      write columns directly through PostgREST, including approval_state. A
--      member cannot trigger delivery that way (delivery runs through the
--      service-role path), but they can still falsify the recorded gate.
--
-- What this migration changes
-- ---------------------------
--   * Replaces the body of public.apply_workflow_run_transition() so the
--     authenticated branch requires private.has_org_role(org, uid, ARRAY['owner','admin']).
--     service_role callers stay trusted exactly as before. The signature, return
--     shape, grants and the create-or-replace semantics are unchanged, so this is
--     an in-place, non-breaking tightening for the only callers that exist.
--
--   * Adds a BEFORE UPDATE guard trigger on public.workflow_runs that refuses a
--     change to approval_state unless the caller is service_role (the trusted
--     backend path) or an owner/admin of the row's organization. Status
--     transitions performed by the RPC do not touch approval_state, so they are
--     unaffected.
--
-- What this migration deliberately does NOT do
-- --------------------------------------------
--   * It does not weaken, drop or recreate any RLS policy or grant. Reads and
--     ordinary member updates remain exactly as they were; only the approval
--     gate column is protected, and only for non-approvers.
--   * It does not touch status transitions exercised by members through the RPC,
--     because no such path exists.
--
-- Security model: both routines are SECURITY DEFINER with search_path pinned to
-- '' and every object fully qualified, matching the existing convention.

-- 1. Tighten the transition RPC's authenticated branch to approvers.
create or replace function public.apply_workflow_run_transition(
  p_run_id uuid,
  p_organization_id uuid,
  p_to_status text,
  p_event_type text,
  p_expected_status text default null,
  p_event_message text default null,
  p_event_payload jsonb default '{}'::jsonb,
  p_external_execution_id text default null,
  p_output jsonb default null,
  p_error_code text default null,
  p_error_message text default null,
  p_completed_at timestamptz default null,
  p_started_at timestamptz default null,
  p_last_activity_at timestamptz default null,
  p_recovery_attempts integer default null,
  p_recovery_started_at timestamptz default null,
  p_recovery_error text default null
)
returns table (
  outcome text,
  run_id uuid,
  previous_status text,
  status text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run public.workflow_runs%rowtype;
  v_from_status text;
  v_actor_user_id uuid;
begin
  v_actor_user_id := auth.uid();

  -- service_role (the internal automation paths, trusted with BYPASSRLS
  -- everywhere else) is trusted. Every other caller must be an owner or admin of
  -- the target organization: the same audiences allowed to resolve the lead
  -- approval gate in the application.
  if auth.role() <> 'service_role' then
    if v_actor_user_id is null then
      raise exception 'authentication required' using errcode = '42501';
    end if;

    if not private.has_org_role(p_organization_id, v_actor_user_id, array['owner', 'admin']) then
      raise exception 'approver role required' using errcode = '42501';
    end if;
  end if;

  if p_to_status not in ('queued', 'running', 'succeeded', 'failed', 'cancelled') then
    raise exception 'invalid target status' using errcode = '22023';
  end if;

  if p_expected_status is not null
     and p_expected_status not in ('queued', 'running', 'succeeded', 'failed', 'cancelled') then
    raise exception 'invalid expected status' using errcode = '22023';
  end if;

  if p_event_type is null or p_event_type !~ '^[a-z0-9_.:-]{2,80}$' then
    raise exception 'invalid event type' using errcode = '22023';
  end if;

  select r.*
    into v_run
    from public.workflow_runs r
   where r.id = p_run_id
     and r.organization_id = p_organization_id
     for update;

  if not found then
    raise exception 'workflow run not found' using errcode = 'P0002';
  end if;

  v_from_status := v_run.status;

  if v_from_status in ('succeeded', 'failed', 'cancelled') then
    return query
      select 'already_terminal'::text, v_run.id, v_from_status, v_run.status;
    return;
  end if;

  if p_expected_status is not null and p_expected_status <> v_from_status then
    return query
      select 'status_mismatch'::text, v_run.id, v_from_status, v_run.status;
    return;
  end if;

  if not (
       (v_from_status = 'queued'  and p_to_status in ('running', 'cancelled', 'failed'))
    or (v_from_status = 'running' and p_to_status in ('succeeded', 'failed', 'cancelled'))
  ) then
    return query
      select 'invalid_transition'::text, v_run.id, v_from_status, v_run.status;
    return;
  end if;

  update public.workflow_runs r
     set status = p_to_status,
         started_at = coalesce(p_started_at, r.started_at),
         completed_at = coalesce(p_completed_at, r.completed_at),
         last_activity_at = coalesce(p_last_activity_at, now()),
         external_execution_id = coalesce(p_external_execution_id, r.external_execution_id),
         output = coalesce(p_output, r.output),
         error_code = p_error_code,
         error_message = p_error_message,
         recovery_attempts = coalesce(p_recovery_attempts, r.recovery_attempts),
         recovery_started_at = coalesce(p_recovery_started_at, r.recovery_started_at),
         recovery_error = p_recovery_error
   where r.id = p_run_id
     and r.organization_id = p_organization_id;

  insert into public.workflow_run_events (
    organization_id,
    run_id,
    event_type,
    message,
    payload
  )
  values (
    v_run.organization_id,
    v_run.id,
    p_event_type,
    p_event_message,
    coalesce(p_event_payload, '{}'::jsonb)
  );

  return query
    select 'applied'::text, v_run.id, v_from_status, p_to_status;
end;
$$;

comment on function public.apply_workflow_run_transition(
  uuid, uuid, text, text, text, text, jsonb, text, jsonb, text, text,
  timestamptz, timestamptz, timestamptz, integer, timestamptz, text
) is
  'Atomically applies a guarded workflow run state transition and appends its workflow_run_events audit record in one transaction. Trusts service_role; authenticated callers must be an owner or admin of the target organization. Returns already_terminal / status_mismatch / invalid_transition without writing, and applied after committing both records.';

-- 2. Guard the approval gate column on the table itself, so a direct
--    PostgREST UPDATE (not just the RPC) cannot be used to falsify the gate.
create or replace function private.prevent_unauthorized_approval_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Only intervening when the approval gate actually moves keeps ordinary column
  -- updates (and RPC status transitions) untouched.
  if new.approval_state is distinct from old.approval_state then
    -- service_role (trusted backend automation) and non-PostgREST contexts
    -- (migrations, direct SQL) may change the gate. Everything else must be an
    -- owner or admin of the row's organization.
    if auth.role() = 'service_role' or auth.uid() is null then
      return new;
    end if;

    if not private.has_org_role(old.organization_id, auth.uid(), array['owner', 'admin']) then
      raise exception 'approval changes require an owner or admin' using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists workflow_runs_guard_approval_state on public.workflow_runs;

create trigger workflow_runs_guard_approval_state
before update on public.workflow_runs
for each row
execute function private.prevent_unauthorized_approval_change();

-- 3. Re-assert the existing grant posture (idempotent; CREATE OR REPLACE does
--    not alter grants, but keeping them explicit documents intent).
revoke all on function public.apply_workflow_run_transition(
  uuid, uuid, text, text, text, text, jsonb, text, jsonb, text, text,
  timestamptz, timestamptz, timestamptz, integer, timestamptz, text
) from public;

revoke all on function public.apply_workflow_run_transition(
  uuid, uuid, text, text, text, text, jsonb, text, jsonb, text, text,
  timestamptz, timestamptz, timestamptz, integer, timestamptz, text
) from anon;

grant execute on function public.apply_workflow_run_transition(
  uuid, uuid, text, text, text, text, jsonb, text, jsonb, text, text,
  timestamptz, timestamptz, timestamptz, integer, timestamptz, text
) to authenticated;

grant execute on function public.apply_workflow_run_transition(
  uuid, uuid, text, text, text, text, jsonb, text, jsonb, text, text,
  timestamptz, timestamptz, timestamptz, integer, timestamptz, text
) to service_role;
