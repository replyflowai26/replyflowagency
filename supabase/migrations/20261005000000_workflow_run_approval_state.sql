-- ReplyFlow AI: durable human-approval state for workflow runs.
--
-- Why this migration exists
-- ------------------------
-- The lead-capture workflow holds a high-value ("hot") lead for human approval
-- before any outreach. The run status vocabulary is fixed to five values
-- (queued/running/succeeded/failed/cancelled) and has no "awaiting approval"
-- state, so a pending approval was represented by leaving the run in `queued`.
--
-- That collides with the recovery sweep (src/lib/automation/recovery-service.ts),
-- which fails a stale `queued` run after the dispatch window. A pending approval
-- would therefore be silently terminalized as DISPATCH_TIMEOUT. The failure mode
-- is safe (an unapproved lead is never contacted) but it makes approvals
-- time-boxed and destroys a legitimate pending state.
--
-- What this migration adds
-- ------------------------
-- A single additive column, public.workflow_runs.approval_state, that records the
-- human-in-the-loop gate for a run:
--
--   'none'      - no approval gate (the default, and every existing run)
--   'pending'   - the run is held awaiting a human decision
--   'approved'  - the approver authorised the consequential step
--   'rejected'  - the approver declined; the run is not delivered
--
-- The recovery sweep is updated in the same change to exclude runs whose
-- approval_state is 'pending', so a pending approval is never terminalized by a
-- timeout. This is intentionally a separate axis from `status`: status remains
-- the execution state machine, while approval_state describes the gate.
--
-- No existing column, constraint, policy, grant or role is changed. This adds
-- one column, one check constraint (inline, so it is skipped when the column
-- already exists), and one partial index.

alter table public.workflow_runs
  add column if not exists approval_state text not null default 'none'
    check (approval_state in ('none', 'pending', 'approved', 'rejected'));

-- Supports the recovery exclusion: finding the (few) runs held for approval per
-- organization without scanning the whole table.
create index if not exists workflow_runs_pending_approval_idx
  on public.workflow_runs (organization_id)
  where approval_state = 'pending';

comment on column public.workflow_runs.approval_state is
  'Human-in-the-loop gate state. ''pending'' marks a run held for approval; the recovery sweep must never terminalize a pending run. Kept separate from status, which stays the execution state machine.';
