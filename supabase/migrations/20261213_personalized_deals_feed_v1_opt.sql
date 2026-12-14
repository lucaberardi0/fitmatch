-- ============================================================================
-- FitMatch: Index-Backed Candidate Union for Sub-300ms Personalized Deals Feed
-- ============================================================================

CREATE INDEX IF NOT EXISTS idx_mv_home_highlights_pool_lbrand_score
    ON public.mv_home_highlights_pool (lbrand, deal_score DESC);

CREATE INDEX IF NOT EXISTS idx_mv_home_highlights_pool_lcat_score
    ON public.mv_home_highlights_pool (lcat, deal_score DESC);

CREATE OR REPLACE FUNCTION public.get_personalized_deals_feed_v1(
    p_shoe_size text DEFAULT NULL::text,
    p_apparel_size text DEFAULT NULL::text,
    p_sports text[] DEFAULT NULL::text[],
    p_brands text[] DEFAULT NULL::text[],
    p_followed_stores text[] DEFAULT NULL::text[],
    p_hidden_stores text[] DEFAULT NULL::text[],
    p_gender text DEFAULT NULL::text,
    p_limit integer DEFAULT 40,
    p_offset integer DEFAULT 0
)
RETURNS TABLE(
    id text,
    product_id text,
    store_id text,
    store_name text,
    raw_title text,
    product_canonical_name text,
    product_brand text,
    product_category text,
    product_gender text,
    current_price numeric,
    original_price numeric,
    discount_pct numeric,
    product_url text,
    image_url text,
    available_sizes jsonb,
    size_count integer,
    multi_store_count integer,
    market_min_price numeric,
    market_max_price numeric,
    cross_store_savings numeric,
    is_best_market_price boolean,
    is_all_time_low boolean,
    price_drop_eur numeric,
    has_free_shipping boolean,
    shipping_cost numeric,
    free_shipping_threshold numeric,
    courier text,
    store_rating numeric,
    store_formatted_review_count text,
    store_review_count integer,
    store_logo_url text,
    deal_score numeric,
    last_checked_at timestamp with time zone,
    total_matching integer
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
    v_shoe text := TRIM(COALESCE(p_shoe_size, ''));
    v_apparel text := TRIM(COALESCE(p_apparel_size, ''));
    v_gender text := CASE lower(trim(COALESCE(p_gender, '')))
        WHEN 'uomo' THEN 'uomo'
        WHEN 'donna' THEN 'donna'
        ELSE ''
    END;
    v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 40), 60));
    v_offset integer := GREATEST(0, LEAST(COALESCE(p_offset, 0), 400));
    v_base_cap integer := GREATEST(400, LEAST(v_offset + v_limit + 260, 1200));
    v_sports text[] := ARRAY(
        SELECT DISTINCT lower(trim(s))
        FROM unnest(COALESCE(p_sports, ARRAY[]::text[])) s
        WHERE trim(s) <> ''
    );
    v_brands text[] := ARRAY(
        SELECT DISTINCT lower(trim(b))
        FROM unnest(COALESCE(p_brands, ARRAY[]::text[])) b
        WHERE trim(b) <> ''
    );
    v_followed text[] := ARRAY(
        SELECT DISTINCT lower(trim(f))
        FROM unnest(COALESCE(p_followed_stores, ARRAY[]::text[])) f
        WHERE trim(f) <> ''
    );
    v_hidden text[] := ARRAY(
        SELECT DISTINCT lower(trim(h))
        FROM unnest(COALESCE(p_hidden_stores, ARRAY[]::text[])) h
        WHERE trim(h) <> ''
    );
    v_norm_cats text[] := ARRAY(
        SELECT DISTINCT mapped_cat
        FROM unnest(v_sports) sp,
        LATERAL (
            SELECT unnest(
                CASE
                    WHEN sp LIKE '%running%' OR sp LIKE '%corsa%' THEN ARRAY['running']
                    WHEN sp LIKE '%trail%' OR sp LIKE '%outdoor%' OR sp LIKE '%trekking%' THEN ARRAY['outdoor']
                    WHEN sp LIKE '%ciclismo%' OR sp LIKE '%cycling%' OR sp LIKE '%bici%' THEN ARRAY['cycling', 'smartwatch']
                    WHEN sp LIKE '%fitness%' OR sp LIKE '%palestra%' OR sp LIKE '%gym%' THEN ARRAY['fitness']
                    WHEN sp LIKE '%padel%' AND sp LIKE '%tennis%' THEN ARRAY['padel', 'tennis']
                    WHEN sp LIKE '%padel%' THEN ARRAY['padel']
                    WHEN sp LIKE '%tennis%' THEN ARRAY['tennis']
                    WHEN sp LIKE '%calcio%' OR sp LIKE '%calcetto%' THEN ARRAY['calcio']
                    WHEN sp LIKE '%basket%' THEN ARRAY['basket']
                    WHEN sp LIKE '%sci%' OR sp LIKE '%neve%' OR sp LIKE '%winter%' THEN ARRAY['sci']
                    WHEN sp LIKE '%nuoto%' OR sp LIKE '%swim%' THEN ARRAY['nuoto']
                    WHEN sp LIKE '%nutriz%' THEN ARRAY['nutrizione']
                    WHEN sp LIKE '%smartwatch%' OR sp LIKE '%gps%' THEN ARRAY['smartwatch']
                    ELSE ARRAY[sp]
                END
            ) AS mapped_cat
        ) m_cats
    );
    v_expanded_cats text[];
    v_size_tokens text[] := ARRAY[]::text[];
BEGIN
    v_expanded_cats := ARRAY(
        SELECT DISTINCT c_mapped
        FROM unnest(COALESCE(v_norm_cats, ARRAY[]::text[])) nc,
        LATERAL (
            SELECT unnest(
                CASE nc
                    WHEN 'running' THEN ARRAY['running_shoes', 'shoes', 'trail_running']
                    WHEN 'outdoor' THEN ARRAY['trail_running', 'outdoor', 'jacket']
                    WHEN 'cycling' THEN ARRAY['cycling', 'gps_watch', 'eyewear']
                    WHEN 'smartwatch' THEN ARRAY['gps_watch', 'sensor']
                    WHEN 'fitness' THEN ARRAY['fitness', 'shoes', 'top', 'pants']
                    WHEN 'padel' THEN ARRAY['padel', 'racket']
                    WHEN 'tennis' THEN ARRAY['tennis', 'racket']
                    WHEN 'calcio' THEN ARRAY['football_boots', 'calcio']
                    WHEN 'basket' THEN ARRAY['basketball_shoes', 'basket']
                    WHEN 'sci' THEN ARRAY['ski', 'sci', 'jacket']
                    WHEN 'nuoto' THEN ARRAY['swim', 'nuoto']
                    ELSE ARRAY[nc]
                END
            ) AS c_mapped
        ) ec
    );

    IF v_shoe <> '' THEN
        v_size_tokens := v_size_tokens || ARRAY[
            v_shoe,
            replace(v_shoe, '.', ','),
            replace(v_shoe, ',', '.'),
            'EU ' || v_shoe
        ];
    END IF;
    IF v_apparel <> '' THEN
        v_size_tokens := v_size_tokens || ARRAY[upper(v_apparel), lower(v_apparel), v_apparel];
    END IF;

    RETURN QUERY
    WITH candidate_ids AS (
        (
            SELECT m.id
            FROM public.mv_home_highlights_pool m
            WHERE (cardinality(v_hidden) = 0 OR m.store_id <> ALL(v_hidden))
              AND (
                  v_gender = ''
                  OR (v_gender = 'uomo' AND COALESCE(m.lgender, '') <> 'donna')
                  OR (v_gender = 'donna' AND COALESCE(m.lgender, '') <> 'uomo')
              )
            ORDER BY m.deal_score DESC
            LIMIT v_base_cap
        )
        UNION
        (
            SELECT m.id
            FROM public.mv_home_highlights_pool m
            WHERE cardinality(v_followed) > 0
              AND m.store_id = ANY(v_followed)
              AND (cardinality(v_hidden) = 0 OR m.store_id <> ALL(v_hidden))
            ORDER BY m.deal_score DESC
            LIMIT 180
        )
        UNION
        (
            SELECT m.id
            FROM public.mv_home_highlights_pool m
            WHERE cardinality(v_brands) > 0
              AND m.lbrand = ANY(v_brands)
              AND (cardinality(v_hidden) = 0 OR m.store_id <> ALL(v_hidden))
            ORDER BY m.deal_score DESC
            LIMIT 180
        )
        UNION
        (
            SELECT m.id
            FROM public.mv_home_highlights_pool m
            WHERE cardinality(v_expanded_cats) > 0
              AND m.lcat = ANY(v_expanded_cats)
              AND (cardinality(v_hidden) = 0 OR m.store_id <> ALL(v_hidden))
            ORDER BY m.deal_score DESC
            LIMIT 180
        )
        UNION
        (
            SELECT m.id
            FROM public.mv_home_highlights_pool m
            WHERE cardinality(v_size_tokens) > 0
              AND m.available_sizes ?| v_size_tokens
              AND (cardinality(v_hidden) = 0 OR m.store_id <> ALL(v_hidden))
            ORDER BY m.deal_score DESC
            LIMIT 220
        )
    ),
    scored AS (
        SELECT
            m.id,
            COALESCE(NULLIF(m.product_id, ''), m.id) AS prod_key,
            m.store_id,
            m.lbrand,
            m.norm_title_key,
            m.current_price,
            m.eff_discount_pct,
            m.deal_score,
            m.size_count,
            m.multi_store_count,
            m.market_min_price,
            m.market_max_price,
            m.cross_store_savings,
            m.is_best_market_price,
            m.is_all_time_low,
            m.price_drop_eur,
            m.has_free_shipping,
            (
                m.deal_score
                + COALESCE(m.eff_discount_pct, 0) * 0.35
                + CASE WHEN m.is_all_time_low THEN 14.0 ELSE 0.0 END
                + CASE WHEN m.is_best_market_price AND COALESCE(m.multi_store_count, 0) >= 2 THEN 10.0 ELSE 0.0 END
                + LEAST(COALESCE(m.cross_store_savings, 0), 120.0) * 0.15
                + CASE
                    WHEN cardinality(v_followed) > 0 AND m.store_id = ANY(v_followed) THEN 22.0
                    ELSE 0.0
                  END
                + CASE
                    WHEN cardinality(v_brands) > 0 AND m.lbrand = ANY(v_brands) THEN 26.0
                    ELSE 0.0
                  END
                + CASE
                    WHEN cardinality(v_norm_cats) > 0 AND EXISTS (
                        SELECT 1
                        FROM unnest(v_norm_cats) nc
                        WHERE public.deals_matches_category(nc, m.lcat, m.lbrand, m.lgender, m.lt, m.current_price)
                    ) THEN 22.0
                    ELSE 0.0
                  END
                + CASE
                    WHEN v_shoe <> ''
                     AND m.lcat IN ('shoes', 'running_shoes', 'trail_running', 'football_boots', 'basketball_shoes', 'outdoor')
                     AND public.deals_matches_size(m.available_sizes, v_shoe) THEN 28.0
                    ELSE 0.0
                  END
                + CASE
                    WHEN v_apparel <> ''
                     AND m.lcat IN ('top', 'pants', 'jacket', 'apparel', 'swim', 'fitness')
                     AND public.deals_matches_size(m.available_sizes, v_apparel) THEN 22.0
                    ELSE 0.0
                  END
                + CASE
                    WHEN v_gender <> '' AND m.lgender = v_gender THEN 14.0
                    ELSE 0.0
                  END
            )::numeric AS personal_score
        FROM candidate_ids ci
        JOIN public.mv_home_highlights_pool m ON m.id = ci.id
        WHERE (
            v_gender = ''
            OR (v_gender = 'uomo' AND COALESCE(m.lgender, '') <> 'donna')
            OR (v_gender = 'donna' AND COALESCE(m.lgender, '') <> 'uomo')
        )
    ),
    dedup_prod AS (
        SELECT DISTINCT ON (s.prod_key)
            s.*
        FROM scored s
        ORDER BY s.prod_key, s.personal_score DESC, s.current_price ASC
    ),
    dedup_title AS (
        SELECT DISTINCT ON (dp.norm_title_key)
            dp.*
        FROM dedup_prod dp
        ORDER BY dp.norm_title_key, dp.personal_score DESC, dp.current_price ASC
    ),
    diversified AS (
        SELECT
            dt.*,
            ROW_NUMBER() OVER (
                PARTITION BY dt.store_id
                ORDER BY dt.personal_score DESC, dt.eff_discount_pct DESC, dt.current_price ASC
            ) AS store_rn,
            ROW_NUMBER() OVER (
                PARTITION BY COALESCE(NULLIF(dt.lbrand, ''), dt.store_id)
                ORDER BY dt.personal_score DESC, dt.eff_discount_pct DESC, dt.current_price ASC
            ) AS brand_rn
        FROM dedup_title dt
    ),
    ranked AS (
        SELECT
            d.*,
            (
                d.personal_score
                - GREATEST(d.store_rn - 2, 0) * 6.0
                - GREATEST(d.brand_rn - 3, 0) * 3.5
            )::numeric AS effective_rank,
            COUNT(*) OVER ()::integer AS total_cnt
        FROM diversified d
        WHERE d.store_rn <= 12
    ),
    winners AS (
        SELECT r.*
        FROM ranked r
        ORDER BY r.effective_rank DESC, r.eff_discount_pct DESC, r.current_price ASC, r.id ASC
        OFFSET v_offset
        LIMIT v_limit
    )
    SELECT
        w.id,
        m.product_id,
        w.store_id,
        m.store_name,
        m.raw_title,
        m.product_canonical_name,
        m.product_brand,
        m.product_category,
        m.product_gender,
        so.current_price,
        so.original_price,
        w.eff_discount_pct AS discount_pct,
        so.product_url,
        so.image_url,
        so.available_sizes,
        w.size_count,
        w.multi_store_count,
        w.market_min_price,
        w.market_max_price,
        w.cross_store_savings,
        w.is_best_market_price,
        w.is_all_time_low,
        w.price_drop_eur,
        w.has_free_shipping,
        COALESCE(so.shipping_cost, CASE WHEN w.has_free_shipping THEN 0.0 ELSE st.standard_shipping_cost END) AS shipping_cost,
        COALESCE(so.free_shipping_threshold, st.free_shipping_threshold) AS free_shipping_threshold,
        COALESCE(so.courier, st.courier) AS courier,
        st.rating AS store_rating,
        st.formatted_review_count AS store_formatted_review_count,
        st.review_count AS store_review_count,
        st.logo_url AS store_logo_url,
        w.deal_score,
        so.last_checked_at,
        w.total_cnt AS total_matching
    FROM winners w
    JOIN public.mv_home_highlights_pool m ON m.id = w.id
    JOIN public.store_offers so ON so.id = w.id
    LEFT JOIN public.stores st ON lower(st.id) = w.store_id
    WHERE so.in_stock IS DISTINCT FROM false
      AND so.current_price > 0
    ORDER BY w.effective_rank DESC, w.eff_discount_pct DESC, w.current_price ASC, w.id ASC;
END;
$function$;

ANALYZE public.mv_home_highlights_pool;
