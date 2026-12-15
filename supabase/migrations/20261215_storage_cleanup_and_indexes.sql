-- ============================================================================
-- Phase 1B: Storage Cleanup, Chat Snapshot Compaction, Index Hygiene &
-- Enhanced Automatic Daily Maintenance (`maintain_database_storage`)
-- ============================================================================

SET statement_timeout = '0';

-- Shared helper to compact a MatchedProduct JSONB inside historical chat snapshots
CREATE OR REPLACE FUNCTION private.compact_product_snapshot(p jsonb, max_offers integer DEFAULT 3)
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public', 'pg_temp'
AS $$
  SELECT CASE
    WHEN p IS NULL OR jsonb_typeof(p) <> 'object' THEN p
    ELSE jsonb_strip_nulls(
      jsonb_build_object(
        'id', p->'id',
        'canonical_name', p->'canonical_name',
        'brand', p->'brand',
        'image_url', p->'image_url',
        'gender', p->'gender',
        'best_price', p->'best_price',
        'highest_price', p->'highest_price',
        'cross_store_savings', p->'cross_store_savings',
        'distinct_store_count', p->'distinct_store_count',
        'best_offer_size_count', p->'best_offer_size_count',
        'broad_stock_best_price', p->'broad_stock_best_price',
        'offers', COALESCE(
          (
            SELECT jsonb_agg(o_elem - 'gallery_images')
            FROM (
              SELECT elem AS o_elem
              FROM jsonb_array_elements(
                CASE WHEN jsonb_typeof(p->'offers') = 'array' THEN p->'offers' ELSE '[]'::jsonb END
              ) WITH ORDINALITY AS t(elem, ord)
              ORDER BY ord
              LIMIT GREATEST(1, COALESCE(max_offers, 3))
            ) sub
          ),
          '[]'::jsonb
        )
      )
    )
  END;
$$;

REVOKE ALL ON FUNCTION private.compact_product_snapshot(jsonb, integer) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.compact_chat_snapshot(snap jsonb)
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SET search_path TO 'private', 'public', 'pg_temp'
AS $$
  SELECT CASE
    WHEN snap IS NULL OR jsonb_typeof(snap) <> 'object' THEN snap
    ELSE jsonb_strip_nulls(
      jsonb_build_object(
        'results', COALESCE(
          (
            SELECT jsonb_agg(private.compact_product_snapshot(elem, 3))
            FROM (
              SELECT elem
              FROM jsonb_array_elements(
                CASE WHEN jsonb_typeof(snap->'results') = 'array' THEN snap->'results' ELSE '[]'::jsonb END
              ) WITH ORDINALITY AS t(elem, ord)
              ORDER BY ord
              LIMIT 14
            ) sub
          ),
          '[]'::jsonb
        ),
        'curated_sections', CASE
          WHEN jsonb_typeof(snap->'curated_sections') = 'array' THEN COALESCE(
            (
              SELECT jsonb_agg(
                jsonb_build_object(
                  'id', sec->'id',
                  'title', sec->'title',
                  'subtitle', sec->'subtitle',
                  'products', COALESCE(
                    (
                      SELECT jsonb_agg(private.compact_product_snapshot(pe, 2))
                      FROM (
                        SELECT pe
                        FROM jsonb_array_elements(
                          CASE WHEN jsonb_typeof(sec->'products') = 'array' THEN sec->'products' ELSE '[]'::jsonb END
                        ) WITH ORDINALITY AS tp(pe, pord)
                        ORDER BY pord
                        LIMIT 8
                      ) psub
                    ),
                    '[]'::jsonb
                  )
                )
              )
              FROM (
                SELECT elem AS sec
                FROM jsonb_array_elements(snap->'curated_sections') WITH ORDINALITY AS ts(elem, sord)
                ORDER BY sord
                LIMIT 4
              ) ssub
            ),
            '[]'::jsonb
          )
          ELSE NULL
        END,
        'comparative_cards', CASE
          WHEN jsonb_typeof(snap->'comparative_cards') = 'array' THEN COALESCE(
            (
              SELECT jsonb_agg(
                c - 'product' || jsonb_build_object('product', private.compact_product_snapshot(c->'product', 2))
              )
              FROM (
                SELECT elem AS c
                FROM jsonb_array_elements(snap->'comparative_cards') WITH ORDINALITY AS tc(elem, cord)
                ORDER BY cord
                LIMIT 3
              ) csub
            ),
            '[]'::jsonb
          )
          ELSE NULL
        END,
        'featured_cards', CASE
          WHEN jsonb_typeof(snap->'featured_cards') = 'array' THEN COALESCE(
            (
              SELECT jsonb_agg(
                f - 'product' || jsonb_build_object('product', private.compact_product_snapshot(f->'product', 2))
              )
              FROM (
                SELECT elem AS f
                FROM jsonb_array_elements(snap->'featured_cards') WITH ORDINALITY AS tf(elem, ford)
                ORDER BY ford
                LIMIT 2
              ) fsub
            ),
            '[]'::jsonb
          )
          ELSE NULL
        END,
        'searched_queries', snap->'searched_queries',
        'spotlight', CASE
          WHEN jsonb_typeof(snap->'spotlight') = 'object' AND (snap->'spotlight'->'product') IS NOT NULL
            THEN (snap->'spotlight') - 'product' || jsonb_build_object('product', private.compact_product_snapshot(snap->'spotlight'->'product', 2))
          ELSE snap->'spotlight'
        END,
        'web_sources', snap->'web_sources',
        'used_web_search', snap->'used_web_search'
      )
    )
  END;
$$;

REVOKE ALL ON FUNCTION private.compact_chat_snapshot(jsonb) FROM PUBLIC, anon, authenticated;

-- 1. Compact existing bloated chat_messages snapshots (27 MB -> ~2-4 MB)
UPDATE public.chat_messages
SET results_snapshot_json = private.compact_chat_snapshot(results_snapshot_json)
WHERE results_snapshot_json IS NOT NULL
  AND pg_column_size(results_snapshot_json) > 8000;

-- 2. Clean redundant single-image & oversized gallery_images on store_offers
ALTER TABLE public.store_offers DISABLE TRIGGER USER;

UPDATE public.store_offers
SET gallery_images = '[]'::jsonb
WHERE gallery_images IS NOT NULL
  AND jsonb_typeof(gallery_images) = 'array'
  AND jsonb_array_length(gallery_images) = 1;

UPDATE public.store_offers o
SET gallery_images = (
  SELECT jsonb_agg(elem)
  FROM (
    SELECT elem
    FROM jsonb_array_elements(o.gallery_images) WITH ORDINALITY AS t(elem, ord)
    ORDER BY ord
    LIMIT 3
  ) s
)
WHERE gallery_images IS NOT NULL
  AND jsonb_typeof(gallery_images) = 'array'
  AND jsonb_array_length(gallery_images) > 3;

ALTER TABLE public.store_offers ENABLE TRIGGER USER;

-- 3. Purge stale out-of-stock offers (>7 days), expired search cache, and duplicate price_history rows
DELETE FROM public.store_offers
WHERE in_stock IS FALSE
  AND last_checked_at < NOW() - INTERVAL '7 days';

DELETE FROM public.smart_search_cache
WHERE expires_at < NOW();

WITH ranked AS (
  SELECT
    id,
    price,
    LAG(price) OVER (PARTITION BY offer_id ORDER BY recorded_at ASC, id ASC) AS prev_price
  FROM public.price_history
),
dups AS (
  SELECT id FROM ranked WHERE prev_price IS NOT NULL AND price = prev_price
)
DELETE FROM public.price_history p
USING dups d
WHERE p.id = d.id;

-- 4. Drop confirmed redundant / 0-scan indexes & add missing FK index on recent_activity
DROP INDEX IF EXISTS public.idx_store_offers_last_checked_at;
DROP INDEX IF EXISTS public.idx_store_offers_store_active_discount;
DROP INDEX IF EXISTS public.idx_mv_home_highlights_pool_sizes;
DROP INDEX IF EXISTS public.idx_mv_home_highlights_pool_lcat_score;
DROP INDEX IF EXISTS public.idx_chat_messages_feedback_created;
DROP INDEX IF EXISTS public.idx_device_tokens_token;
DROP INDEX IF EXISTS public.idx_device_tokens_user_id;
DROP INDEX IF EXISTS public.idx_store_reviews_user_id;

CREATE INDEX IF NOT EXISTS idx_recent_activity_product_id ON public.recent_activity (product_id);

-- 5. Drop dead legacy search RPCs (v4 & v5 remain active)
DROP FUNCTION IF EXISTS public.search_products_catalog(text[], text, text[], text[], text, numeric, numeric, text, integer);
DROP FUNCTION IF EXISTS public.search_products_catalog_v2(text[], text, text[], text[], text, numeric, numeric, text, integer, text[], boolean, boolean, numeric, text[], boolean);
DROP FUNCTION IF EXISTS public.search_products_catalog_v3(text[], text, text[], text[], text, numeric, numeric, text, integer, text[], boolean, boolean, numeric, text[], boolean, text[], text[], text);

-- 6. Upgrade daily storage maintenance function
CREATE OR REPLACE FUNCTION public.maintain_database_storage()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'cron', 'private'
AS $function$
DECLARE
    v_cron_deleted int := 0;
    v_crawl_deleted int := 0;
    v_sync_deleted int := 0;
    v_oos_deleted int := 0;
    v_cache_deleted int := 0;
    v_history_deduped int := 0;
    v_oos_emb_nulled int := 0;
    v_chats_compacted int := 0;
BEGIN
    DELETE FROM cron.job_run_details
    WHERE start_time < (NOW() - INTERVAL '2 days');
    GET DIAGNOSTICS v_cron_deleted = ROW_COUNT;

    DELETE FROM public.crawl_logs
    WHERE crawled_at < (NOW() - INTERVAL '5 days');
    GET DIAGNOSTICS v_crawl_deleted = ROW_COUNT;

    DELETE FROM public.sync_sessions
    WHERE started_at < (NOW() - INTERVAL '10 days')
      AND status IN ('completed', 'failed');
    GET DIAGNOSTICS v_sync_deleted = ROW_COUNT;

    DELETE FROM public.smart_search_cache
    WHERE expires_at < NOW();
    GET DIAGNOSTICS v_cache_deleted = ROW_COUNT;

    WITH doomed_oos AS (
        SELECT id
        FROM public.store_offers
        WHERE in_stock IS FALSE
          AND last_checked_at < (NOW() - INTERVAL '7 days')
        ORDER BY last_checked_at ASC NULLS FIRST
        LIMIT 5000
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
        SELECT id FROM ranked WHERE prev_price IS NOT NULL AND price = prev_price LIMIT 25000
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

    UPDATE public.chat_messages
    SET results_snapshot_json = private.compact_chat_snapshot(results_snapshot_json)
    WHERE created_at < (NOW() - INTERVAL '7 days')
      AND results_snapshot_json IS NOT NULL
      AND pg_column_size(results_snapshot_json) > 12000;
    GET DIAGNOSTICS v_chats_compacted = ROW_COUNT;

    RETURN jsonb_build_object(
        'cron_logs_purged', v_cron_deleted,
        'crawl_logs_purged', v_crawl_deleted,
        'sync_sessions_purged', v_sync_deleted,
        'search_cache_purged', v_cache_deleted,
        'oos_offers_purged', v_oos_deleted,
        'price_history_deduped', v_history_deduped,
        'oos_embeddings_nulled', v_oos_emb_nulled,
        'chats_compacted', v_chats_compacted,
        'maintained_at', NOW()
    );
END;
$function$;
