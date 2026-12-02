-- ============================================================================
-- FitMatch: Pipeline Resilience, Secure Upsert RPC & Targeted Indexes
-- 1. Optimizes get_priority_products_for_refresh + sets 15s statement_timeout
--    so scheduled price refresh never trips the 3s anon role statement_timeout
-- 2. Adds least-privilege SECURITY DEFINER RPC pipeline_upsert_catalog_batch
--    gated by PIPELINE_ADMIN_SECRET (25s statement_timeout, atomic products+offers)
-- 3. Adds targeted indexes for stale-offer rotation & price_history lookups
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_priority_products_for_refresh(
    p_limit integer DEFAULT 40,
    p_stale_hours integer DEFAULT 24
)
RETURNS TABLE(
    id text,
    canonical_name text,
    brand text,
    category text,
    gender text,
    priority_tier text,
    target_store_ids text[],
    oldest_offer_checked_at timestamp with time zone
)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
SET statement_timeout TO '15s'
AS $function$
  WITH wishlist_candidates AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      'wishlist'::text AS priority_tier,
      1 AS tier_rank,
      1000.0::numeric AS score_rank,
      ARRAY_AGG(DISTINCT o.store_id) AS target_store_ids,
      MIN(o.last_checked_at) AS oldest_offer_checked_at
    FROM public.wishlists w
    JOIN public.products p
      ON (w.product_id IS NOT NULL AND p.id = w.product_id)
      OR (w.product_id IS NULL AND LOWER(p.canonical_name) = LOWER(w.canonical_name))
    JOIN public.store_offers o
      ON o.product_id = p.id
    WHERE p.category IS DISTINCT FROM 'non_sport'
    GROUP BY p.id, p.canonical_name, p.brand, p.category, p.gender
    HAVING MAX(o.last_checked_at) IS NULL
        OR MAX(o.last_checked_at) < NOW() - INTERVAL '12 hours'
  ),
  home_candidates AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      'home_showcase'::text AS priority_tier,
      2 AS tier_rank,
      (1200.0 - LEAST(MIN(h.rn), 16) * 40.0 + MAX(h.home_score))::numeric AS score_rank,
      ARRAY_AGG(DISTINCT h.store_id) AS target_store_ids,
      MIN(so.last_checked_at) AS oldest_offer_checked_at
    FROM public.mv_home_showcases_v2 h
    JOIN public.store_offers so ON so.id = h.id
    JOIN public.products p ON p.id = h.product_id
    WHERE h.rn <= 12
      AND (
        so.last_checked_at IS NULL
        OR so.last_checked_at < NOW() - make_interval(hours => GREATEST(1, COALESCE(p_stale_hours, 24)))
      )
    GROUP BY p.id, p.canonical_name, p.brand, p.category, p.gender
  ),
  deals_per_store AS (
    SELECT
      d.product_id,
      d.store_id,
      d.deal_score,
      d.last_checked_at,
      ROW_NUMBER() OVER (
        PARTITION BY d.store_id
        ORDER BY
          (CASE WHEN d.last_checked_at IS NULL OR d.last_checked_at < NOW() - INTERVAL '7 days' THEN 0 ELSE 1 END) ASC,
          d.deal_score DESC
      ) AS store_rn
    FROM public.mv_deals_catalog_v2 d
    WHERE d.product_id IS NOT NULL
      AND NOT d.is_non_sport
      AND (
        d.last_checked_at IS NULL
        OR d.last_checked_at < NOW() - make_interval(hours => GREATEST(1, COALESCE(p_stale_hours, 24)))
      )
  ),
  deals_candidates AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      'deals_showcase'::text AS priority_tier,
      3 AS tier_rank,
      (1000.0 - LEAST(MIN(dps.store_rn), 50) * 15.0 + MAX(dps.deal_score))::numeric AS score_rank,
      ARRAY_AGG(DISTINCT dps.store_id) AS target_store_ids,
      MIN(dps.last_checked_at) AS oldest_offer_checked_at
    FROM deals_per_store dps
    JOIN public.products p ON p.id = dps.product_id
    WHERE dps.store_rn <= 25
    GROUP BY p.id, p.canonical_name, p.brand, p.category, p.gender
  ),
  oldest_products AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      p.updated_at
    FROM public.products p
    WHERE p.category IS DISTINCT FROM 'non_sport'
      AND (p.updated_at IS NULL OR p.updated_at < NOW() - INTERVAL '48 hours')
    ORDER BY p.updated_at ASC NULLS FIRST
    LIMIT GREATEST(COALESCE(p_limit, 40) * 2, 40)
  ),
  oldest_catalog AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      'catalog_oldest'::text AS priority_tier,
      4 AS tier_rank,
      0.0::numeric AS score_rank,
      ARRAY_AGG(DISTINCT o.store_id) AS target_store_ids,
      MIN(o.last_checked_at) AS oldest_offer_checked_at
    FROM oldest_products p
    JOIN public.store_offers o ON o.product_id = p.id
    GROUP BY p.id, p.canonical_name, p.brand, p.category, p.gender
  ),
  combined AS (
    SELECT * FROM wishlist_candidates
    UNION ALL
    SELECT * FROM home_candidates
    UNION ALL
    SELECT * FROM deals_candidates
    UNION ALL
    SELECT * FROM oldest_catalog
  ),
  deduped AS (
    SELECT DISTINCT ON (c.id)
      c.id,
      c.canonical_name,
      c.brand,
      c.category,
      c.gender,
      c.priority_tier,
      c.tier_rank,
      c.score_rank,
      c.target_store_ids,
      c.oldest_offer_checked_at
    FROM combined c
    ORDER BY c.id, c.tier_rank ASC, c.score_rank DESC
  )
  SELECT
    d.id,
    d.canonical_name,
    d.brand,
    d.category,
    d.gender,
    d.priority_tier,
    d.target_store_ids,
    d.oldest_offer_checked_at
  FROM deduped d
  ORDER BY
    d.tier_rank ASC,
    d.score_rank DESC,
    d.oldest_offer_checked_at ASC NULLS FIRST
  LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 40), 200));
$function$;

GRANT EXECUTE ON FUNCTION public.get_priority_products_for_refresh(integer, integer) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pipeline_upsert_catalog_batch(
    p_secret text,
    p_products jsonb DEFAULT '[]'::jsonb,
    p_offers jsonb DEFAULT '[]'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
SET statement_timeout TO '25s'
AS $$
DECLARE
    v_products_upserted integer := 0;
    v_offers_upserted integer := 0;
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);

    IF p_products IS NOT NULL AND jsonb_typeof(p_products) = 'array' AND jsonb_array_length(p_products) > 0 THEN
        WITH dedup_prods AS (
            SELECT DISTINCT ON (NULLIF(BTRIM(elem->>'id'), ''))
                NULLIF(BTRIM(elem->>'id'), '') AS id,
                COALESCE(NULLIF(BTRIM(elem->>'canonical_name'), ''), NULLIF(BTRIM(elem->>'id'), '')) AS canonical_name,
                NULLIF(BTRIM(elem->>'brand'), '') AS brand,
                COALESCE(NULLIF(BTRIM(elem->>'category'), ''), 'gear') AS category,
                COALESCE(NULLIF(BTRIM(elem->>'gender'), ''), 'Unisex') AS gender,
                NULLIF(BTRIM(elem->>'image_url'), '') AS image_url,
                CASE
                    WHEN jsonb_typeof(elem->'gallery_images') = 'array' THEN elem->'gallery_images'
                    ELSE '[]'::jsonb
                END AS gallery_images,
                COALESCE(NULLIF(BTRIM(elem->>'updated_at'), '')::timestamptz, NOW()) AS updated_at
            FROM jsonb_array_elements(p_products) AS elem
            WHERE NULLIF(BTRIM(elem->>'id'), '') IS NOT NULL
        )
        INSERT INTO public.products (
            id, canonical_name, brand, category, gender, image_url, gallery_images, updated_at
        )
        SELECT id, canonical_name, brand, category, gender, image_url, gallery_images, updated_at
        FROM dedup_prods
        ON CONFLICT (id) DO UPDATE SET
            canonical_name = EXCLUDED.canonical_name,
            brand = COALESCE(EXCLUDED.brand, products.brand),
            category = EXCLUDED.category,
            gender = COALESCE(EXCLUDED.gender, products.gender),
            image_url = COALESCE(EXCLUDED.image_url, products.image_url),
            gallery_images = EXCLUDED.gallery_images,
            updated_at = EXCLUDED.updated_at;

        GET DIAGNOSTICS v_products_upserted = ROW_COUNT;
    END IF;

    IF p_offers IS NOT NULL AND jsonb_typeof(p_offers) = 'array' AND jsonb_array_length(p_offers) > 0 THEN
        WITH dedup_offers AS (
            SELECT DISTINCT ON (NULLIF(BTRIM(elem->>'id'), ''))
                NULLIF(BTRIM(elem->>'id'), '') AS id,
                NULLIF(BTRIM(elem->>'product_id'), '') AS product_id,
                NULLIF(BTRIM(elem->>'store_id'), '') AS store_id,
                NULLIF(BTRIM(elem->>'store_name'), '') AS store_name,
                elem->>'raw_title' AS raw_title,
                NULLIF(BTRIM(elem->>'current_price'), '')::numeric AS current_price,
                NULLIF(BTRIM(elem->>'original_price'), '')::numeric AS original_price,
                NULLIF(BTRIM(elem->>'discount_pct'), '')::numeric AS discount_pct,
                elem->>'product_url' AS product_url,
                NULLIF(BTRIM(elem->>'image_url'), '') AS image_url,
                CASE
                    WHEN jsonb_typeof(elem->'gallery_images') = 'array' THEN elem->'gallery_images'
                    ELSE '[]'::jsonb
                END AS gallery_images,
                COALESCE(NULLIF(BTRIM(elem->>'in_stock'), '')::boolean, true) AS in_stock,
                CASE
                    WHEN jsonb_typeof(elem->'available_sizes') = 'array' THEN elem->'available_sizes'
                    ELSE '[]'::jsonb
                END AS available_sizes,
                NULLIF(BTRIM(elem->>'shipping_cost'), '')::numeric AS shipping_cost,
                NULLIF(BTRIM(elem->>'free_shipping_threshold'), '')::numeric AS free_shipping_threshold,
                NULLIF(BTRIM(elem->>'courier'), '') AS courier,
                COALESCE(NULLIF(BTRIM(elem->>'last_checked_at'), '')::timestamptz, NOW()) AS last_checked_at
            FROM jsonb_array_elements(p_offers) AS elem
            WHERE NULLIF(BTRIM(elem->>'id'), '') IS NOT NULL
              AND NULLIF(BTRIM(elem->>'product_id'), '') IS NOT NULL
              AND NULLIF(BTRIM(elem->>'current_price'), '')::numeric > 0
        )
        INSERT INTO public.store_offers (
            id, product_id, store_id, store_name, raw_title,
            current_price, original_price, discount_pct,
            product_url, image_url, gallery_images,
            in_stock, available_sizes,
            shipping_cost, free_shipping_threshold, courier, last_checked_at
        )
        SELECT
            d.id, d.product_id, d.store_id, d.store_name, d.raw_title,
            d.current_price, d.original_price, d.discount_pct,
            d.product_url, d.image_url, d.gallery_images,
            d.in_stock, d.available_sizes,
            d.shipping_cost, d.free_shipping_threshold, d.courier, d.last_checked_at
        FROM dedup_offers d
        WHERE EXISTS (SELECT 1 FROM public.products p WHERE p.id = d.product_id)
        ON CONFLICT (id) DO UPDATE SET
            product_id = EXCLUDED.product_id,
            store_id = COALESCE(EXCLUDED.store_id, store_offers.store_id),
            store_name = COALESCE(EXCLUDED.store_name, store_offers.store_name),
            raw_title = COALESCE(EXCLUDED.raw_title, store_offers.raw_title),
            current_price = EXCLUDED.current_price,
            original_price = EXCLUDED.original_price,
            discount_pct = EXCLUDED.discount_pct,
            product_url = COALESCE(EXCLUDED.product_url, store_offers.product_url),
            image_url = COALESCE(EXCLUDED.image_url, store_offers.image_url),
            gallery_images = EXCLUDED.gallery_images,
            in_stock = EXCLUDED.in_stock,
            available_sizes = EXCLUDED.available_sizes,
            shipping_cost = COALESCE(EXCLUDED.shipping_cost, store_offers.shipping_cost),
            free_shipping_threshold = COALESCE(EXCLUDED.free_shipping_threshold, store_offers.free_shipping_threshold),
            courier = COALESCE(EXCLUDED.courier, store_offers.courier),
            last_checked_at = EXCLUDED.last_checked_at;

        GET DIAGNOSTICS v_offers_upserted = ROW_COUNT;
    END IF;

    RETURN jsonb_build_object(
        'products_upserted', v_products_upserted,
        'offers_upserted', v_offers_upserted
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_upsert_catalog_batch(text, jsonb, jsonb) TO anon, authenticated, service_role;

CREATE INDEX IF NOT EXISTS idx_store_offers_stale_queue
    ON public.store_offers (store_id, last_checked_at ASC NULLS FIRST, id ASC)
    WHERE (in_stock IS DISTINCT FROM false);

CREATE INDEX IF NOT EXISTS idx_history_offer_id_recorded_at
    ON public.price_history (offer_id, recorded_at DESC);
