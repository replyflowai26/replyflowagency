-- ReplyFlow AI: AI-agent (Jarvis) runtime foundation.
--
-- STATUS: PREPARED, NOT APPLIED. This migration is committed for review and for
-- local/staging application only. It must not be applied to production as part
-- of this change. The Operations Assistant orchestrator talks to these tables
-- through the injected client (the real admin client in production, an in-memory
-- fake in tests), so the code is fully testable without applying this.
--
-- What this adds
-- --------------
-- Four tenant-scoped tables for the first internal agent and the company-agent
-- hierarchy described in Docs/architecture/company-agents-architecture.md:
--
--   public.ai_agents            - agent identities (role kind, reports-to, tools)
--   public.ai_agent_tasks       - durable tasks with the SAME status vocabulary
--                                 as workflow_runs and a human approval axis
--   public.ai_agent_task_events - append-only event log (mirrors workflow_run_events)
--   public.ai_agent_memory      - minimal scoped key/value memory (no vectors)
--
-- Design notes
-- ------------
-- - Status reuses the workflow-run vocabulary (queued/running/succeeded/failed/
--   cancelled). This is NOT a second queue or dispatcher: execution is in-process
--   and deterministic; the tables only persist task state, not a message queue.
-- - approval_state mirrors workflow_runs.approval_state exactly
--   ('none' | 'pending' | 'approved' | 'rejected').
-- - Agents never store credentials. There is no secret column here; a model or
--   external action is configured elsewhere and referenced only by provider id.
-- - Tenant isolation uses the existing private.is_org_member / has_org_role
--   helpers from 20260815000000_company_os_foundation.sql. organization_id is
--   immutable via private.prevent_org_reassignment.
-- - This migration is additive only and changes no existing object.

create table if not exists public.ai_agents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete cascade,
  role_kind text not null check (role_kind in ('human-ceo','ai-ceo','ai-chairman','ai-manager','ai-worker')),
  display_name text not null check (char_length(trim(display_name)) between 2 and 120),
  department text not null check (department in ('operations','sales','delivery','finance','support')),
  reports_to text check (reports_to is null or reports_to in ('human-ceo','ai-ceo','ai-chairman','ai-manager','ai-worker')),
  capabilities text[] not null default array[]::text[],
  tools text[] not null default array[]::text[],
  knowledge_scopes text[] not null default array[]::text[],
  status text not null default 'active' check (status in ('active','paused','disabled')),
  model_ref text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id)
);

create index if not exists ai_agents_org_idx
  on public.ai_agents (organization_id);
create index if not exists ai_agents_org_role_idx
  on public.ai_agents (organization_id, role_kind);

create table if not exists public.ai_agent_tasks (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete cascade,
  agent_id uuid not null,
  created_by_user_id uuid references auth.users(id) on delete set null,
  title text not null check (char_length(trim(title)) between 1 and 200),
  objective text not null check (char_length(trim(objective)) between 8 and 1000),
  category text not null check (category in ('research','reporting','data-summary','outreach','scheduling','finance','production','general')),
  priority text not null default 'normal' check (priority in ('low','normal','high','urgent')),
  status text not null default 'queued' check (status in ('queued','running','succeeded','failed','cancelled')),
  approval_state text not null default 'none' check (approval_state in ('none','pending','approved','rejected')),
  requires_approval boolean not null default false,
  plan jsonb,
  result jsonb,
  error_code text,
  error_message text,
  retry_count integer not null default 0 check (retry_count >= 0),
  max_retries integer not null default 2 check (max_retries between 0 and 5),
  idempotency_key text check (idempotency_key is null or char_length(idempotency_key) between 1 and 200),
  last_activity_at timestamptz not null default now(),
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (agent_id, organization_id)
    references public.ai_agents(id, organization_id)
    on delete cascade,
  unique (id, organization_id),
  unique (organization_id, idempotency_key)
);

create index if not exists ai_agent_tasks_org_created_idx
  on public.ai_agent_tasks (organization_id, created_at desc);
create index if not exists ai_agent_tasks_org_status_idx
  on public.ai_agent_tasks (organization_id, status);
create index if not exists ai_agent_tasks_pending_approval_idx
  on public.ai_agent_tasks (organization_id)
  where approval_state = 'pending';
create index if not exists ai_agent_tasks_agent_idx
  on public.ai_agent_tasks (agent_id);

create table if not exists public.ai_agent_task_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete cascade,
  task_id uuid not null,
  event_type text not null check (event_type ~ '^[a-z0-9_.:-]{2,120}$'),
  message text not null,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  foreign key (task_id, organization_id)
    references public.ai_agent_tasks(id, organization_id)
    on delete cascade
);

create index if not exists ai_agent_task_events_task_idx
  on public.ai_agent_task_events (task_id, created_at);
create index if not exists ai_agent_task_events_org_created_idx
  on public.ai_agent_task_events (organization_id, created_at desc);

create table if not exists public.ai_agent_memory (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete cascade,
  agent_id uuid not null,
  task_id uuid,
  scope text not null check (scope in ('task','agent','organization')),
  key text not null check (char_length(trim(key)) between 1 and 200),
  value jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  foreign key (agent_id, organization_id)
    references public.ai_agents(id, organization_id)
    on delete cascade
);

create index if not exists ai_agent_memory_agent_created_idx
  on public.ai_agent_memory (agent_id, created_at desc);
create index if not exists ai_agent_memory_org_scope_idx
  on public.ai_agent_memory (organization_id, scope);

-- updated_at maintenance reuses the shared public.set_updated_at() trigger fn.
drop trigger if exists ai_agents_set_updated_at on public.ai_agents;
create trigger ai_agents_set_updated_at
before update on public.ai_agents
for each row execute function public.set_updated_at();

drop trigger if exists ai_agent_tasks_set_updated_at on public.ai_agent_tasks;
create trigger ai_agent_tasks_set_updated_at
before update on public.ai_agent_tasks
for each row execute function public.set_updated_at();

-- organization_id is immutable once written (reuses the shared helper).
drop trigger if exists ai_agents_prevent_org_reassignment on public.ai_agents;
create trigger ai_agents_prevent_org_reassignment
before update on public.ai_agents
for each row execute function private.prevent_org_reassignment();

drop trigger if exists ai_agent_tasks_prevent_org_reassignment on public.ai_agent_tasks;
create trigger ai_agent_tasks_prevent_org_reassignment
before update on public.ai_agent_tasks
for each row execute function private.prevent_org_reassignment();

drop trigger if exists ai_agent_memory_prevent_org_reassignment on public.ai_agent_memory;
create trigger ai_agent_memory_prevent_org_reassignment
before update on public.ai_agent_memory
for each row execute function private.prevent_org_reassignment();

-- Event log is append-only: UPDATE/DELETE raise, mirroring audit_events.
create or replace function private.prevent_agent_task_event_mutation()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog
as $$
begin
  raise exception 'ai_agent_task_events are append-only' using errcode = '42501';
end;
$$;

drop trigger if exists ai_agent_task_events_no_update on public.ai_agent_task_events;
create trigger ai_agent_task_events_no_update
before update or delete on public.ai_agent_task_events
for each row execute function private.prevent_agent_task_event_mutation();

alter table public.ai_agents enable row level security;
alter table public.ai_agent_tasks enable row level security;
alter table public.ai_agent_task_events enable row level security;
alter table public.ai_agent_memory enable row level security;

-- Agents: any member may view; owner/admin may create/update; owner/admin delete.
drop policy if exists ai_agents_select_member on public.ai_agents;
create policy ai_agents_select_member
on public.ai_agents for select to authenticated
using ((select private.is_org_member(organization_id, (select auth.uid()))));

drop policy if exists ai_agents_insert_admin on public.ai_agents;
create policy ai_agents_insert_admin
on public.ai_agents for insert to authenticated
with check ((select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin'])));

drop policy if exists ai_agents_update_admin on public.ai_agents;
create policy ai_agents_update_admin
on public.ai_agents for update to authenticated
using ((select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin'])))
with check ((select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin'])));

drop policy if exists ai_agents_delete_admin on public.ai_agents;
create policy ai_agents_delete_admin
on public.ai_agents for delete to authenticated
using ((select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin'])));

-- Tasks: members may view; members may create; writes happen server-side.
drop policy if exists ai_agent_tasks_select_member on public.ai_agent_tasks;
create policy ai_agent_tasks_select_member
on public.ai_agent_tasks for select to authenticated
using ((select private.is_org_member(organization_id, (select auth.uid()))));

drop policy if exists ai_agent_tasks_insert_member on public.ai_agent_tasks;
create policy ai_agent_tasks_insert_member
on public.ai_agent_tasks for insert to authenticated
with check (
  created_by_user_id = (select auth.uid())
  and (select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin','member']))
);

drop policy if exists ai_agent_tasks_update_member on public.ai_agent_tasks;
create policy ai_agent_tasks_update_member
on public.ai_agent_tasks for update to authenticated
using ((select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin','member'])))
with check ((select private.has_org_role(organization_id, (select auth.uid()), array['owner','admin','member'])));

-- Events: members may view; append-only insert by members; UPDATE/DELETE blocked by trigger.
drop policy if exists ai_agent_task_events_select_member on public.ai_agent_task_events;
create policy ai_agent_task_events_select_member
on public.ai_agent_task_events for select to authenticated
using ((select private.is_org_member(organization_id, (select auth.uid()))));

drop policy if exists ai_agent_task_events_insert_member on public.ai_agent_task_events;
create policy ai_agent_task_events_insert_member
on public.ai_agent_task_events for insert to authenticated
with check ((select private.is_org_member(organization_id, (select auth.uid()))));

-- Memory: members may view. Inserts are performed by the trusted server client.
drop policy if exists ai_agent_memory_select_member on public.ai_agent_memory;
create policy ai_agent_memory_select_member
on public.ai_agent_memory for select to authenticated
using ((select private.is_org_member(organization_id, (select auth.uid()))));

grant select, insert, update, delete on public.ai_agents to authenticated;
grant select, insert, update on public.ai_agent_tasks to authenticated;
grant select, insert on public.ai_agent_task_events to authenticated;
grant select on public.ai_agent_memory to authenticated;

comment on table public.ai_agents is 'Agent identities (company hierarchy). No credentials are ever stored here; model/external configuration is referenced by id only.';
comment on table public.ai_agent_tasks is 'Durable agent tasks. status reuses the workflow-run vocabulary; approval_state mirrors workflow_runs.approval_state. Not a message queue.';
comment on table public.ai_agent_task_events is 'Append-only agent task event log. Mirrors workflow_run_events. Payloads must be PII-minimised.';
comment on table public.ai_agent_memory is 'Minimal scoped key/value agent memory (task/agent/organization). No vectors or embeddings.';
comment on column public.ai_agent_tasks.approval_state is 'Human-in-the-loop gate, identical to workflow_runs.approval_state. A pending task is never auto-terminalized.';
