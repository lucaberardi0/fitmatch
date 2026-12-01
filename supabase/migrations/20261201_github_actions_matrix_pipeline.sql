-- ============================================================================
-- FitMatch: GitHub Actions Matrix Pipeline Migration
-- 1. Unschedules Render-coupled pg_cron jobs (keep-alive, hourly refresh, nightly discovery)
-- 2. Extends stale sync session timeout from 30m to 90m for deep matrix runs
-- 3. Adds metadata-preservation triggers so fast catalog crawls never overwrite
--    previously enriched sizes, multi-angle galleries, images, or embeddings
-- 4. Exposes read-only DB size telemetry RPC for GitHub Actions summaries
-- ============================================================================

-- 1. Unschedule legacy Render-targeting pg_cron jobs
DO $$
BEGIN
    PERFORM cron.unschedule('render-keep-alive');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
    PERFORM cron.unschedule('fitmatch-hourly-price-refresh');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
    PERFORM cron.unschedule('fitmatch-nightly-catalog-discovery');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

-- 2. Extend stale sync session grace period to 90 minutes (matrix sync + post-processing)
CREATE OR REPLACE FUNCTION public.close_stale_sync_sessions(max_age interval DEFAULT '01:30:00'::interval)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    closed_count integer;
BEGIN
    WITH closed AS (
        UPDATE public.sync_sessions
        SET status = 'failed',
            completed_at = now(),
            error_message = COALESCE(NULLIF(error_message, ''), 'Interrotta automaticamente per timeout o riavvio del worker')
        WHERE status = 'running'
          AND started_at < now() - max_age
        RETURNING 1
    )
    SELECT count(*)::integer INTO closed_count FROM closed;

    RETURN closed_count;
END;
$function$;

DO $$
BEGIN
    PERFORM cron.unschedule('close-stale-sync-sessions-30m');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

DO $$
BEGIN
    PERFORM cron.unschedule('close-stale-sync-sessions-90m');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

SELECT cron.schedule(
    'close-stale-sync-sessions-90m',
    '*/30 * * * *',
    $$SELECT public.close_stale_sync_sessions(interval '90 minutes');$$
);

-- 3. Preserve enriched sizes and multi-angle galleries on store_offers updates
CREATE OR REPLACE FUNCTION public.preserve_rich_offer_metadata()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    old_sizes_len int := 0;
    new_sizes_len int := 0;
    old_gal_len int := 0;
    new_gal_len int := 0;
BEGIN
    IF OLD.available_sizes IS NOT NULL AND jsonb_typeof(OLD.available_sizes) = 'array' THEN
        old_sizes_len := jsonb_array_length(OLD.available_sizes);
    END IF;
    IF NEW.available_sizes IS NOT NULL AND jsonb_typeof(NEW.available_sizes) = 'array' THEN
        new_sizes_len := jsonb_array_length(NEW.available_sizes);
    END IF;

    -- Fast catalog crawls omit PDP size extraction; preserve existing verified sizes
    -- unless the offer is explicitly marked out of stock.
    IF NEW.in_stock IS DISTINCT FROM false AND new_sizes_len = 0 AND old_sizes_len > 0 THEN
        NEW.available_sizes := OLD.available_sizes;
    END IF;

    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    -- Preserve multi-angle gallery when a listing crawl only provides 0-1 thumbnail images.
    IF new_gal_len <= 1 AND old_gal_len > new_gal_len THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND OLD.image_url IS NOT NULL THEN
        NEW.image_url := OLD.image_url;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_preserve_rich_offer_metadata
BEFORE UPDATE ON public.store_offers
FOR EACH ROW
EXECUTE FUNCTION public.preserve_rich_offer_metadata();

-- 4. Preserve enriched galleries, images, and embeddings on products updates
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

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_preserve_rich_product_metadata
BEFORE UPDATE ON public.products
FOR EACH ROW
EXECUTE FUNCTION public.preserve_rich_product_metadata();

-- 5. Storage & freshness telemetry RPC for automated CI summaries
CREATE OR REPLACE FUNCTION public.get_pipeline_health_snapshot()
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
SET statement_timeout TO '15s'
AS $$
    WITH prod_stats AS (
        SELECT
            COUNT(*) AS total_products,
            COUNT(*) FILTER (WHERE embedding IS NOT NULL) AS products_with_embedding
        FROM public.products
    ),
    offer_stats AS (
        SELECT
            COUNT(*) AS total_offers,
            COUNT(*) FILTER (WHERE in_stock IS DISTINCT FROM false) AS offers_in_stock,
            COUNT(*) FILTER (WHERE last_checked_at >= NOW() - INTERVAL '24 hours') AS offers_checked_24h,
            COUNT(*) FILTER (WHERE last_checked_at >= NOW() - INTERVAL '7 days') AS offers_checked_7d,
            COUNT(*) FILTER (
                WHERE available_sizes IS NOT NULL
                  AND jsonb_typeof(available_sizes) = 'array'
                  AND jsonb_array_length(available_sizes) > 0
            ) AS offers_with_sizes
        FROM public.store_offers
    )
    SELECT jsonb_build_object(
        'db_size_mb', ROUND(pg_database_size(current_database()) / (1024.0 * 1024.0), 2),
        'total_products', p.total_products,
        'products_with_embedding', p.products_with_embedding,
        'total_offers', o.total_offers,
        'offers_in_stock', o.offers_in_stock,
        'offers_checked_24h', o.offers_checked_24h,
        'offers_checked_7d', o.offers_checked_7d,
        'offers_with_sizes', o.offers_with_sizes,
        'captured_at', NOW()
    )
    FROM prod_stats p, offer_stats o;
$$;

GRANT EXECUTE ON FUNCTION public.get_pipeline_health_snapshot() TO anon, authenticated, service_role;
