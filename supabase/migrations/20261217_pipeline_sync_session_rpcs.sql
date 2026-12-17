-- ============================================================================
-- Pipeline-secret-authenticated RPCs for sync_sessions and crawl_logs
-- Allows GitHub Actions pipelines (authenticating with anon key + PIPELINE_ADMIN_SECRET)
-- to safely manage sync_sessions and crawl_logs while RLS remains locked down.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.pipeline_create_sync_session(
  p_secret text,
  p_session_type text,
  p_trigger_source text DEFAULT 'scheduler',
  p_metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
DECLARE
  v_session_id uuid;
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);
  PERFORM public.close_stale_sync_sessions(interval '90 minutes');

  INSERT INTO public.sync_sessions (
    session_type,
    trigger_source,
    status,
    metadata
  )
  VALUES (
    p_session_type,
    COALESCE(NULLIF(BTRIM(p_trigger_source), ''), 'scheduler'),
    'running',
    COALESCE(p_metadata, '{}'::jsonb)
  )
  RETURNING id INTO v_session_id;

  RETURN v_session_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_create_sync_session(text, text, text, jsonb) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_update_sync_session(
  p_secret text,
  p_session_id uuid,
  p_status text,
  p_duration_seconds numeric DEFAULT 0,
  p_total_items_processed integer DEFAULT 0,
  p_total_items_updated integer DEFAULT 0,
  p_total_price_drops integer DEFAULT 0,
  p_store_stats jsonb DEFAULT NULL,
  p_error_message text DEFAULT NULL,
  p_metadata jsonb DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  UPDATE public.sync_sessions
  SET
    status = p_status,
    completed_at = now(),
    duration_seconds = round(COALESCE(p_duration_seconds, 0), 2),
    total_items_processed = COALESCE(p_total_items_processed, 0),
    total_items_updated = COALESCE(p_total_items_updated, 0),
    total_price_drops = COALESCE(p_total_price_drops, 0),
    store_stats = COALESCE(p_store_stats, store_stats),
    error_message = COALESCE(p_error_message, error_message),
    metadata = COALESCE(p_metadata, metadata)
  WHERE id = p_session_id;

  RETURN FOUND;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_update_sync_session(text, uuid, text, numeric, integer, integer, integer, jsonb, text, jsonb) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_record_crawl_log(
  p_secret text,
  p_store_id text,
  p_category text,
  p_items_found integer,
  p_duration_seconds numeric,
  p_session_id uuid DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
DECLARE
  v_log_id bigint;
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  INSERT INTO public.crawl_logs (
    store_id,
    category,
    items_found,
    duration_seconds,
    session_id
  )
  VALUES (
    p_store_id,
    p_category,
    p_items_found,
    round(COALESCE(p_duration_seconds, 0), 2),
    p_session_id
  )
  RETURNING id INTO v_log_id;

  RETURN v_log_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_record_crawl_log(text, text, text, integer, numeric, uuid) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_delete_sync_session(
  p_secret text,
  p_session_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  DELETE FROM public.crawl_logs WHERE session_id = p_session_id;
  DELETE FROM public.sync_sessions WHERE id = p_session_id;

  RETURN true;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_delete_sync_session(text, uuid) TO anon, authenticated, service_role;
