-- Restrict agent task writes to trusted server-side operations.
-- Authenticated users retain read access; writes go through the server service.

DROP POLICY IF EXISTS ai_agent_tasks_insert_member ON public.ai_agent_tasks;
DROP POLICY IF EXISTS ai_agent_tasks_update_member ON public.ai_agent_tasks;

DROP POLICY IF EXISTS ai_agent_task_events_insert_member ON public.ai_agent_task_events;

REVOKE INSERT, UPDATE ON public.ai_agent_tasks FROM authenticated;
REVOKE INSERT ON public.ai_agent_task_events FROM authenticated;

-- SELECT policies and ai_agent_memory permissions remain unchanged.
