-- ============================================================================
-- Phase 2: Size Accuracy Cleanup, Exact-URL Deduplication, Batch raw_title Support
-- and Immediate Pipeline Materialized View Refresh RPC
-- ============================================================================

-- 1. Strip trailing variant size tokens from Solebox raw_title
UPDATE public.store_offers
SET raw_title = regexp_replace(
  raw_title,
  '[\s,\-–—|•]+(?:size|taglia|gr\.?|größe)\s*[:\-]?\s*(?:\d{1,2}(?:(?:\s*(?:1/3|2/3|1/2)|[.,/]\d+)|[⅓⅔½])?(?:\s*/\s*\d{1,2})?|(?:[234]?X{1,3}[SML]|[SML])(?:\s*/\s*(?:X{1,2}[SML]|[SML]))?|one\s*size|no\s*size|unica|os)\s*$',
  '',
  'i'
)
WHERE store_id = 'solebox'
  AND raw_title ~* '[\s,\-–—|•]+(?:size|taglia|gr\.?|größe)\s*[:\-]?\s*(?:\d{1,2}(?:(?:\s*(?:1/3|2/3|1/2)|[.,/]\d+)|[⅓⅔½])?(?:\s*/\s*\d{1,2})?|(?:[234]?X{1,3}[SML]|[SML])(?:\s*/\s*(?:X{1,2}[SML]|[SML]))?|one\s*size|no\s*size|unica|os)\s*$';

-- 2. Strip trailing Size tokens from Solebox canonical_name on public.products
UPDATE public.products p
SET canonical_name = regexp_replace(
  p.canonical_name,
  '\s+size(?:\s+(?:one|no\s+size|unica|os|\d+(?:\s+\d+){0,2}|[234]?x{0,3}[sml](?:\s+x{0,2}[sml])?))?\s*$',
  '',
  'i'
)
WHERE EXISTS (
  SELECT 1 FROM public.store_offers o
  WHERE o.product_id = p.id AND o.store_id = 'solebox'
)
AND p.canonical_name ~* '\s+size(?:\s+(?:one|no\s+size|unica|os|\d+(?:\s+\d+){0,2}|[234]?x{0,3}[sml](?:\s+x{0,2}[sml])?))?\s*$';

-- 3. Deduplicate exact-URL duplicate rows on alltricks & top4running
--    Keep the single highest-quality row per (store_id, product_url).
WITH ranked AS (
  SELECT
    id,
    ROW_NUMBER() OVER (
      PARTITION BY store_id, product_url
      ORDER BY
        in_stock DESC,
        CASE
          WHEN jsonb_typeof(available_sizes) = 'array' THEN jsonb_array_length(available_sizes)
          ELSE 0
        END DESC,
        last_checked_at DESC NULLS LAST,
        id ASC
    ) AS rn
  FROM public.store_offers
  WHERE store_id IN ('alltricks', 'top4running')
    AND product_url IS NOT NULL
    AND BTRIM(product_url) <> ''
)
DELETE FROM public.store_offers o
USING ranked r
WHERE o.id = r.id
  AND r.rn > 1;

-- 4. Allow pipeline_patch_offers_batch to also update raw_title when provided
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
      raw_title = CASE
        WHEN pr.elem ? 'raw_title' AND NULLIF(BTRIM(pr.elem->>'raw_title'), '') IS NOT NULL
          THEN BTRIM(pr.elem->>'raw_title')
        ELSE o.raw_title
      END,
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

-- 5. Pipeline RPC to refresh Home/Deals/Store Materialized Views right after syncs
CREATE OR REPLACE FUNCTION public.pipeline_refresh_catalog_mvs(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
SET statement_timeout TO '120s'
AS $$
DECLARE
  v_results jsonb := '{}'::jsonb;
  v_mv text;
  v_mvs text[] := ARRAY[
    'mv_deals_catalog_v2',
    'mv_home_showcases_v2',
    'mv_home_highlights_pool',
    'mv_store_catalog_v2',
    'mv_store_overview_v2'
  ];
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  FOREACH v_mv IN ARRAY v_mvs LOOP
    BEGIN
      EXECUTE format('REFRESH MATERIALIZED VIEW CONCURRENTLY public.%I', v_mv);
      v_results := v_results || jsonb_build_object(v_mv, 'ok');
    EXCEPTION WHEN OTHERS THEN
      v_results := v_results || jsonb_build_object(v_mv, SQLERRM);
    END;
  END LOOP;

  RETURN v_results;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_refresh_catalog_mvs(text) TO anon, authenticated, service_role;
