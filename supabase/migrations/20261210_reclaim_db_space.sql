-- Reclaim Supabase Postgres disk space cleanly without losing active catalog data or search quality:
-- 1. Drop redundant indexes covered by existing composite/freshness indexes (~23.7 MB)
-- 2. Keep get_products_missing_embeddings focused on core active sport categories
-- 3. Extend maintain_database_storage() to purge expired search cache, duplicate unchanged price_history, and OOS embeddings

DROP INDEX IF EXISTS public.idx_history_offer_id;
DROP INDEX IF EXISTS public.idx_store_offers_active_oldest;
DROP INDEX IF EXISTS public.idx_store_offers_store_id_id_active;

CREATE OR REPLACE FUNCTION public.get_products_missing_embeddings(
  p_limit integer DEFAULT 25,
  p_category text DEFAULT NULL::text
)
RETURNS TABLE(id text, canonical_name text, brand text, category text, gender text)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
SET statement_timeout TO '30s'
AS $function$
  SELECT p.id, p.canonical_name, p.brand, p.category, p.gender
  FROM public.products p
  WHERE p.embedding IS NULL
    AND (
      (p_category IS NOT NULL AND p_category <> '' AND p.category = p_category)
      OR (
        (p_category IS NULL OR p_category = '')
        AND (
          p.category IS NULL
          OR p.category NOT IN ('non_sport', 'other', 'gear', 'pack', 'mount', 'case', 'strap', 'socks', 'nutrition')
        )
      )
    )
    AND EXISTS (
      SELECT 1 FROM public.store_offers o
      WHERE o.product_id = p.id
        AND o.in_stock IS DISTINCT FROM FALSE
    )
  ORDER BY p.id ASC
  LIMIT GREATEST(1, LEAST(p_limit, 200));
$function$;

CREATE OR REPLACE FUNCTION public.maintain_database_storage()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'cron'
AS $function$
DECLARE
    v_cron_deleted int := 0;
    v_crawl_deleted int := 0;
    v_sync_deleted int := 0;
    v_oos_deleted int := 0;
    v_cache_deleted int := 0;
    v_history_deduped int := 0;
    v_oos_emb_nulled int := 0;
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

    DELETE FROM public.smart_search_cache
    WHERE expires_at < NOW();
    GET DIAGNOSTICS v_cache_deleted = ROW_COUNT;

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

    WITH ranked AS (
        SELECT id,
               price,
               LAG(price) OVER (PARTITION BY offer_id ORDER BY recorded_at ASC, id ASC) AS prev_price
        FROM public.price_history
    ),
    dups AS (
        SELECT id FROM ranked WHERE prev_price IS NOT NULL AND price = prev_price LIMIT 10000
    ),
    del_hist AS (
        DELETE FROM public.price_history p
        USING dups d
        WHERE p.id = d.id
        RETURNING p.id
    )
    SELECT COUNT(*)::int INTO v_history_deduped FROM del_hist;

    UPDATE public.products p
    SET embedding = NULL
    WHERE p.embedding IS NOT NULL
      AND NOT EXISTS (
          SELECT 1 FROM public.store_offers o
          WHERE o.product_id = p.id
            AND o.in_stock IS DISTINCT FROM FALSE
      );
    GET DIAGNOSTICS v_oos_emb_nulled = ROW_COUNT;

    RETURN jsonb_build_object(
        'cron_logs_purged', v_cron_deleted,
        'crawl_logs_purged', v_crawl_deleted,
        'sync_sessions_purged', v_sync_deleted,
        'search_cache_purged', v_cache_deleted,
        'oos_offers_purged', v_oos_deleted,
        'price_history_deduped', v_history_deduped,
        'oos_embeddings_nulled', v_oos_emb_nulled,
        'maintained_at', NOW()
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.preserve_rich_offer_metadata()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    old_sizes_len int := 0;
    new_sizes_len int := 0;
    old_gal_len int := 0;
    new_gal_len int := 0;
    old_gal_corrupted boolean := false;
BEGIN
    IF OLD.available_sizes IS NOT NULL AND jsonb_typeof(OLD.available_sizes) = 'array' THEN
        old_sizes_len := jsonb_array_length(OLD.available_sizes);
    END IF;
    IF NEW.available_sizes IS NOT NULL AND jsonb_typeof(NEW.available_sizes) = 'array' THEN
        new_sizes_len := jsonb_array_length(NEW.available_sizes);
    END IF;

    IF NEW.in_stock IS DISTINCT FROM false AND new_sizes_len = 0 AND old_sizes_len > 0 THEN
        NEW.available_sizes := OLD.available_sizes;
    END IF;

    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
        old_gal_corrupted := (
            OLD.gallery_images::text LIKE '%|%'
            OR OLD.gallery_images::text ILIKE '%productserve.com%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/h/%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/%\_1/%' ESCAPE '\'
        );
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    -- Preserve multi-image galleries (>= 2 URLs) against sparse feeds, while allowing 1-element [image_url] duplicates to compact to '[]'
    IF NOT old_gal_corrupted AND old_gal_len > 1 AND new_gal_len <= 1 THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND OLD.image_url IS NOT NULL THEN
        NEW.image_url := OLD.image_url;
    END IF;

    RETURN NEW;
END;
$function$;
