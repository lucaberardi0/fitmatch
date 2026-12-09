-- ============================================================================
-- FitMatch: Fix Dead Stale-Queue Partial Indexes & Add Secure Pipeline RPCs
-- 1. Enforce in_stock NOT NULL DEFAULT true (0 NULLs currently exist).
-- 2. Recreate partial indexes with WHERE (in_stock IS TRUE) so PostgREST /
--    SQL queries using in_stock = true actually use Index Scans instead of
--    Seq Scans that hit the 3s anon statement_timeout.
-- 3. Add least-privilege SECURITY DEFINER RPCs gated by PIPELINE_ADMIN_SECRET:
--    - pipeline_get_stale_offers
--    - pipeline_delete_dead_offers (preserving products referenced in wishlists)
--    - pipeline_purge_stale_oos_offers
-- 4. Extend maintain_database_storage() to purge >21d OOS offers automatically.
-- ============================================================================

UPDATE public.store_offers
SET in_stock = true
WHERE in_stock IS NULL;

ALTER TABLE public.store_offers
    ALTER COLUMN in_stock SET DEFAULT true,
    ALTER COLUMN in_stock SET NOT NULL;

DROP INDEX IF EXISTS public.idx_store_offers_stale_queue;
CREATE INDEX idx_store_offers_stale_queue
    ON public.store_offers (store_id, last_checked_at ASC NULLS FIRST, id ASC)
    WHERE (in_stock IS TRUE);

DROP INDEX IF EXISTS public.idx_store_offers_active_oldest;
CREATE INDEX idx_store_offers_active_oldest
    ON public.store_offers (last_checked_at ASC NULLS FIRST, id ASC)
    WHERE (in_stock IS TRUE);

DROP INDEX IF EXISTS public.idx_store_offers_store_id_id_active;
CREATE INDEX idx_store_offers_store_id_id_active
    ON public.store_offers (store_id, id)
    WHERE (in_stock IS TRUE);

CREATE INDEX IF NOT EXISTS idx_store_offers_store_active_discount
    ON public.store_offers (store_id, discount_pct DESC NULLS LAST, current_price DESC)
    WHERE (in_stock IS TRUE AND current_price > 20);

CREATE OR REPLACE FUNCTION public.pipeline_get_stale_offers(
    p_secret text,
    p_store_id text DEFAULT NULL,
    p_limit integer DEFAULT 250,
    p_offset integer DEFAULT 0
)
RETURNS TABLE(
    id text,
    product_id text,
    store_id text,
    store_name text,
    raw_title text,
    current_price numeric,
    original_price numeric,
    discount_pct numeric,
    product_url text,
    image_url text,
    gallery_images jsonb,
    available_sizes jsonb,
    in_stock boolean,
    last_checked_at timestamptz
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'private'
SET statement_timeout TO '20s'
AS $$
DECLARE
    v_store text := NULLIF(LOWER(BTRIM(p_store_id)), '');
    v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 250), 1000));
    v_offset integer := GREATEST(0, COALESCE(p_offset, 0));
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);

    IF v_store IS NOT NULL THEN
        RETURN QUERY
        SELECT
            o.id,
            o.product_id,
            o.store_id,
            o.store_name,
            o.raw_title,
            o.current_price,
            o.original_price,
            o.discount_pct,
            o.product_url,
            o.image_url,
            o.gallery_images,
            o.available_sizes,
            o.in_stock,
            o.last_checked_at
        FROM public.store_offers o
        WHERE o.store_id = v_store
          AND o.in_stock IS TRUE
        ORDER BY o.last_checked_at ASC NULLS FIRST, o.id ASC
        LIMIT v_limit
        OFFSET v_offset;
    ELSE
        RETURN QUERY
        SELECT
            o.id,
            o.product_id,
            o.store_id,
            o.store_name,
            o.raw_title,
            o.current_price,
            o.original_price,
            o.discount_pct,
            o.product_url,
            o.image_url,
            o.gallery_images,
            o.available_sizes,
            o.in_stock,
            o.last_checked_at
        FROM public.store_offers o
        WHERE o.in_stock IS TRUE
        ORDER BY o.last_checked_at ASC NULLS FIRST, o.id ASC
        LIMIT v_limit
        OFFSET v_offset;
    END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_get_stale_offers(text, text, integer, integer) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_delete_dead_offers(
    p_secret text,
    p_offer_ids text[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
SET statement_timeout TO '25s'
AS $$
DECLARE
    v_deleted_offers integer := 0;
    v_deleted_products integer := 0;
    v_candidate_pids text[];
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);

    IF p_offer_ids IS NULL OR COALESCE(array_length(p_offer_ids, 1), 0) = 0 THEN
        RETURN jsonb_build_object('deleted_offers', 0, 'deleted_products', 0);
    END IF;

    WITH deleted AS (
        DELETE FROM public.store_offers
        WHERE id = ANY(p_offer_ids)
        RETURNING product_id
    )
    SELECT
        COUNT(*)::integer,
        ARRAY(SELECT DISTINCT product_id FROM deleted WHERE product_id IS NOT NULL)
    INTO v_deleted_offers, v_candidate_pids
    FROM deleted;

    IF v_candidate_pids IS NOT NULL AND COALESCE(array_length(v_candidate_pids, 1), 0) > 0 THEN
        WITH purged_prods AS (
            DELETE FROM public.products p
            WHERE p.id = ANY(v_candidate_pids)
              AND NOT EXISTS (
                  SELECT 1 FROM public.store_offers o WHERE o.product_id = p.id
              )
              AND NOT EXISTS (
                  SELECT 1 FROM public.wishlists w WHERE w.product_id = p.id
              )
            RETURNING p.id
        )
        SELECT COUNT(*)::integer INTO v_deleted_products FROM purged_prods;
    END IF;

    RETURN jsonb_build_object(
        'deleted_offers', v_deleted_offers,
        'deleted_products', v_deleted_products
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_delete_dead_offers(text, text[]) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_purge_stale_oos_offers(
    p_secret text,
    p_oos_days integer DEFAULT 21
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
SET statement_timeout TO '25s'
AS $$
DECLARE
    v_purged integer := 0;
    v_days integer := GREATEST(7, COALESCE(p_oos_days, 21));
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);

    WITH doomed AS (
        SELECT id
        FROM public.store_offers
        WHERE in_stock IS FALSE
          AND last_checked_at < (NOW() - make_interval(days => v_days))
        ORDER BY last_checked_at ASC NULLS FIRST
        LIMIT 2000
    ),
    deleted AS (
        DELETE FROM public.store_offers o
        USING doomed d
        WHERE o.id = d.id
        RETURNING o.id
    )
    SELECT COUNT(*)::integer INTO v_purged FROM deleted;

    RETURN jsonb_build_object('purged_oos_offers', v_purged);
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_purge_stale_oos_offers(text, integer) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.maintain_database_storage()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'cron'
AS $$
DECLARE
    v_cron_deleted int := 0;
    v_crawl_deleted int := 0;
    v_sync_deleted int := 0;
    v_oos_deleted int := 0;
BEGIN
    DELETE FROM cron.job_run_details
    WHERE start_time < (NOW() - INTERVAL '3 days');
    GET DIAGNOSTICS v_cron_deleted = ROW_COUNT;

    DELETE FROM public.crawl_logs
    WHERE crawled_at < (NOW() - INTERVAL '7 days');
    GET DIAGNOSTICS v_crawl_deleted = ROW_COUNT;

    DELETE FROM public.sync_sessions
    WHERE started_at < (NOW() - INTERVAL '14 days')
      AND status IN ('completed', 'failed');
    GET DIAGNOSTICS v_sync_deleted = ROW_COUNT;

    WITH doomed_oos AS (
        SELECT id
        FROM public.store_offers
        WHERE in_stock IS FALSE
          AND last_checked_at < (NOW() - INTERVAL '21 days')
        ORDER BY last_checked_at ASC NULLS FIRST
        LIMIT 2000
    ),
    deleted_oos AS (
        DELETE FROM public.store_offers o
        USING doomed_oos d
        WHERE o.id = d.id
        RETURNING o.id
    )
    SELECT COUNT(*)::int INTO v_oos_deleted FROM deleted_oos;

    RETURN jsonb_build_object(
        'cron_logs_purged', v_cron_deleted,
        'crawl_logs_purged', v_crawl_deleted,
        'sync_sessions_purged', v_sync_deleted,
        'oos_offers_purged', v_oos_deleted,
        'maintained_at', NOW()
    );
END;
$$;

ANALYZE public.store_offers;
