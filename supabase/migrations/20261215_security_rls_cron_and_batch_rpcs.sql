-- ============================================================================
-- Phase 2: Security Views, RLS Optimization, Search Path Hardening,
-- Least-Privilege Internal Maintenance RPCs, pg_cron Tuning & Batch Write RPCs
-- ============================================================================

-- 1. Fix 3 SECURITY DEFINER views -> SECURITY INVOKER
ALTER VIEW public.store_health_metrics SET (security_invoker = true);
ALTER VIEW public.store_catalog_stats SET (security_invoker = true);
ALTER VIEW public.store_showcase_offers SET (security_invoker = true);

-- 2. Optimize 15 RLS policies to evaluate (select auth.uid()) once per statement
DROP POLICY IF EXISTS "User access user_preferences" ON public.user_preferences;
CREATE POLICY "User access user_preferences"
  ON public.user_preferences FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access followed_stores" ON public.followed_stores;
CREATE POLICY "User access followed_stores"
  ON public.followed_stores FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access hidden_stores" ON public.hidden_stores;
CREATE POLICY "User access hidden_stores"
  ON public.hidden_stores FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access recent_activity" ON public.recent_activity;
CREATE POLICY "User access recent_activity"
  ON public.recent_activity FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access device_tokens" ON public.device_tokens;
CREATE POLICY "User access device_tokens"
  ON public.device_tokens FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access notifications" ON public.notifications;
CREATE POLICY "User access notifications"
  ON public.notifications FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access chat_sessions" ON public.chat_sessions;
CREATE POLICY "User access chat_sessions"
  ON public.chat_sessions FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access chat_messages" ON public.chat_messages;
CREATE POLICY "User access chat_messages"
  ON public.chat_messages FOR ALL TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.chat_sessions cs
      WHERE cs.id = chat_messages.session_id AND cs.user_id = (select auth.uid())
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.chat_sessions cs
      WHERE cs.id = chat_messages.session_id AND cs.user_id = (select auth.uid())
    )
  );

DROP POLICY IF EXISTS "User access store_reports" ON public.store_reports;
CREATE POLICY "User access store_reports"
  ON public.store_reports FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access search_feedback" ON public.search_feedback;
CREATE POLICY "User access search_feedback"
  ON public.search_feedback FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Authenticated insert store_reviews" ON public.store_reviews;
CREATE POLICY "Authenticated insert store_reviews"
  ON public.store_reviews FOR INSERT TO authenticated
  WITH CHECK ((user_id IS NULL) OR ((select auth.uid()) = user_id));

DROP POLICY IF EXISTS "Owner update store_reviews" ON public.store_reviews;
CREATE POLICY "Owner update store_reviews"
  ON public.store_reviews FOR UPDATE TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Owner delete store_reviews" ON public.store_reviews;
CREATE POLICY "Owner delete store_reviews"
  ON public.store_reviews FOR DELETE TO authenticated
  USING ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "User access collections" ON public.collections;
CREATE POLICY "User access collections"
  ON public.collections FOR ALL TO authenticated
  USING (((select auth.uid()) = user_id) OR (user_id IS NULL))
  WITH CHECK (((select auth.uid()) = user_id) OR (user_id IS NULL));

DROP POLICY IF EXISTS "User access wishlists" ON public.wishlists;
CREATE POLICY "User access wishlists"
  ON public.wishlists FOR ALL TO authenticated
  USING (((select auth.uid()) = user_id) OR (user_id IS NULL))
  WITH CHECK (((select auth.uid()) = user_id) OR (user_id IS NULL));

-- 3. Fix duplicate permissive policies & lock down writes on crawl_logs / sync_sessions
DROP POLICY IF EXISTS "Allow public read access to crawl_logs" ON public.crawl_logs;
DROP POLICY IF EXISTS "Allow service_role full access to crawl_logs" ON public.crawl_logs;
CREATE POLICY "Allow public read access to crawl_logs"
  ON public.crawl_logs FOR SELECT TO anon, authenticated
  USING (true);
CREATE POLICY "Allow service_role full access to crawl_logs"
  ON public.crawl_logs FOR ALL TO service_role
  USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Allow public read access to sync_sessions" ON public.sync_sessions;
DROP POLICY IF EXISTS "Allow service_role full access to sync_sessions" ON public.sync_sessions;
CREATE POLICY "Allow public read access to sync_sessions"
  ON public.sync_sessions FOR SELECT TO anon, authenticated
  USING (true);
CREATE POLICY "Allow service_role full access to sync_sessions"
  ON public.sync_sessions FOR ALL TO service_role
  USING (true) WITH CHECK (true);

-- 4. Explicit service_role policy on smart_search_cache
DROP POLICY IF EXISTS "Service role full access smart_search_cache" ON public.smart_search_cache;
CREATE POLICY "Service role full access smart_search_cache"
  ON public.smart_search_cache FOR ALL TO service_role
  USING (true) WITH CHECK (true);

-- 5. Fix mutable search_path on active public functions
ALTER FUNCTION public.normalize_size_token(text) SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.sync_store_offer_shipping() SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.deals_matches_category(text, text, text, text, text, numeric) SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.deals_matches_size(jsonb, text) SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.suggest_products_autocomplete_v1(text, integer) SET search_path TO 'public', 'extensions', 'pg_temp';
ALTER FUNCTION public.preserve_rich_offer_metadata() SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.compute_product_search_tsv(text, text, text, text) SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.trg_products_set_search_tsv() SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.preserve_rich_product_metadata() SET search_path TO 'public', 'pg_temp';
ALTER FUNCTION public.search_products_catalog_v4(text[], text, text[], text[], text, numeric, numeric, text, integer, text[], boolean, boolean, numeric, text[], boolean, text[], text[], text, text[]) SET search_path TO 'public', 'extensions', 'pg_temp';
ALTER FUNCTION public.search_products_catalog_v5(text[], text, text[], text[], text, numeric, numeric, text, integer, text[], boolean, boolean, numeric, text[], boolean, text[], text[], text, text[], text) SET search_path TO 'public', 'extensions', 'pg_temp';

-- 6. Revoke public/anon/authenticated execute on internal cron & maintenance SECURITY DEFINER RPCs
REVOKE EXECUTE ON FUNCTION public.maintain_database_storage() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.purge_orphan_products(interval) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.close_stale_sync_sessions(interval) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.cleanup_orphan_product_after_offer_change() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.refresh_store_health_metrics() FROM PUBLIC, anon, authenticated;

-- 7. Tune pg_cron schedules to cut background MV churn & log ingestion by ~75%
SELECT cron.alter_job(8,  schedule => '25 */4 * * *');
SELECT cron.alter_job(9,  schedule => '26 */4 * * *');
SELECT cron.alter_job(10, schedule => '27 */4 * * *');
SELECT cron.alter_job(11, schedule => '15 */6 * * *');
SELECT cron.alter_job(12, schedule => '28 */4 * * *');
SELECT cron.alter_job(13, schedule => '29 */4 * * *');
SELECT cron.alter_job(14, schedule => '30 */4 * * *');
SELECT cron.alter_job(4,  schedule => '35 */6 * * *');
SELECT cron.alter_job(18, schedule => '10 */2 * * *');

-- 8. Atomic batch-patch RPCs to eliminate thousands of per-row PostgREST HTTP requests
CREATE OR REPLACE FUNCTION public.pipeline_patch_offers_batch(
  p_secret text,
  p_patches jsonb DEFAULT '[]'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
SET statement_timeout TO '25s'
AS $$
DECLARE
  v_updated integer := 0;
  v_history_inserted integer := 0;
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  IF p_patches IS NULL OR jsonb_typeof(p_patches) <> 'array' OR jsonb_array_length(p_patches) = 0 THEN
    RETURN jsonb_build_object('updated', 0, 'price_history_inserted', 0);
  END IF;

  WITH patch_rows AS (
    SELECT DISTINCT ON (NULLIF(BTRIM(elem->>'id'), ''))
      NULLIF(BTRIM(elem->>'id'), '') AS id,
      elem
    FROM jsonb_array_elements(p_patches) AS elem
    WHERE NULLIF(BTRIM(elem->>'id'), '') IS NOT NULL
  ),
  before_prices AS (
    SELECT o.id, o.current_price AS old_price
    FROM public.store_offers o
    JOIN patch_rows pr ON pr.id = o.id
  ),
  updated_offers AS (
    UPDATE public.store_offers o
    SET
      current_price = CASE
        WHEN pr.elem ? 'current_price' AND NULLIF(BTRIM(pr.elem->>'current_price'), '') IS NOT NULL
          THEN (pr.elem->>'current_price')::numeric
        ELSE o.current_price
      END,
      original_price = CASE
        WHEN pr.elem ? 'original_price'
          THEN CASE
            WHEN pr.elem->'original_price' = 'null'::jsonb OR NULLIF(BTRIM(pr.elem->>'original_price'), '') IS NULL THEN NULL
            ELSE (pr.elem->>'original_price')::numeric
          END
        ELSE o.original_price
      END,
      discount_pct = CASE
        WHEN pr.elem ? 'discount_pct'
          THEN CASE
            WHEN pr.elem->'discount_pct' = 'null'::jsonb OR NULLIF(BTRIM(pr.elem->>'discount_pct'), '') IS NULL THEN NULL
            ELSE (pr.elem->>'discount_pct')::numeric
          END
        ELSE o.discount_pct
      END,
      available_sizes = CASE
        WHEN pr.elem ? 'available_sizes' AND jsonb_typeof(pr.elem->'available_sizes') = 'array'
          THEN pr.elem->'available_sizes'
        ELSE o.available_sizes
      END,
      gallery_images = CASE
        WHEN pr.elem ? 'gallery_images' AND jsonb_typeof(pr.elem->'gallery_images') = 'array'
          THEN pr.elem->'gallery_images'
        ELSE o.gallery_images
      END,
      product_url = CASE
        WHEN pr.elem ? 'product_url' AND NULLIF(BTRIM(pr.elem->>'product_url'), '') IS NOT NULL
          THEN pr.elem->>'product_url'
        ELSE o.product_url
      END,
      image_url = CASE
        WHEN pr.elem ? 'image_url' AND NULLIF(BTRIM(pr.elem->>'image_url'), '') IS NOT NULL
          THEN pr.elem->>'image_url'
        ELSE o.image_url
      END,
      in_stock = CASE
        WHEN pr.elem ? 'in_stock' AND NULLIF(BTRIM(pr.elem->>'in_stock'), '') IS NOT NULL
          THEN (pr.elem->>'in_stock')::boolean
        ELSE o.in_stock
      END,
      shipping_cost = CASE
        WHEN pr.elem ? 'shipping_cost' AND NULLIF(BTRIM(pr.elem->>'shipping_cost'), '') IS NOT NULL
          THEN (pr.elem->>'shipping_cost')::numeric
        ELSE o.shipping_cost
      END,
      free_shipping_threshold = CASE
        WHEN pr.elem ? 'free_shipping_threshold'
          THEN CASE
            WHEN pr.elem->'free_shipping_threshold' = 'null'::jsonb OR NULLIF(BTRIM(pr.elem->>'free_shipping_threshold'), '') IS NULL THEN NULL
            ELSE (pr.elem->>'free_shipping_threshold')::numeric
          END
        ELSE o.free_shipping_threshold
      END,
      courier = CASE
        WHEN pr.elem ? 'courier' AND NULLIF(BTRIM(pr.elem->>'courier'), '') IS NOT NULL
          THEN pr.elem->>'courier'
        ELSE o.courier
      END,
      last_checked_at = CASE
        WHEN pr.elem ? 'last_checked_at' AND NULLIF(BTRIM(pr.elem->>'last_checked_at'), '') IS NOT NULL
          THEN (pr.elem->>'last_checked_at')::timestamptz
        ELSE NOW()
      END
    FROM patch_rows pr
    WHERE o.id = pr.id
    RETURNING o.id, o.current_price, (pr.elem ? 'current_price') AS had_price_patch
  ),
  price_changes AS (
    SELECT uo.id, uo.current_price
    FROM updated_offers uo
    JOIN before_prices bp ON bp.id = uo.id
    WHERE uo.had_price_patch
      AND uo.current_price > 0
      AND (bp.old_price IS NULL OR ABS(uo.current_price - bp.old_price) > 0.01)
      AND NOT EXISTS (
        SELECT 1 FROM public.price_history ph
        WHERE ph.offer_id = uo.id
          AND ph.recorded_at >= NOW() - INTERVAL '24 hours'
          AND ABS(ph.price - uo.current_price) <= 0.01
      )
  ),
  ins_ph AS (
    INSERT INTO public.price_history (offer_id, price)
    SELECT id, current_price FROM price_changes
    RETURNING id
  )
  SELECT
    (SELECT COUNT(*)::int FROM updated_offers),
    (SELECT COUNT(*)::int FROM ins_ph)
  INTO v_updated, v_history_inserted;

  RETURN jsonb_build_object(
    'updated', v_updated,
    'price_history_inserted', v_history_inserted
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_patch_offers_batch(text, jsonb) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_mark_offers_oos_batch(
  p_secret text,
  p_offer_ids text[] DEFAULT ARRAY[]::text[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
SET statement_timeout TO '20s'
AS $$
DECLARE
  v_marked integer := 0;
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  IF p_offer_ids IS NULL OR array_length(p_offer_ids, 1) IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE public.store_offers
  SET in_stock = FALSE,
      available_sizes = '[]'::jsonb,
      last_checked_at = NOW()
  WHERE id = ANY(p_offer_ids);

  GET DIAGNOSTICS v_marked = ROW_COUNT;
  RETURN v_marked;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_mark_offers_oos_batch(text, text[]) TO anon, authenticated, service_role;
