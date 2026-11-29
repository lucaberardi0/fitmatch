-- Onboarding & Personalization upgrade:
-- 1. Add preferred_gender to user_preferences and expose in get_user_preferences_v1 / upsert_user_preferences_v1
-- 2. Add get_known_brands_v1 RPC for instant dynamic brand loading on onboarding
-- 3. Add optional p_gender filter/boost to get_home_highlights_v2 and get_following_feed_v2

BEGIN;

-- 1. Column preferred_gender on user_preferences
ALTER TABLE public.user_preferences
  ADD COLUMN IF NOT EXISTS preferred_gender text NOT NULL DEFAULT '';

-- 2. Update get_user_preferences_v1()
DROP FUNCTION IF EXISTS public.get_user_preferences_v1();

CREATE OR REPLACE FUNCTION public.get_user_preferences_v1()
 RETURNS TABLE(
   user_name text,
   preferred_shoe_size text,
   preferred_apparel_size text,
   preferred_gender text,
   selected_sports jsonb,
   favorite_brands jsonb,
   min_discount_threshold integer,
   notifications_enabled boolean,
   haptic_feedback_enabled boolean,
   auto_refresh_enabled boolean,
   updated_at timestamp with time zone
 )
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT
    COALESCE(up.user_name, 'Ospite')::text,
    COALESCE(up.preferred_shoe_size, '')::text,
    COALESCE(up.preferred_apparel_size, '')::text,
    COALESCE(up.preferred_gender, '')::text,
    COALESCE(up.selected_sports, '[]'::jsonb),
    COALESCE(up.favorite_brands, '[]'::jsonb),
    COALESCE(up.min_discount_threshold, 20)::integer,
    COALESCE(up.notifications_enabled, true)::boolean,
    COALESCE(up.haptic_feedback_enabled, true)::boolean,
    COALESCE(up.auto_refresh_enabled, true)::boolean,
    up.updated_at
  FROM public.user_preferences up
  WHERE up.user_id = v_uid
  ORDER BY up.updated_at DESC NULLS LAST
  LIMIT 1;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_user_preferences_v1() TO authenticated;

-- 3. Update upsert_user_preferences_v1(...)
DROP FUNCTION IF EXISTS public.upsert_user_preferences_v1(text, text, text, text, jsonb, jsonb, integer, boolean, boolean, boolean);

CREATE OR REPLACE FUNCTION public.upsert_user_preferences_v1(
  p_device_id text DEFAULT NULL::text,
  p_user_name text DEFAULT 'Ospite'::text,
  p_preferred_shoe_size text DEFAULT ''::text,
  p_preferred_apparel_size text DEFAULT ''::text,
  p_selected_sports jsonb DEFAULT '[]'::jsonb,
  p_favorite_brands jsonb DEFAULT '[]'::jsonb,
  p_min_discount_threshold integer DEFAULT 20,
  p_notifications_enabled boolean DEFAULT true,
  p_haptic_feedback_enabled boolean DEFAULT true,
  p_auto_refresh_enabled boolean DEFAULT true,
  p_preferred_gender text DEFAULT ''::text
)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_shoe text := trim(COALESCE(p_preferred_shoe_size, ''));
  v_apparel text := upper(trim(COALESCE(p_preferred_apparel_size, '')));
  v_gender text := CASE lower(trim(COALESCE(p_preferred_gender, '')))
    WHEN 'uomo' THEN 'uomo'
    WHEN 'donna' THEN 'donna'
    ELSE ''
  END;
  v_name text := COALESCE(NULLIF(trim(COALESCE(p_user_name, '')), ''), 'Ospite');
  v_min_disc integer := GREATEST(5, LEAST(80, COALESCE(p_min_discount_threshold, 20)));
  v_sizes jsonb := '[]'::jsonb;
  v_dev text := NULLIF(trim(COALESCE(p_device_id, '')), '');
  v_existing_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RETURN false;
  END IF;

  IF v_shoe <> '' THEN
    v_sizes := v_sizes || to_jsonb(v_shoe);
  END IF;
  IF v_apparel <> '' THEN
    v_sizes := v_sizes || to_jsonb(v_apparel);
  END IF;

  SELECT up.id INTO v_existing_id
  FROM public.user_preferences up
  WHERE up.user_id = v_uid
  ORDER BY up.updated_at DESC NULLS LAST
  LIMIT 1;

  IF v_existing_id IS NOT NULL THEN
    UPDATE public.user_preferences
    SET
      user_name = v_name,
      preferred_shoe_size = v_shoe,
      preferred_apparel_size = v_apparel,
      preferred_gender = v_gender,
      preferred_sizes = v_sizes,
      selected_sports = COALESCE(p_selected_sports, '[]'::jsonb),
      favorite_brands = COALESCE(p_favorite_brands, '[]'::jsonb),
      min_discount_threshold = v_min_disc,
      notifications_enabled = COALESCE(p_notifications_enabled, true),
      haptic_feedback_enabled = COALESCE(p_haptic_feedback_enabled, true),
      auto_refresh_enabled = COALESCE(p_auto_refresh_enabled, true),
      updated_at = now()
    WHERE id = v_existing_id;
  ELSE
    BEGIN
      INSERT INTO public.user_preferences (
        user_id,
        device_id,
        user_name,
        preferred_shoe_size,
        preferred_apparel_size,
        preferred_gender,
        preferred_sizes,
        selected_sports,
        favorite_brands,
        min_discount_threshold,
        notifications_enabled,
        haptic_feedback_enabled,
        auto_refresh_enabled,
        updated_at
      )
      VALUES (
        v_uid,
        v_dev,
        v_name,
        v_shoe,
        v_apparel,
        v_gender,
        v_sizes,
        COALESCE(p_selected_sports, '[]'::jsonb),
        COALESCE(p_favorite_brands, '[]'::jsonb),
        v_min_disc,
        COALESCE(p_notifications_enabled, true),
        COALESCE(p_haptic_feedback_enabled, true),
        COALESCE(p_auto_refresh_enabled, true),
        now()
      );
    EXCEPTION WHEN unique_violation THEN
      INSERT INTO public.user_preferences (
        user_id,
        device_id,
        user_name,
        preferred_shoe_size,
        preferred_apparel_size,
        preferred_gender,
        preferred_sizes,
        selected_sports,
        favorite_brands,
        min_discount_threshold,
        notifications_enabled,
        haptic_feedback_enabled,
        auto_refresh_enabled,
        updated_at
      )
      VALUES (
        v_uid,
        v_uid::text,
        v_name,
        v_shoe,
        v_apparel,
        v_gender,
        v_sizes,
        COALESCE(p_selected_sports, '[]'::jsonb),
        COALESCE(p_favorite_brands, '[]'::jsonb),
        v_min_disc,
        COALESCE(p_notifications_enabled, true),
        COALESCE(p_haptic_feedback_enabled, true),
        COALESCE(p_auto_refresh_enabled, true),
        now()
      );
    END;
  END IF;

  UPDATE public.device_tokens
  SET
    is_active = COALESCE(p_notifications_enabled, true),
    notify_price_drop = COALESCE(p_notifications_enabled, true),
    min_discount_pct = v_min_disc::numeric,
    preferred_size = NULLIF(v_shoe, ''),
    updated_at = now()
  WHERE user_id = v_uid
     OR (v_dev IS NOT NULL AND device_id = v_dev AND (user_id IS NULL OR user_id = v_uid));

  RETURN true;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.upsert_user_preferences_v1(text, text, text, text, jsonb, jsonb, integer, boolean, boolean, boolean, text) TO authenticated;

-- 4. Create get_known_brands_v1 RPC
CREATE OR REPLACE FUNCTION public.get_known_brands_v1(p_limit integer DEFAULT 150)
 RETURNS TABLE(brand text, product_count bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT trim(p.brand)::text AS brand, COUNT(*)::bigint AS product_count
  FROM public.products p
  WHERE p.brand IS NOT NULL AND trim(p.brand) <> ''
  GROUP BY trim(p.brand)
  HAVING COUNT(*) >= 3
  ORDER BY COUNT(*) DESC, trim(p.brand) ASC
  LIMIT GREATEST(10, LEAST(COALESCE(p_limit, 150), 300));
$function$;

GRANT EXECUTE ON FUNCTION public.get_known_brands_v1(integer) TO anon, authenticated;

-- 5. Update get_home_highlights_v2 with p_gender
DROP FUNCTION IF EXISTS public.get_home_highlights_v2(text, text, text[], text[], text[], integer);

CREATE OR REPLACE FUNCTION public.get_home_highlights_v2(
  p_shoe_size text DEFAULT NULL::text,
  p_apparel_size text DEFAULT NULL::text,
  p_sports text[] DEFAULT NULL::text[],
  p_brands text[] DEFAULT NULL::text[],
  p_hidden_stores text[] DEFAULT NULL::text[],
  p_limit_per_section integer DEFAULT 10,
  p_gender text DEFAULT NULL::text
)
 RETURNS TABLE(section_key text, id text, product_id text, store_id text, store_name text, raw_title text, product_canonical_name text, product_brand text, product_category text, product_gender text, current_price numeric, original_price numeric, discount_pct numeric, product_url text, image_url text, gallery_images jsonb, available_sizes jsonb, size_count integer, multi_store_count integer, market_min_price numeric, market_max_price numeric, cross_store_savings numeric, is_best_market_price boolean, is_all_time_low boolean, price_drop_eur numeric, has_free_shipping boolean, shipping_cost numeric, free_shipping_threshold numeric, courier text, deal_score numeric, last_checked_at timestamp with time zone, section_rank integer)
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
    v_has_size boolean := (v_shoe <> '' OR v_apparel <> '');
    v_limit integer := GREATEST(4, LEAST(COALESCE(p_limit_per_section, 10), 20));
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
BEGIN
    RETURN QUERY
    WITH clean_pool AS (
        SELECT
            m.*,
            (
                v_shoe <> ''
                AND m.lcat IN ('shoes', 'running_shoes', 'trail_running', 'football_boots', 'basketball_shoes', 'outdoor')
                AND public.deals_matches_size(m.available_sizes, v_shoe)
            ) AS matches_shoe,
            (
                v_apparel <> ''
                AND m.lcat IN ('top', 'pants', 'jacket', 'apparel', 'swim', 'fitness')
                AND public.deals_matches_size(m.available_sizes, v_apparel)
            ) AS matches_apparel,
            (
                cardinality(v_brands) > 0
                AND (m.lbrand = ANY(v_brands))
            ) AS matches_brand,
            (
                cardinality(v_norm_cats) > 0
                AND EXISTS (
                    SELECT 1
                    FROM unnest(v_norm_cats) nc
                    WHERE public.deals_matches_category(nc, m.lcat, m.lbrand, m.lgender, m.lt, m.current_price)
                )
            ) AS matches_sport,
            (v_gender <> '' AND m.lgender = v_gender) AS matches_gender
        FROM public.mv_home_highlights_pool m
        WHERE (cardinality(v_hidden) = 0 OR lower(m.store_id) <> ALL(v_hidden))
          AND (
              v_gender = ''
              OR (v_gender = 'uomo' AND COALESCE(m.lgender, '') <> 'donna')
              OR (v_gender = 'donna' AND COALESCE(m.lgender, '') <> 'uomo')
          )
    ),
    sec1_candidates AS (
        SELECT
            cp.*,
            (
                cp.deal_score
                + CASE WHEN cp.matches_shoe THEN 45.0 ELSE 0.0 END
                + CASE WHEN cp.matches_apparel THEN 32.0 ELSE 0.0 END
                + CASE WHEN cp.matches_brand THEN 26.0 ELSE 0.0 END
                + CASE WHEN cp.matches_sport THEN 22.0 ELSE 0.0 END
                + CASE WHEN cp.matches_gender THEN 16.0 ELSE 0.0 END
                + CASE WHEN cp.lcat IN ('running_shoes', 'trail_running', 'gps_watch', 'shoes', 'padel', 'tennis', 'outdoor') THEN 10.0 ELSE 0.0 END
            )::numeric AS rank_score
        FROM clean_pool cp
        WHERE (
            (v_has_size AND (cp.matches_shoe OR cp.matches_apparel))
            OR (NOT v_has_size AND (
                (cardinality(v_norm_cats) > 0 AND cp.matches_sport)
                OR (cardinality(v_brands) > 0 AND cp.matches_brand)
                OR (cardinality(v_norm_cats) = 0 AND cardinality(v_brands) = 0 AND (cp.size_count >= 3 OR cp.lcat IN ('gps_watch', 'eyewear', 'pack', 'hydration', 'racket', 'padel', 'tennis', 'cycling')))
            ))
        )
    ),
    sec1_dedup_prod AS (
        SELECT DISTINCT ON (COALESCE(NULLIF(c.product_id, ''), c.id))
            c.*
        FROM sec1_candidates c
        ORDER BY COALESCE(NULLIF(c.product_id, ''), c.id), c.rank_score DESC, c.current_price ASC
    ),
    sec1_dedup_title AS (
        SELECT DISTINCT ON (c.norm_title_key)
            c.*
        FROM sec1_dedup_prod c
        ORDER BY c.norm_title_key, c.rank_score DESC, c.current_price ASC
    ),
    sec1_caps AS (
        SELECT
            c.*,
            ROW_NUMBER() OVER (PARTITION BY c.store_id ORDER BY c.rank_score DESC, c.current_price ASC) AS st_rn,
            ROW_NUMBER() OVER (PARTITION BY COALESCE(NULLIF(c.lbrand, ''), c.store_id) ORDER BY c.rank_score DESC, c.current_price ASC) AS br_rn
        FROM sec1_dedup_title c
    ),
    sec1_final AS (
        SELECT
            CASE WHEN v_has_size THEN 'for_your_size'::text ELSE 'for_you'::text END AS sec_key,
            c.*,
            ROW_NUMBER() OVER (ORDER BY c.rank_score DESC, c.eff_discount_pct DESC, c.current_price ASC)::integer AS sec_rank
        FROM sec1_caps c
        WHERE c.st_rn <= 2
          AND c.br_rn <= 2
        LIMIT v_limit
    ),
    sec2_candidates AS (
        SELECT
            cp.*,
            (
                LEAST(cp.cross_store_savings, 160.0) * 0.65
                + LEAST(cp.multi_store_count, 8) * 6.0
                + cp.deal_score * 0.30
                + CASE WHEN cp.matches_shoe OR cp.matches_apparel THEN 22.0 ELSE 0.0 END
                + CASE WHEN cp.matches_brand THEN 15.0 ELSE 0.0 END
                + CASE WHEN cp.matches_sport THEN 14.0 ELSE 0.0 END
                + CASE WHEN cp.matches_gender THEN 10.0 ELSE 0.0 END
            )::numeric AS rank_score
        FROM clean_pool cp
        WHERE cp.multi_store_count >= 2
          AND cp.is_best_market_price = true
          AND cp.cross_store_savings >= 12.0
          AND (cp.size_count >= 3 OR cp.lcat IN ('gps_watch', 'eyewear', 'pack', 'hydration', 'racket', 'padel', 'tennis', 'cycling'))
          AND NOT EXISTS (
              SELECT 1 FROM sec1_final s1
              WHERE (s1.product_id IS NOT NULL AND s1.product_id = cp.product_id)
                 OR s1.norm_title_key = cp.norm_title_key
          )
    ),
    sec2_dedup_prod AS (
        SELECT DISTINCT ON (COALESCE(NULLIF(c.product_id, ''), c.id))
            c.*
        FROM sec2_candidates c
        ORDER BY COALESCE(NULLIF(c.product_id, ''), c.id), c.rank_score DESC, c.current_price ASC
    ),
    sec2_dedup_title AS (
        SELECT DISTINCT ON (c.norm_title_key)
            c.*
        FROM sec2_dedup_prod c
        ORDER BY c.norm_title_key, c.rank_score DESC, c.current_price ASC
    ),
    sec2_caps AS (
        SELECT
            c.*,
            ROW_NUMBER() OVER (PARTITION BY c.store_id ORDER BY c.rank_score DESC, c.current_price ASC) AS st_rn,
            ROW_NUMBER() OVER (PARTITION BY COALESCE(NULLIF(c.lbrand, ''), c.store_id) ORDER BY c.rank_score DESC, c.current_price ASC) AS br_rn
        FROM sec2_dedup_title c
    ),
    sec2_final AS (
        SELECT
            'compare_save'::text AS sec_key,
            c.*,
            ROW_NUMBER() OVER (ORDER BY c.rank_score DESC, c.cross_store_savings DESC)::integer AS sec_rank
        FROM sec2_caps c
        WHERE c.st_rn <= 2
          AND c.br_rn <= 2
        LIMIT v_limit
    ),
    sec3_candidates AS (
        SELECT
            cp.*,
            (
                cp.deal_score
                + CASE WHEN cp.is_all_time_low THEN 28.0 ELSE 0.0 END
                + LEAST(cp.price_drop_eur, 80.0) * 0.45
                + CASE WHEN cp.matches_shoe OR cp.matches_apparel THEN 22.0 ELSE 0.0 END
                + CASE WHEN cp.matches_brand THEN 15.0 ELSE 0.0 END
                + CASE WHEN cp.matches_sport THEN 14.0 ELSE 0.0 END
                + CASE WHEN cp.matches_gender THEN 10.0 ELSE 0.0 END
            )::numeric AS rank_score
        FROM clean_pool cp
        WHERE (cp.is_all_time_low = true OR cp.price_drop_eur >= 12.0)
          AND (cp.size_count >= 3 OR cp.lcat IN ('gps_watch', 'eyewear', 'pack', 'hydration', 'racket', 'padel', 'tennis', 'cycling'))
          AND NOT EXISTS (
              SELECT 1 FROM sec1_final s1
              WHERE (s1.product_id IS NOT NULL AND s1.product_id = cp.product_id)
                 OR s1.norm_title_key = cp.norm_title_key
          )
          AND NOT EXISTS (
              SELECT 1 FROM sec2_final s2
              WHERE (s2.product_id IS NOT NULL AND s2.product_id = cp.product_id)
                 OR s2.norm_title_key = cp.norm_title_key
          )
    ),
    sec3_dedup_prod AS (
        SELECT DISTINCT ON (COALESCE(NULLIF(c.product_id, ''), c.id))
            c.*
        FROM sec3_candidates c
        ORDER BY COALESCE(NULLIF(c.product_id, ''), c.id), c.rank_score DESC, c.current_price ASC
    ),
    sec3_dedup_title AS (
        SELECT DISTINCT ON (c.norm_title_key)
            c.*
        FROM sec3_dedup_prod c
        ORDER BY c.norm_title_key, c.rank_score DESC, c.current_price ASC
    ),
    sec3_caps AS (
        SELECT
            c.*,
            ROW_NUMBER() OVER (PARTITION BY c.store_id ORDER BY c.rank_score DESC, c.current_price ASC) AS st_rn,
            ROW_NUMBER() OVER (PARTITION BY COALESCE(NULLIF(c.lbrand, ''), c.store_id) ORDER BY c.rank_score DESC, c.current_price ASC) AS br_rn
        FROM sec3_dedup_title c
    ),
    sec3_final AS (
        SELECT
            'price_drops'::text AS sec_key,
            c.*,
            ROW_NUMBER() OVER (ORDER BY c.rank_score DESC, c.price_drop_eur DESC)::integer AS sec_rank
        FROM sec3_caps c
        WHERE c.st_rn <= 2
          AND c.br_rn <= 2
        LIMIT v_limit
    ),
    unioned AS (
        SELECT s1.sec_key, s1.id, s1.product_id, s1.store_id, s1.store_name, s1.raw_title, s1.product_canonical_name, s1.product_brand, s1.product_category, s1.product_gender,
               s1.eff_discount_pct, s1.size_count, s1.multi_store_count, s1.market_min_price, s1.market_max_price, s1.cross_store_savings,
               s1.is_best_market_price, s1.is_all_time_low, s1.price_drop_eur, s1.has_free_shipping, s1.deal_score, s1.sec_rank
        FROM sec1_final s1
        UNION ALL
        SELECT s2.sec_key, s2.id, s2.product_id, s2.store_id, s2.store_name, s2.raw_title, s2.product_canonical_name, s2.product_brand, s2.product_category, s2.product_gender,
               s2.eff_discount_pct, s2.size_count, s2.multi_store_count, s2.market_min_price, s2.market_max_price, s2.cross_store_savings,
               s2.is_best_market_price, s2.is_all_time_low, s2.price_drop_eur, s2.has_free_shipping, s2.deal_score, s2.sec_rank
        FROM sec2_final s2
        UNION ALL
        SELECT s3.sec_key, s3.id, s3.product_id, s3.store_id, s3.store_name, s3.raw_title, s3.product_canonical_name, s3.product_brand, s3.product_category, s3.product_gender,
               s3.eff_discount_pct, s3.size_count, s3.multi_store_count, s3.market_min_price, s3.market_max_price, s3.cross_store_savings,
               s3.is_best_market_price, s3.is_all_time_low, s3.price_drop_eur, s3.has_free_shipping, s3.deal_score, s3.sec_rank
        FROM sec3_final s3
    )
    SELECT
        u.sec_key AS section_key,
        u.id,
        u.product_id,
        u.store_id,
        u.store_name,
        u.raw_title,
        u.product_canonical_name,
        u.product_brand,
        u.product_category,
        u.product_gender,
        so.current_price,
        so.original_price,
        u.eff_discount_pct AS discount_pct,
        so.product_url,
        so.image_url,
        NULL::jsonb AS gallery_images,
        so.available_sizes,
        u.size_count,
        u.multi_store_count,
        u.market_min_price,
        u.market_max_price,
        u.cross_store_savings,
        u.is_best_market_price,
        u.is_all_time_low,
        u.price_drop_eur,
        u.has_free_shipping,
        so.shipping_cost,
        COALESCE(so.free_shipping_threshold, s.free_shipping_threshold) AS free_shipping_threshold,
        so.courier,
        u.deal_score,
        so.last_checked_at,
        u.sec_rank AS section_rank
    FROM unioned u
    JOIN public.store_offers so ON so.id = u.id
    LEFT JOIN public.stores s ON s.id = u.store_id
    WHERE so.in_stock IS DISTINCT FROM false
      AND so.current_price > 0
    ORDER BY
        CASE u.sec_key
            WHEN 'for_your_size' THEN 1
            WHEN 'for_you' THEN 1
            WHEN 'compare_save' THEN 2
            WHEN 'price_drops' THEN 3
            ELSE 4
        END ASC,
        u.sec_rank ASC;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_home_highlights_v2(text, text, text[], text[], text[], integer, text) TO anon, authenticated;

-- 6. Update get_following_feed_v2 with p_gender
DROP FUNCTION IF EXISTS public.get_following_feed_v2(text[], text, boolean, text, text, text[], text[], integer, integer);

CREATE OR REPLACE FUNCTION public.get_following_feed_v2(
  p_store_ids text[],
  p_mode text DEFAULT 'all'::text,
  p_only_my_size boolean DEFAULT false,
  p_shoe_size text DEFAULT NULL::text,
  p_apparel_size text DEFAULT NULL::text,
  p_sports text[] DEFAULT NULL::text[],
  p_brands text[] DEFAULT NULL::text[],
  p_per_store integer DEFAULT 12,
  p_highlights_limit integer DEFAULT 12,
  p_gender text DEFAULT NULL::text
)
 RETURNS TABLE(row_kind text, id text, product_id text, store_id text, store_name text, raw_title text, product_canonical_name text, product_brand text, product_category text, product_gender text, current_price numeric, original_price numeric, discount_pct numeric, product_url text, image_url text, gallery_images jsonb, available_sizes jsonb, size_count integer, multi_store_count integer, market_min_price numeric, market_max_price numeric, cross_store_savings numeric, is_best_market_price boolean, is_all_time_low boolean, price_drop_eur numeric, has_free_shipping boolean, shipping_cost numeric, free_shipping_threshold numeric, courier text, deal_score numeric, last_checked_at timestamp with time zone, product_created_at timestamp with time zone, is_new_arrival boolean, store_rating numeric, store_review_count integer, store_formatted_review_count text, store_card_theme text, store_accent_color text, store_logo_url text, store_total_offers integer, store_avg_discount numeric, store_max_discount numeric, store_discounted_count integer, store_atl_count integer, store_new_7d_count integer, store_matching_count integer, item_rank integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
    v_store_ids text[] := ARRAY(
        SELECT DISTINCT lower(trim(s))
        FROM unnest(COALESCE(p_store_ids, ARRAY[]::text[])) s
        WHERE trim(s) <> ''
    );
    v_mode text := lower(trim(COALESCE(p_mode, 'all')));
    v_only_size boolean := COALESCE(p_only_my_size, false);
    v_shoe text := trim(COALESCE(p_shoe_size, ''));
    v_apparel text := trim(COALESCE(p_apparel_size, ''));
    v_gender text := CASE lower(trim(COALESCE(p_gender, '')))
        WHEN 'uomo' THEN 'uomo'
        WHEN 'donna' THEN 'donna'
        ELSE ''
    END;
    v_has_size boolean := (v_shoe <> '' OR v_apparel <> '');
    v_per_store integer := GREATEST(4, LEAST(COALESCE(p_per_store, 12), 16));
    v_hl_limit integer := GREATEST(4, LEAST(COALESCE(p_highlights_limit, 12), 18));
    v_store_count integer;
    v_hl_store_cap integer;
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
BEGIN
    v_store_count := COALESCE(cardinality(v_store_ids), 0);
    IF v_store_count = 0 THEN
        RETURN;
    END IF;

    IF v_mode NOT IN ('all', 'drops', 'new', 'deals') THEN
        v_mode := 'all';
    END IF;

    v_hl_store_cap := CASE
        WHEN v_store_count <= 1 THEN v_hl_limit
        WHEN v_store_count = 2 THEN 6
        WHEN v_store_count <= 4 THEN 4
        ELSE 3
    END;

    RETURN QUERY
    WITH requested_stores AS (
        SELECT s_id, ord::integer AS store_ord
        FROM unnest(v_store_ids) WITH ORDINALITY AS u(s_id, ord)
    ),
    pool_scoped AS MATERIALIZED (
        SELECT
            fp.*,
            (
                v_shoe <> ''
                AND fp.lcat IN ('shoes', 'running_shoes', 'trail_running', 'football_boots', 'basketball_shoes', 'outdoor')
                AND public.deals_matches_size(fp.available_sizes, v_shoe)
            ) AS matches_shoe,
            (
                v_apparel <> ''
                AND fp.lcat IN ('top', 'pants', 'jacket', 'apparel', 'swim', 'fitness')
                AND public.deals_matches_size(fp.available_sizes, v_apparel)
            ) AS matches_apparel,
            (
                cardinality(v_brands) > 0
                AND fp.lbrand = ANY(v_brands)
            ) AS matches_brand,
            (
                cardinality(v_norm_cats) > 0
                AND EXISTS (
                    SELECT 1
                    FROM unnest(v_norm_cats) nc
                    WHERE public.deals_matches_category(nc, fp.lcat, fp.lbrand, fp.lgender, fp.lt, fp.current_price)
                )
            ) AS matches_sport,
            (v_gender <> '' AND fp.lgender = v_gender) AS matches_gender
        FROM public.mv_following_pool_v2 fp
        JOIN requested_stores rs ON rs.s_id = fp.store_id
        WHERE (
            v_gender = ''
            OR (v_gender = 'uomo' AND COALESCE(fp.lgender, '') <> 'donna')
            OR (v_gender = 'donna' AND COALESCE(fp.lgender, '') <> 'uomo')
        )
    ),
    filtered AS MATERIALIZED (
        SELECT
            ps.*,
            (
                ps.quality_score
                - GREATEST(ps.brand_rn - 3, 0) * 3.0
                + CASE WHEN ps.matches_shoe THEN 42.0 ELSE 0.0 END
                + CASE WHEN ps.matches_apparel THEN 30.0 ELSE 0.0 END
                + CASE WHEN ps.matches_brand THEN 26.0 ELSE 0.0 END
                + CASE WHEN ps.matches_sport THEN 20.0 ELSE 0.0 END
                + CASE WHEN ps.matches_gender THEN 14.0 ELSE 0.0 END
                + CASE WHEN ps.is_all_time_low THEN 24.0 ELSE 0.0 END
                + CASE WHEN ps.is_best_market_price THEN 16.0 ELSE 0.0 END
                + LEAST(ps.price_drop_eur, 80.0) * 0.40
                + CASE WHEN ps.multi_store_count >= 2 THEN 10.0 ELSE 0.0 END
                + CASE WHEN ps.is_new_arrival THEN 6.0 ELSE 0.0 END
                + CASE
                    WHEN v_mode = 'drops' THEN
                        (CASE WHEN ps.is_all_time_low THEN 55.0 ELSE 0.0 END)
                        + LEAST(ps.price_drop_eur, 100.0) * 0.70
                        + (CASE WHEN ps.is_best_market_price AND ps.cross_store_savings >= 10.0 THEN 35.0 ELSE 0.0 END)
                        + LEAST(ps.eff_disc, 60.0) * 0.35
                    WHEN v_mode = 'deals' THEN
                        LEAST(ps.eff_disc, 65.0) * 0.90
                    WHEN v_mode = 'new' THEN
                        CASE
                            WHEN ps.product_created_at >= (now() - interval '2 days') THEN 75.0
                            WHEN ps.product_created_at >= (now() - interval '4 days') THEN 55.0
                            WHEN ps.product_created_at >= (now() - interval '7 days') THEN 35.0
                            WHEN ps.product_created_at >= (now() - interval '14 days') THEN 15.0
                            ELSE 0.0
                        END
                    ELSE 0.0
                  END
            )::numeric AS final_score
        FROM pool_scoped ps
        WHERE (NOT v_only_size OR NOT v_has_size OR ps.matches_shoe OR ps.matches_apparel)
          AND (
              v_mode = 'all'
              OR (v_mode = 'drops' AND (ps.is_all_time_low OR ps.price_drop_eur >= 5.0 OR (ps.is_best_market_price AND ps.cross_store_savings >= 8.0) OR ps.eff_disc >= 15.0))
              OR (v_mode = 'deals' AND ps.eff_disc >= 10.0)
              OR (v_mode = 'new' AND ps.product_created_at IS NOT NULL)
          )
    ),
    matching_agg AS (
        SELECT
            f.store_id,
            COUNT(*)::integer AS matching_cnt
        FROM filtered f
        GROUP BY f.store_id
    ),
    store_summary AS (
        SELECT
            rs.s_id AS store_id,
            rs.store_ord,
            COALESCE(ss.store_name, initcap(replace(rs.s_id, '_', ' '))) AS store_name,
            ss.store_rating,
            ss.store_review_count,
            ss.store_formatted_review_count,
            ss.store_card_theme,
            ss.store_accent_color,
            ss.store_logo_url,
            ss.store_free_shipping_threshold,
            COALESCE(ss.store_total_offers, 0) AS store_total_offers,
            COALESCE(ss.store_avg_discount, 0.0) AS store_avg_discount,
            COALESCE(ss.store_max_discount, 0.0) AS store_max_discount,
            COALESCE(ss.store_discounted_count, 0) AS store_discounted_count,
            COALESCE(ss.store_atl_count, 0) AS store_atl_count,
            COALESCE(ss.store_new_7d_count, 0) AS store_new_7d_count,
            COALESCE(ma.matching_cnt, 0) AS store_matching_count
        FROM requested_stores rs
        LEFT JOIN public.mv_following_store_stats_v2 ss ON ss.store_id = rs.s_id
        LEFT JOIN matching_agg ma ON ma.store_id = rs.s_id
    ),
    store_dedup_prod AS (
        SELECT DISTINCT ON (f.store_id, COALESCE(NULLIF(f.product_id, ''), f.id))
            f.*
        FROM filtered f
        ORDER BY
            f.store_id,
            COALESCE(NULLIF(f.product_id, ''), f.id),
            CASE WHEN v_mode = 'new' THEN date_trunc('day', f.product_created_at) END DESC NULLS LAST,
            f.final_score DESC,
            f.size_count DESC,
            f.current_price ASC
    ),
    store_dedup_title AS (
        SELECT DISTINCT ON (sdp.store_id, sdp.norm_title_key)
            sdp.*
        FROM store_dedup_prod sdp
        ORDER BY
            sdp.store_id,
            sdp.norm_title_key,
            CASE WHEN v_mode = 'new' THEN date_trunc('day', sdp.product_created_at) END DESC NULLS LAST,
            sdp.final_score DESC,
            sdp.size_count DESC,
            sdp.current_price ASC
    ),
    store_ranked AS (
        SELECT
            sdt.*,
            ROW_NUMBER() OVER (
                PARTITION BY sdt.store_id
                ORDER BY
                    CASE WHEN v_mode = 'new' THEN date_trunc('day', sdt.product_created_at) END DESC NULLS LAST,
                    sdt.final_score DESC,
                    sdt.eff_disc DESC,
                    sdt.size_count DESC,
                    sdt.current_price ASC
            )::integer AS rn
        FROM store_dedup_title sdt
    ),
    store_top AS (
        SELECT * FROM store_ranked WHERE rn <= v_per_store
    ),
    hl_candidates AS (
        SELECT
            f.*,
            (
                f.final_score
                + CASE WHEN v_mode = 'all' AND f.is_all_time_low THEN 30.0 ELSE 0.0 END
                + CASE WHEN v_mode = 'all' AND f.price_drop_eur >= 8.0 THEN 18.0 ELSE 0.0 END
                + CASE WHEN v_mode = 'all' AND f.is_best_market_price AND f.cross_store_savings >= 10.0 THEN 16.0 ELSE 0.0 END
            )::numeric AS hl_score
        FROM filtered f
        WHERE (
            v_mode <> 'all'
            OR f.is_all_time_low
            OR f.price_drop_eur >= 5.0
            OR f.is_best_market_price
            OR f.eff_disc >= 15.0
            OR f.is_new_arrival
            OR f.matches_shoe
            OR f.matches_apparel
        )
    ),
    hl_dedup_prod AS (
        SELECT DISTINCT ON (COALESCE(NULLIF(h.product_id, ''), h.id))
            h.*
        FROM hl_candidates h
        ORDER BY
            COALESCE(NULLIF(h.product_id, ''), h.id),
            CASE WHEN v_mode = 'new' THEN date_trunc('day', h.product_created_at) END DESC NULLS LAST,
            h.hl_score DESC,
            h.current_price ASC
    ),
    hl_dedup_title AS (
        SELECT DISTINCT ON (hp.norm_title_key)
            hp.*
        FROM hl_dedup_prod hp
        ORDER BY
            hp.norm_title_key,
            CASE WHEN v_mode = 'new' THEN date_trunc('day', hp.product_created_at) END DESC NULLS LAST,
            hp.hl_score DESC,
            hp.current_price ASC
    ),
    hl_capped AS (
        SELECT
            ht.*,
            ROW_NUMBER() OVER (
                PARTITION BY ht.store_id
                ORDER BY
                    CASE WHEN v_mode = 'new' THEN date_trunc('day', ht.product_created_at) END DESC NULLS LAST,
                    ht.hl_score DESC,
                    ht.current_price ASC
            ) AS st_rn,
            ROW_NUMBER() OVER (
                PARTITION BY COALESCE(NULLIF(ht.lbrand, ''), ht.store_id)
                ORDER BY
                    CASE WHEN v_mode = 'new' THEN date_trunc('day', ht.product_created_at) END DESC NULLS LAST,
                    ht.hl_score DESC,
                    ht.current_price ASC
            ) AS br_rn
        FROM hl_dedup_title ht
    ),
    hl_final AS (
        SELECT
            hc.*,
            ROW_NUMBER() OVER (
                ORDER BY
                    CASE WHEN v_mode = 'new' THEN date_trunc('day', hc.product_created_at) END DESC NULLS LAST,
                    hc.hl_score DESC,
                    hc.eff_disc DESC,
                    hc.current_price ASC
            )::integer AS hl_rn
        FROM hl_capped hc
        WHERE hc.st_rn <= v_hl_store_cap
          AND (v_store_count <= 1 OR hc.br_rn <= 3)
        LIMIT v_hl_limit
    ),
    meta_rows AS (
        SELECT
            'store_meta'::text AS row_kind,
            ('meta:' || ss.store_id)::text AS id,
            NULL::text AS product_id,
            ss.store_id,
            ss.store_name,
            ''::text AS raw_title,
            NULL::text AS product_canonical_name,
            NULL::text AS product_brand,
            NULL::text AS product_category,
            NULL::text AS product_gender,
            0::numeric AS current_price,
            NULL::numeric AS original_price,
            NULL::numeric AS discount_pct,
            ''::text AS product_url,
            NULL::text AS image_url,
            NULL::jsonb AS gallery_images,
            NULL::jsonb AS available_sizes,
            0::integer AS size_count,
            1::integer AS multi_store_count,
            NULL::numeric AS market_min_price,
            NULL::numeric AS market_max_price,
            0::numeric AS cross_store_savings,
            false AS is_best_market_price,
            false AS is_all_time_low,
            0::numeric AS price_drop_eur,
            false AS has_free_shipping,
            NULL::numeric AS shipping_cost,
            ss.store_free_shipping_threshold AS free_shipping_threshold,
            NULL::text AS courier,
            0::numeric AS deal_score,
            NULL::timestamptz AS last_checked_at,
            NULL::timestamptz AS product_created_at,
            false AS is_new_arrival,
            ss.store_rating,
            ss.store_review_count,
            ss.store_formatted_review_count,
            ss.store_card_theme,
            ss.store_accent_color,
            ss.store_logo_url,
            ss.store_total_offers,
            ss.store_avg_discount,
            ss.store_max_discount,
            ss.store_discounted_count,
            ss.store_atl_count,
            ss.store_new_7d_count,
            ss.store_matching_count,
            ss.store_ord AS item_rank
        FROM store_summary ss
    ),
    highlight_rows AS (
        SELECT
            'highlight'::text AS row_kind,
            hf.id,
            hf.product_id,
            hf.store_id,
            ss.store_name,
            so.raw_title,
            hf.product_canonical_name,
            hf.product_brand,
            hf.product_category,
            hf.product_gender,
            so.current_price,
            so.original_price,
            CASE
                WHEN so.original_price IS NOT NULL AND so.original_price > so.current_price THEN
                    ROUND(GREATEST(COALESCE(so.discount_pct, 0), ((so.original_price - so.current_price) / so.original_price) * 100.0), 1)
                ELSE ROUND(COALESCE(so.discount_pct, 0), 1)
            END AS discount_pct,
            so.product_url,
            so.image_url,
            NULL::jsonb AS gallery_images,
            so.available_sizes,
            CASE
                WHEN so.available_sizes IS NOT NULL AND jsonb_typeof(so.available_sizes) = 'array'
                THEN jsonb_array_length(so.available_sizes)
                ELSE 0
            END AS size_count,
            hf.multi_store_count,
            LEAST(hf.market_min_price, so.current_price) AS market_min_price,
            GREATEST(hf.market_max_price, so.current_price) AS market_max_price,
            hf.cross_store_savings,
            hf.is_best_market_price,
            hf.is_all_time_low,
            hf.price_drop_eur,
            (
                (so.shipping_cost IS NOT NULL AND so.shipping_cost = 0)
                OR (
                    COALESCE(so.free_shipping_threshold, ss.store_free_shipping_threshold) IS NOT NULL
                    AND so.current_price >= COALESCE(so.free_shipping_threshold, ss.store_free_shipping_threshold)
                )
            ) AS has_free_shipping,
            so.shipping_cost,
            COALESCE(so.free_shipping_threshold, ss.store_free_shipping_threshold) AS free_shipping_threshold,
            COALESCE(so.courier, hf.eff_courier) AS courier,
            hf.hl_score AS deal_score,
            so.last_checked_at,
            hf.product_created_at,
            hf.is_new_arrival,
            ss.store_rating,
            ss.store_review_count,
            ss.store_formatted_review_count,
            ss.store_card_theme,
            ss.store_accent_color,
            ss.store_logo_url,
            ss.store_total_offers,
            ss.store_avg_discount,
            ss.store_max_discount,
            ss.store_discounted_count,
            ss.store_atl_count,
            ss.store_new_7d_count,
            ss.store_matching_count,
            hf.hl_rn AS item_rank
        FROM hl_final hf
        JOIN public.store_offers so ON so.id = hf.id
        JOIN store_summary ss ON ss.store_id = hf.store_id
        WHERE so.in_stock IS DISTINCT FROM false
          AND so.current_price > 0
          AND so.image_url IS NOT NULL
          AND so.image_url <> ''
    ),
    store_item_rows AS (
        SELECT
            'store_item'::text AS row_kind,
            st.id,
            st.product_id,
            st.store_id,
            ss.store_name,
            so.raw_title,
            st.product_canonical_name,
            st.product_brand,
            st.product_category,
            st.product_gender,
            so.current_price,
            so.original_price,
            CASE
                WHEN so.original_price IS NOT NULL AND so.original_price > so.current_price THEN
                    ROUND(GREATEST(COALESCE(so.discount_pct, 0), ((so.original_price - so.current_price) / so.original_price) * 100.0), 1)
                ELSE ROUND(COALESCE(so.discount_pct, 0), 1)
            END AS discount_pct,
            so.product_url,
            so.image_url,
            NULL::jsonb AS gallery_images,
            so.available_sizes,
            CASE
                WHEN so.available_sizes IS NOT NULL AND jsonb_typeof(so.available_sizes) = 'array'
                THEN jsonb_array_length(so.available_sizes)
                ELSE 0
            END AS size_count,
            st.multi_store_count,
            LEAST(st.market_min_price, so.current_price) AS market_min_price,
            GREATEST(st.market_max_price, so.current_price) AS market_max_price,
            st.cross_store_savings,
            st.is_best_market_price,
            st.is_all_time_low,
            st.price_drop_eur,
            (
                (so.shipping_cost IS NOT NULL AND so.shipping_cost = 0)
                OR (
                    COALESCE(so.free_shipping_threshold, ss.store_free_shipping_threshold) IS NOT NULL
                    AND so.current_price >= COALESCE(so.free_shipping_threshold, ss.store_free_shipping_threshold)
                )
            ) AS has_free_shipping,
            so.shipping_cost,
            COALESCE(so.free_shipping_threshold, ss.store_free_shipping_threshold) AS free_shipping_threshold,
            COALESCE(so.courier, st.eff_courier) AS courier,
            st.final_score AS deal_score,
            so.last_checked_at,
            st.product_created_at,
            st.is_new_arrival,
            ss.store_rating,
            ss.store_review_count,
            ss.store_formatted_review_count,
            ss.store_card_theme,
            ss.store_accent_color,
            ss.store_logo_url,
            ss.store_total_offers,
            ss.store_avg_discount,
            ss.store_max_discount,
            ss.store_discounted_count,
            ss.store_atl_count,
            ss.store_new_7d_count,
            ss.store_matching_count,
            st.rn AS item_rank
        FROM store_top st
        JOIN public.store_offers so ON so.id = st.id
        JOIN store_summary ss ON ss.store_id = st.store_id
        WHERE so.in_stock IS DISTINCT FROM false
          AND so.current_price > 0
          AND so.image_url IS NOT NULL
          AND so.image_url <> ''
    ),
    combined AS (
        SELECT * FROM meta_rows
        UNION ALL
        SELECT * FROM highlight_rows
        UNION ALL
        SELECT * FROM store_item_rows
    )
    SELECT *
    FROM combined
    ORDER BY
        CASE row_kind
            WHEN 'store_meta' THEN 1
            WHEN 'highlight' THEN 2
            ELSE 3
        END ASC,
        store_id ASC,
        item_rank ASC;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_following_feed_v2(text[], text, boolean, text, text, text[], text[], integer, integer, text) TO anon, authenticated;

COMMIT;
