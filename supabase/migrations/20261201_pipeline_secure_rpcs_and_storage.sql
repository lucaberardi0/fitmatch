-- ============================================================================
-- FitMatch: Least-Privilege Secure Watcher RPCs, Bloat Prevention & Weekly Compaction
-- 1. Creates private schema for hashed pipeline admin secret (never exposed via PostgREST)
-- 2. Adds least-privilege SECURITY DEFINER RPCs for PriceDropWatcher across guest & auth users
-- 3. Suppresses no-op UPDATE writes within 24h on public.products to prevent MVCC/TOAST bloat
-- 4. Schedules weekly Sunday compaction of heavy materialized views & core tables
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS private.pipeline_secrets (
    key text PRIMARY KEY,
    secret_hash text NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON TABLE private.pipeline_secrets FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.assert_pipeline_secret(p_secret text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'private', 'extensions', 'public'
AS $$
DECLARE
    expected_hash text;
    provided_hash text;
BEGIN
    IF p_secret IS NULL OR length(btrim(p_secret)) < 16 THEN
        RAISE EXCEPTION 'Unauthorized pipeline call' USING ERRCODE = '42501';
    END IF;

    SELECT secret_hash INTO expected_hash
    FROM private.pipeline_secrets
    WHERE key = 'pipeline_admin';

    IF expected_hash IS NULL THEN
        RAISE EXCEPTION 'Pipeline secret not configured' USING ERRCODE = '42501';
    END IF;

    provided_hash := encode(extensions.digest(convert_to(p_secret, 'UTF8'), 'sha256'), 'hex');
    IF provided_hash IS DISTINCT FROM expected_hash THEN
        RAISE EXCEPTION 'Unauthorized pipeline call' USING ERRCODE = '42501';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION private.assert_pipeline_secret(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.pipeline_get_active_wishlists(
    p_secret text,
    p_limit integer DEFAULT 1000
)
RETURNS SETOF public.wishlists
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    RETURN QUERY
    SELECT w.*
    FROM public.wishlists w
    WHERE w.is_alert_enabled IS DISTINCT FROM false
    ORDER BY w.updated_at DESC NULLS LAST
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 1000), 5000));
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_get_active_wishlists(text, integer) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_get_device_tokens(
    p_secret text,
    p_device_id text DEFAULT NULL,
    p_user_id uuid DEFAULT NULL
)
RETURNS SETOF public.device_tokens
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    IF p_device_id IS NULL AND p_user_id IS NULL THEN
        RETURN;
    END IF;
    RETURN QUERY
    SELECT dt.*
    FROM public.device_tokens dt
    WHERE dt.is_active IS TRUE
      AND (
          (p_device_id IS NOT NULL AND dt.device_id = p_device_id)
          OR (p_user_id IS NOT NULL AND dt.user_id = p_user_id)
      );
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_get_device_tokens(text, text, uuid) TO anon, authenticated, service_role;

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

CREATE OR REPLACE FUNCTION public.pipeline_update_wishlist_snapshot(
    p_secret text,
    p_wishlist_id uuid,
    p_patch jsonb
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    UPDATE public.wishlists
    SET
        current_price = COALESCE((p_patch->>'current_price')::numeric, current_price),
        store_id = COALESCE(NULLIF(p_patch->>'store_id', ''), store_id),
        store_name = COALESCE(NULLIF(p_patch->>'store_name', ''), store_name),
        discount_pct = COALESCE((p_patch->>'discount_pct')::numeric, discount_pct),
        product_url = COALESCE(NULLIF(p_patch->>'product_url', ''), product_url),
        image_url = COALESCE(NULLIF(p_patch->>'image_url', ''), image_url),
        product_id = COALESCE(NULLIF(p_patch->>'product_id', ''), product_id),
        updated_at = COALESCE((p_patch->>'updated_at')::timestamptz, now())
    WHERE id = p_wishlist_id;
    RETURN FOUND;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_update_wishlist_snapshot(text, uuid, jsonb) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.preserve_rich_product_metadata()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    old_gal_len int := 0;
    new_gal_len int := 0;
BEGIN
    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    IF new_gal_len <= 1 AND old_gal_len > new_gal_len THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND OLD.image_url IS NOT NULL THEN
        NEW.image_url := OLD.image_url;
    END IF;

    IF NEW.embedding IS NULL AND OLD.embedding IS NOT NULL THEN
        NEW.embedding := OLD.embedding;
    END IF;

    IF OLD.updated_at IS NOT NULL
       AND OLD.updated_at >= NOW() - INTERVAL '24 hours'
       AND NEW.canonical_name IS NOT DISTINCT FROM OLD.canonical_name
       AND NEW.brand IS NOT DISTINCT FROM OLD.brand
       AND NEW.category IS NOT DISTINCT FROM OLD.category
       AND NEW.gender IS NOT DISTINCT FROM OLD.gender
       AND NEW.image_url IS NOT DISTINCT FROM OLD.image_url
       AND NEW.gallery_images IS NOT DISTINCT FROM OLD.gallery_images
       AND NEW.embedding IS NOT DISTINCT FROM OLD.embedding
    THEN
        RETURN NULL;
    END IF;

    RETURN NEW;
END;
$$;

DO $$
BEGIN
    PERFORM cron.unschedule('weekly-mv-deals-compaction');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
    PERFORM cron.unschedule('weekly-mv-store-compaction');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
    PERFORM cron.unschedule('weekly-core-tables-vacuum');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

SELECT cron.schedule(
    'weekly-mv-deals-compaction',
    '30 3 * * 0',
    $$VACUUM (FULL, ANALYZE) public.mv_deals_catalog_v2;$$
);

SELECT cron.schedule(
    'weekly-mv-store-compaction',
    '35 3 * * 0',
    $$VACUUM (FULL, ANALYZE) public.mv_store_catalog_v2;$$
);

SELECT cron.schedule(
    'weekly-core-tables-vacuum',
    '40 3 * * 0',
    $$VACUUM (ANALYZE) public.products, public.store_offers, public.price_history, public.smart_search_cache;$$
);
