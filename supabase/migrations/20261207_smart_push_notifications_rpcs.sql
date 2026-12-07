-- ============================================================================
-- FitMatch: Smart Push Notifications RPCs & Deep-Link Product ID
-- 1. Adds nullable product_id column to public.notifications for exact deep-link
-- 2. Updates pipeline_insert_notification to persist product_id
-- 3. Adds least-privilege SECURITY DEFINER RPCs for:
--    - 24h server-side deduplication (pipeline_get_recent_notifications)
--    - Real unread APNs badge count (pipeline_get_unread_notification_counts)
--    - Profile size & preference fallback (pipeline_get_user_preferences_for_watcher)
--    - Automatic invalid APNs token cleanup (pipeline_deactivate_device_token)
-- ============================================================================

ALTER TABLE public.notifications
    ADD COLUMN IF NOT EXISTS product_id text;

CREATE OR REPLACE FUNCTION public.pipeline_insert_notification(
    p_secret text,
    p_payload jsonb
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    INSERT INTO public.notifications (
        id,
        device_id,
        user_id,
        type,
        title,
        subtitle,
        body,
        product_canonical_name,
        product_id,
        store_id,
        store_name,
        old_price,
        new_price,
        discount_pct,
        action_url,
        image_url,
        is_read
    ) VALUES (
        COALESCE((p_payload->>'id')::uuid, gen_random_uuid()),
        NULLIF(p_payload->>'device_id', ''),
        NULLIF(p_payload->>'user_id', '')::uuid,
        COALESCE(NULLIF(p_payload->>'type', ''), 'price_drop'),
        COALESCE(p_payload->>'title', 'Calo Prezzo FitMatch'),
        p_payload->>'subtitle',
        COALESCE(p_payload->>'body', ''),
        p_payload->>'product_canonical_name',
        NULLIF(p_payload->>'product_id', ''),
        p_payload->>'store_id',
        p_payload->>'store_name',
        (p_payload->>'old_price')::numeric,
        (p_payload->>'new_price')::numeric,
        (p_payload->>'discount_pct')::numeric,
        p_payload->>'action_url',
        p_payload->>'image_url',
        COALESCE((p_payload->>'is_read')::boolean, false)
    );
    RETURN true;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_insert_notification(text, jsonb) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_get_recent_notifications(
    p_secret text,
    p_since_hours integer DEFAULT 24
)
RETURNS TABLE (
    device_id text,
    user_id uuid,
    product_canonical_name text,
    product_id text,
    new_price numeric,
    type text,
    created_at timestamptz
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
DECLARE
    v_hours integer := GREATEST(1, LEAST(COALESCE(p_since_hours, 24), 168));
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    RETURN QUERY
    SELECT
        n.device_id,
        n.user_id,
        n.product_canonical_name,
        n.product_id,
        n.new_price,
        n.type,
        n.created_at
    FROM public.notifications n
    WHERE n.created_at >= now() - make_interval(hours => v_hours)
    ORDER BY n.created_at DESC
    LIMIT 2000;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_get_recent_notifications(text, integer) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_get_unread_notification_counts(
    p_secret text
)
RETURNS TABLE (
    user_id uuid,
    device_id text,
    unread_count integer
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    RETURN QUERY
    SELECT
        n.user_id,
        n.device_id,
        COUNT(*)::integer AS unread_count
    FROM public.notifications n
    WHERE n.is_read IS DISTINCT FROM true
    GROUP BY n.user_id, n.device_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_get_unread_notification_counts(text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_get_user_preferences_for_watcher(
    p_secret text
)
RETURNS TABLE (
    user_id uuid,
    device_id text,
    preferred_shoe_size text,
    preferred_apparel_size text,
    notifications_enabled boolean,
    min_discount_threshold integer
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    RETURN QUERY
    SELECT
        up.user_id,
        up.device_id,
        up.preferred_shoe_size,
        up.preferred_apparel_size,
        up.notifications_enabled,
        up.min_discount_threshold
    FROM public.user_preferences up
    LIMIT 5000;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_get_user_preferences_for_watcher(text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_deactivate_device_token(
    p_secret text,
    p_device_token text,
    p_reason text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
DECLARE
    v_token text := trim(COALESCE(p_device_token, ''));
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    IF v_token = '' THEN
        RETURN false;
    END IF;

    UPDATE public.device_tokens
    SET is_active = false,
        updated_at = now()
    WHERE device_token = v_token;

    RETURN FOUND;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_deactivate_device_token(text, text, text) TO anon, authenticated, service_role;
