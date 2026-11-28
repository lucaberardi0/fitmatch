-- ============================================================================
-- FitMatch: Optimize Deals RPCs, Semantic HNSW, Browse Category Index
-- ============================================================================

-- 1. Restore UNIQUE index required by REFRESH MATERIALIZED VIEW CONCURRENTLY (cron job #8)
CREATE UNIQUE INDEX IF NOT EXISTS idx_mv_deals_catalog_v2_id
  ON public.mv_deals_catalog_v2 (id);

-- 2. Optimize search_products_catalog_v4: enable idx_products_category index scans
--    by avoiding LOWER(p.category) wrapper (100% of products.category values are lowercase)
CREATE OR REPLACE FUNCTION public.search_products_catalog_v4(
  search_terms text[] DEFAULT NULL::text[],
  brand_filter text DEFAULT NULL::text,
  allowed_categories text[] DEFAULT NULL::text[],
  blocked_categories text[] DEFAULT NULL::text[],
  gender_filter text DEFAULT NULL::text,
  max_price_filter numeric DEFAULT NULL::numeric,
  min_price_filter numeric DEFAULT NULL::numeric,
  store_filter text DEFAULT NULL::text,
  result_limit integer DEFAULT 100,
  size_candidates text[] DEFAULT NULL::text[],
  free_shipping_only boolean DEFAULT false,
  on_sale_only boolean DEFAULT false,
  min_discount_filter numeric DEFAULT NULL::numeric,
  color_tokens text[] DEFAULT NULL::text[],
  require_color boolean DEFAULT false,
  excluded_brands text[] DEFAULT NULL::text[],
  excluded_stores text[] DEFAULT NULL::text[],
  sort_mode text DEFAULT NULL::text,
  exclude_product_ids text[] DEFAULT NULL::text[]
)
RETURNS TABLE(
  id text,
  canonical_name text,
  brand text,
  category text,
  gender text,
  image_url text,
  gallery_images jsonb,
  lexical_score double precision,
  offers jsonb
)
LANGUAGE plpgsql
AS $function$
#variable_conflict use_column
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(result_limit, 100), 1), 240);
  v_branch_limit integer := LEAST(GREATEST(v_limit * 2, 120), 260);
  v_combined_cap integer;
  v_brand text := NULLIF(TRIM(COALESCE(brand_filter, '')), '');
  v_brand_low text := LOWER(COALESCE(v_brand, ''));
  v_gender text := NULLIF(LOWER(TRIM(COALESCE(gender_filter, ''))), '');
  v_store text := NULLIF(LOWER(TRIM(COALESCE(store_filter, ''))), '');
  v_sort text := NULLIF(LOWER(TRIM(COALESCE(sort_mode, ''))), '');
  v_term text;
  v_exb text;
  v_term_idx integer := 0;
  v_tokens text[];
  v_tok text;
  v_non_brand_cnt integer;
  v_trgm_tok_cnt integer;
  v_use_brand_or boolean;
  v_spec_bonus double precision;
  v_name_conds text[];
  v_union_parts text[] := ARRAY[]::text[];
  v_trgm_parts text[] := ARRAY[]::text[];
  v_trgm_digit_conds text[];
  v_mult double precision;
  v_sql text;
  v_base_where text;
  v_base_where_no_brand text;
  v_offer_where text;
  v_color_cond text := NULL;
  v_color_re text := NULL;
  v_clean_ctoks text[];
  v_browse_order text;
  v_final_order text;
BEGIN
  v_combined_cap := CASE WHEN v_sort IS NULL THEN LEAST(v_limit + 25, 220) ELSE LEAST(v_limit * 3, 360) END;

  v_base_where_no_brand := 'p.category IS DISTINCT FROM ''non_sport''';
  IF exclude_product_ids IS NOT NULL AND array_length(exclude_product_ids, 1) > 0 THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND p.id <> ALL($8)';
  END IF;
  IF excluded_brands IS NOT NULL AND array_length(excluded_brands, 1) > 0 THEN
    FOREACH v_exb IN ARRAY excluded_brands LOOP
      v_exb := NULLIF(TRIM(COALESCE(v_exb, '')), '');
      CONTINUE WHEN v_exb IS NULL;
      v_base_where_no_brand := v_base_where_no_brand || format(' AND NOT (LOWER(COALESCE(p.brand, '''')) = %L OR p.canonical_name ILIKE %L)', LOWER(v_exb), '%' || v_exb || '%');
    END LOOP;
  END IF;
  IF allowed_categories IS NOT NULL AND array_length(allowed_categories, 1) > 0 THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND p.category = ANY($1)';
  END IF;
  IF blocked_categories IS NOT NULL AND array_length(blocked_categories, 1) > 0 THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND COALESCE(p.category, '''') <> ALL($2)';
  END IF;
  IF v_gender = 'donna' THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND (p.gender IS NULL OR LOWER(p.gender) LIKE ''%donna%'' OR LOWER(p.gender) = ''unisex'')';
  ELSIF v_gender = 'uomo' THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND (p.gender IS NULL OR LOWER(p.gender) LIKE ''%uomo%'' OR LOWER(p.gender) = ''unisex'')';
  END IF;

  v_base_where := v_base_where_no_brand;
  IF v_brand IS NOT NULL THEN
    v_base_where := v_base_where || format(' AND (LOWER(p.brand) = %L OR (p.brand IS NULL AND p.canonical_name ILIKE %L))', v_brand_low, '%' || v_brand || '%');
  END IF;

  v_offer_where := 'o.current_price > 0 AND o.in_stock IS DISTINCT FROM FALSE';
  IF max_price_filter IS NOT NULL THEN
    v_offer_where := v_offer_where || ' AND o.current_price <= $3';
  END IF;
  IF min_price_filter IS NOT NULL THEN
    v_offer_where := v_offer_where || ' AND o.current_price >= $4';
  END IF;
  IF v_store IS NOT NULL THEN
    v_offer_where := v_offer_where || format(' AND (LOWER(o.store_id) = %L OR LOWER(o.store_name) LIKE %L)', v_store, '%' || v_store || '%');
  END IF;
  IF excluded_stores IS NOT NULL AND array_length(excluded_stores, 1) > 0 THEN
    v_offer_where := v_offer_where || ' AND LOWER(o.store_id) <> ALL($7)';
  END IF;
  IF size_candidates IS NOT NULL AND array_length(size_candidates, 1) > 0 THEN
    v_offer_where := v_offer_where || ' AND o.available_sizes ?| $5';
  END IF;
  IF COALESCE(free_shipping_only, FALSE) THEN
    v_offer_where := v_offer_where || ' AND o.shipping_cost = 0';
  END IF;
  IF min_discount_filter IS NOT NULL AND min_discount_filter > 0 THEN
    v_offer_where := v_offer_where || ' AND (COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= $6)';
  ELSIF COALESCE(on_sale_only, FALSE) THEN
    v_offer_where := v_offer_where || ' AND (COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))';
  END IF;

  IF color_tokens IS NOT NULL AND array_length(color_tokens, 1) > 0 AND COALESCE(require_color, FALSE) THEN
    SELECT ARRAY(
      SELECT regexp_replace(LOWER(TRIM(ct)), '[^a-z0-9àèéìòù]+', '', 'g')
      FROM unnest(color_tokens) AS ct
      WHERE length(TRIM(COALESCE(ct, ''))) >= 2
    ) INTO v_clean_ctoks;
    IF v_clean_ctoks IS NOT NULL AND array_length(v_clean_ctoks, 1) > 0 THEN
      v_color_re := '\m(' || array_to_string(v_clean_ctoks, '|') || ')\M';
      v_color_cond := format('(o.raw_title ~* %L OR p.canonical_name ~* %L)', v_color_re, v_color_re);
    END IF;
  END IF;

  IF v_sort = 'price_asc' THEN
    v_browse_order := 'MIN(o.current_price) ASC, COUNT(*) DESC';
    v_final_order := 'e.min_price ASC NULLS LAST, e.lex_score DESC';
  ELSIF v_sort = 'price_desc' THEN
    v_browse_order := 'MIN(o.current_price) DESC, COUNT(*) DESC';
    v_final_order := 'e.min_price DESC NULLS LAST, e.lex_score DESC';
  ELSIF v_sort = 'discount_desc' THEN
    v_browse_order := 'MAX(COALESCE(o.discount_pct, 0)) DESC, MIN(o.current_price) ASC';
    v_final_order := 'e.max_disc DESC NULLS LAST, e.min_price ASC NULLS LAST';
  ELSE
    v_browse_order := 'COUNT(*) DESC, MAX(COALESCE(o.discount_pct, 0)) DESC, MIN(o.current_price) ASC';
    v_final_order := 'e.lex_score DESC, jsonb_array_length(e.offers_json) DESC';
  END IF;

  IF search_terms IS NOT NULL AND array_length(search_terms, 1) > 0 THEN
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN v_term = '';
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 8;

      v_tokens := ARRAY(
        SELECT tok
        FROM unnest(regexp_split_to_array(LOWER(v_term), '[^a-z0-9àèéìòù]+')) AS tok
        WHERE length(tok) >= 2 OR tok ~ '^[0-9]$'
        LIMIT 6
      );
      CONTINUE WHEN v_tokens IS NULL OR array_length(v_tokens, 1) IS NULL;

      v_trgm_tok_cnt := 0;
      FOREACH v_tok IN ARRAY v_tokens LOOP
        IF NOT (v_tok ~ '^[0-9]+$') AND length(v_tok) >= 3 THEN
          v_trgm_tok_cnt := v_trgm_tok_cnt + 1;
        END IF;
      END LOOP;

      IF v_trgm_tok_cnt = 0 AND v_brand IS NULL AND array_length(search_terms, 1) > 1 THEN
        CONTINUE;
      END IF;

      v_mult := CASE WHEN v_term_idx = 1 THEN 1.08 WHEN v_term_idx <= 3 THEN 1.04 ELSE 1.0 END;
      v_name_conds := ARRAY[]::text[];
      v_non_brand_cnt := 0;
      v_use_brand_or := (v_brand IS NULL AND array_length(v_tokens, 1) = 1);

      FOREACH v_tok IN ARRAY v_tokens LOOP
        IF v_tok ~ '^[0-9]+$' THEN
          v_non_brand_cnt := v_non_brand_cnt + 1;
          v_name_conds := array_append(v_name_conds, format('(p.canonical_name ~* %L)', '\m' || v_tok || '\M'));
        ELSIF v_brand IS NOT NULL AND position(v_tok IN v_brand_low) > 0 THEN
          NULL;
        ELSE
          v_non_brand_cnt := v_non_brand_cnt + 1;
          IF v_use_brand_or THEN
            v_name_conds := array_append(v_name_conds, format('(p.canonical_name ILIKE %L OR p.brand ILIKE %L)', '%' || v_tok || '%', '%' || v_tok || '%'));
          ELSE
            v_name_conds := array_append(v_name_conds, format('(p.canonical_name ILIKE %L)', '%' || v_tok || '%'));
          END IF;
        END IF;
      END LOOP;

      v_spec_bonus := LEAST(v_non_brand_cnt, 4) * 30.0;

      IF array_length(v_name_conds, 1) IS NULL THEN
        v_name_conds := ARRAY['TRUE'];
      END IF;

      v_union_parts := array_append(
        v_union_parts,
        format(
          '(SELECT p.id AS pid, (%s * (CASE WHEN LOWER(p.canonical_name) = %L THEN 90.0 WHEN p.canonical_name ILIKE %L THEN 65.0 ELSE 45.0 END + %s + similarity(LOWER(p.canonical_name), %L) * 25.0))::double precision AS lex_score FROM public.products p WHERE %s AND %s AND EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = p.id AND %s%s) ORDER BY lex_score DESC LIMIT %s)',
          v_mult,
          LOWER(v_term),
          '%' || v_term || '%',
          v_spec_bonus,
          LOWER(v_term),
          v_base_where,
          array_to_string(v_name_conds, ' AND '),
          v_offer_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_branch_limit
        )
      );
    END LOOP;
  END IF;

  IF array_length(v_union_parts, 1) IS NULL THEN
    IF v_brand IS NOT NULL THEN
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(*) * 4.0, 24.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.35)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s AND LOWER(p.brand) = %L%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          v_brand_low,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 20, 200)
        ),
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(*) * 4.0, 24.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.35)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s AND p.brand IS NULL AND p.canonical_name ILIKE %L%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          '%' || v_brand || '%',
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit, 60)
        )
      ];
    ELSE
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(*) * 4.0, 24.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.35)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 20, 200)
        )
      ];
    END IF;
  END IF;

  v_sql := format(
    $q$
    WITH combined AS (
      SELECT pid, MAX(lex_score) AS lex_score
      FROM (%s) u
      GROUP BY pid
      ORDER BY MAX(lex_score) DESC
      LIMIT %s
    ),
    enriched AS (
      SELECT
        p.id,
        p.canonical_name,
        p.brand,
        p.category,
        p.gender,
        p.image_url,
        p.gallery_images,
        c.lex_score,
        agg.min_price,
        agg.max_disc,
        agg.offers_json
      FROM combined c
      JOIN public.products p ON p.id = c.pid
      LEFT JOIN LATERAL (
        SELECT
          MIN(o.current_price) AS min_price,
          MAX(COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END)) AS max_disc,
          jsonb_agg(
            jsonb_build_object(
              'id', o.id,
              'product_id', o.product_id,
              'store_id', o.store_id,
              'store_name', o.store_name,
              'raw_title', o.raw_title,
              'current_price', o.current_price,
              'original_price', o.original_price,
              'discount_pct', o.discount_pct,
              'product_url', o.product_url,
              'image_url', o.image_url,
              'gallery_images', o.gallery_images,
              'available_sizes', o.available_sizes,
              'shipping_cost', o.shipping_cost,
              'free_shipping_threshold', o.free_shipping_threshold,
              'courier', o.courier,
              'last_checked_at', o.last_checked_at
            )
            ORDER BY o.current_price ASC
          ) AS offers_json
        FROM public.store_offers o
        WHERE o.product_id = p.id AND %s%s
      ) agg ON TRUE
    )
    SELECT
      e.id,
      e.canonical_name,
      e.brand,
      e.category,
      e.gender,
      e.image_url,
      e.gallery_images,
      e.lex_score AS lexical_score,
      e.offers_json AS offers
    FROM enriched e
    WHERE e.offers_json IS NOT NULL AND jsonb_array_length(e.offers_json) > 0
    ORDER BY %s
    LIMIT %s
    $q$,
    array_to_string(v_union_parts, ' UNION ALL '),
    v_combined_cap,
    v_offer_where,
    CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
    v_final_order,
    v_limit
  );

  RETURN QUERY EXECUTE v_sql
    USING allowed_categories, blocked_categories, max_price_filter, min_price_filter, size_candidates, min_discount_filter, excluded_stores, exclude_product_ids;

  -- Zero-overhead pg_trgm typo-tolerant fallback (fires ONLY when exact ILIKE pass returns 0 rows)
  IF NOT FOUND AND search_terms IS NOT NULL AND array_length(search_terms, 1) > 0 THEN
    PERFORM set_config('pg_trgm.similarity_threshold', '0.32', true);
    v_term_idx := 0;
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN length(v_term) < 4;
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 4;

      v_tokens := ARRAY(
        SELECT tok
        FROM unnest(regexp_split_to_array(LOWER(v_term), '[^a-z0-9àèéìòù]+')) AS tok
        WHERE tok ~ '^[0-9]+$'
      );
      v_trgm_digit_conds := ARRAY[]::text[];
      IF v_tokens IS NOT NULL AND array_length(v_tokens, 1) > 0 THEN
        FOREACH v_tok IN ARRAY v_tokens LOOP
          v_trgm_digit_conds := array_append(v_trgm_digit_conds, format('(p.canonical_name ~* %L)', '\m' || v_tok || '\M'));
        END LOOP;
      END IF;

      v_trgm_parts := array_append(
        v_trgm_parts,
        format(
          '(SELECT p.id AS pid, (35.0 + similarity(LOWER(p.canonical_name), %L) * 85.0)::double precision AS lex_score FROM public.products p WHERE %s AND p.canonical_name %% %L%s AND EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = p.id AND %s%s) ORDER BY lex_score DESC LIMIT %s)',
          LOWER(v_term),
          v_base_where,
          v_term,
          CASE WHEN array_length(v_trgm_digit_conds, 1) > 0 THEN ' AND ' || array_to_string(v_trgm_digit_conds, ' AND ') ELSE '' END,
          v_offer_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          LEAST(v_limit * 2, 120)
        )
      );
    END LOOP;

    IF array_length(v_trgm_parts, 1) > 0 THEN
      v_sql := format(
        $q$
        WITH combined AS (
          SELECT pid, MAX(lex_score) AS lex_score
          FROM (%s) u
          GROUP BY pid
          ORDER BY MAX(lex_score) DESC
          LIMIT %s
        ),
        enriched AS (
          SELECT
            p.id,
            p.canonical_name,
            p.brand,
            p.category,
            p.gender,
            p.image_url,
            p.gallery_images,
            c.lex_score,
            agg.min_price,
            agg.max_disc,
            agg.offers_json
          FROM combined c
          JOIN public.products p ON p.id = c.pid
          LEFT JOIN LATERAL (
            SELECT
              MIN(o.current_price) AS min_price,
              MAX(COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END)) AS max_disc,
              jsonb_agg(
                jsonb_build_object(
                  'id', o.id,
                  'product_id', o.product_id,
                  'store_id', o.store_id,
                  'store_name', o.store_name,
                  'raw_title', o.raw_title,
                  'current_price', o.current_price,
                  'original_price', o.original_price,
                  'discount_pct', o.discount_pct,
                  'product_url', o.product_url,
                  'image_url', o.image_url,
                  'gallery_images', o.gallery_images,
                  'available_sizes', o.available_sizes,
                  'shipping_cost', o.shipping_cost,
                  'free_shipping_threshold', o.free_shipping_threshold,
                  'courier', o.courier,
                  'last_checked_at', o.last_checked_at
                )
                ORDER BY o.current_price ASC
              ) AS offers_json
            FROM public.store_offers o
            WHERE o.product_id = p.id AND %s%s
          ) agg ON TRUE
        )
        SELECT
          e.id,
          e.canonical_name,
          e.brand,
          e.category,
          e.gender,
          e.image_url,
          e.gallery_images,
          e.lex_score AS lexical_score,
          e.offers_json AS offers
        FROM enriched e
        WHERE e.offers_json IS NOT NULL AND jsonb_array_length(e.offers_json) > 0
        ORDER BY %s
        LIMIT %s
        $q$,
        array_to_string(v_trgm_parts, ' UNION ALL '),
        v_combined_cap,
        v_offer_where,
        CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
        v_final_order,
        v_limit
      );

      RETURN QUERY EXECUTE v_sql
        USING allowed_categories, blocked_categories, max_price_filter, min_price_filter, size_candidates, min_discount_filter, excluded_stores, exclude_product_ids;
    END IF;
  END IF;
END;
$function$;

-- 3. Optimize match_products_semantic_v2: single-pass materialized HNSW scan
--    instead of slow iterative_scan across thousands of heap tuples
CREATE OR REPLACE FUNCTION public.match_products_semantic_v2(
  query_embedding vector,
  match_threshold double precision DEFAULT 0.36,
  match_count integer DEFAULT 40,
  brand_filter text DEFAULT NULL::text,
  excluded_brands text[] DEFAULT NULL::text[],
  allowed_categories text[] DEFAULT NULL::text[],
  blocked_categories text[] DEFAULT NULL::text[],
  gender_filter text DEFAULT NULL::text,
  max_price_filter numeric DEFAULT NULL::numeric,
  min_price_filter numeric DEFAULT NULL::numeric,
  store_filter text DEFAULT NULL::text,
  excluded_stores text[] DEFAULT NULL::text[],
  size_candidates text[] DEFAULT NULL::text[],
  free_shipping_only boolean DEFAULT false,
  on_sale_only boolean DEFAULT false,
  min_discount_filter numeric DEFAULT NULL::numeric,
  exclude_product_ids text[] DEFAULT NULL::text[]
)
RETURNS TABLE(
  id text,
  canonical_name text,
  brand text,
  category text,
  gender text,
  image_url text,
  gallery_images jsonb,
  similarity double precision,
  offers jsonb
)
LANGUAGE plpgsql
AS $function$
#variable_conflict use_column
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(match_count, 40), 1), 120);
  v_brand text := NULLIF(TRIM(COALESCE(brand_filter, '')), '');
  v_brand_low text := LOWER(COALESCE(v_brand, ''));
  v_gender text := NULLIF(LOWER(TRIM(COALESCE(gender_filter, ''))), '');
  v_store text := NULLIF(LOWER(TRIM(COALESCE(store_filter, ''))), '');
  v_q_half halfvec(1536) := query_embedding::halfvec(1536);
  v_q_bin bit(1536) := binary_quantize(query_embedding::halfvec(1536))::bit(1536);
  v_has_offer_filters boolean := (
    max_price_filter IS NOT NULL
    OR min_price_filter IS NOT NULL
    OR v_store IS NOT NULL
    OR (excluded_stores IS NOT NULL AND array_length(excluded_stores, 1) > 0)
    OR (size_candidates IS NOT NULL AND array_length(size_candidates, 1) > 0)
    OR COALESCE(free_shipping_only, FALSE)
    OR COALESCE(on_sale_only, FALSE)
    OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0)
  );
  v_has_prod_filters boolean := (
    v_brand IS NOT NULL
    OR (allowed_categories IS NOT NULL AND array_length(allowed_categories, 1) > 0)
    OR v_gender IS NOT NULL
  );
  v_ef integer := CASE WHEN v_has_prod_filters OR v_has_offer_filters THEN 280 ELSE 180 END;
  v_fp_cap integer := CASE WHEN v_has_offer_filters THEN LEAST(v_limit * 3, 150) ELSE LEAST(v_limit * 2, 80) END;
BEGIN
  PERFORM set_config('hnsw.iterative_scan', 'off', true);
  PERFORM set_config('hnsw.ef_search', v_ef::text, true);

  RETURN QUERY
  WITH raw_ann AS MATERIALIZED (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      p.image_url,
      p.gallery_images,
      p.embedding
    FROM public.products p
    WHERE p.embedding IS NOT NULL
      AND p.category IS DISTINCT FROM 'non_sport'
    ORDER BY (binary_quantize(p.embedding)::bit(1536)) <~> v_q_bin
    LIMIT v_ef
  ),
  filtered_products AS (
    SELECT
      c.id,
      c.canonical_name,
      c.brand,
      c.category,
      c.gender,
      c.image_url,
      c.gallery_images,
      (1 - (c.embedding <=> v_q_half))::double precision AS sim
    FROM raw_ann c
    WHERE (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR c.id <> ALL(exclude_product_ids))
      AND (v_brand IS NULL OR LOWER(c.brand) = v_brand_low OR c.canonical_name ILIKE ('%' || v_brand || '%'))
      AND (
        excluded_brands IS NULL
        OR array_length(excluded_brands, 1) IS NULL
        OR NOT EXISTS (
          SELECT 1 FROM unnest(excluded_brands) eb
          WHERE TRIM(COALESCE(eb, '')) <> ''
            AND (LOWER(COALESCE(c.brand, '')) = LOWER(TRIM(eb)) OR c.canonical_name ILIKE ('%' || TRIM(eb) || '%'))
        )
      )
      AND (allowed_categories IS NULL OR array_length(allowed_categories, 1) IS NULL OR c.category = ANY(allowed_categories))
      AND (blocked_categories IS NULL OR array_length(blocked_categories, 1) IS NULL OR COALESCE(c.category, '') <> ALL(blocked_categories))
      AND (
        v_gender IS NULL
        OR (v_gender = 'donna' AND (c.gender IS NULL OR LOWER(c.gender) LIKE '%donna%' OR LOWER(c.gender) = 'unisex'))
        OR (v_gender = 'uomo' AND (c.gender IS NULL OR LOWER(c.gender) LIKE '%uomo%' OR LOWER(c.gender) = 'unisex'))
      )
      AND (1 - (c.embedding <=> v_q_half)) >= match_threshold
    ORDER BY sim DESC
    LIMIT v_fp_cap
  )
  SELECT
    fp.id,
    fp.canonical_name,
    fp.brand,
    fp.category,
    fp.gender,
    fp.image_url,
    fp.gallery_images,
    fp.sim AS similarity,
    agg.offers_json AS offers
  FROM filtered_products fp
  JOIN LATERAL (
    SELECT
      jsonb_agg(
        jsonb_build_object(
          'id', o.id,
          'product_id', o.product_id,
          'store_id', o.store_id,
          'store_name', o.store_name,
          'raw_title', o.raw_title,
          'current_price', o.current_price,
          'original_price', o.original_price,
          'discount_pct', o.discount_pct,
          'product_url', o.product_url,
          'image_url', o.image_url,
          'gallery_images', o.gallery_images,
          'available_sizes', o.available_sizes,
          'shipping_cost', o.shipping_cost,
          'free_shipping_threshold', o.free_shipping_threshold,
          'courier', o.courier,
          'last_checked_at', o.last_checked_at
        )
        ORDER BY o.current_price ASC
      ) AS offers_json
    FROM public.store_offers o
    WHERE o.product_id = fp.id
      AND o.current_price > 0
      AND o.in_stock IS DISTINCT FROM FALSE
      AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
      AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
      AND (v_store IS NULL OR LOWER(o.store_id) = v_store OR LOWER(o.store_name) LIKE ('%' || v_store || '%'))
      AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
      AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
      AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0)
      AND (
        (min_discount_filter IS NULL OR min_discount_filter <= 0)
        OR COALESCE(
          o.discount_pct,
          CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0
            THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1)
            ELSE 0
          END
        ) >= min_discount_filter
      )
      AND (
        NOT COALESCE(on_sale_only, FALSE)
        OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0)
        OR COALESCE(o.discount_pct, 0) >= 5
        OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1)
      )
  ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
  ORDER BY fp.sim DESC
  LIMIT v_limit;
END;
$function$;

-- 4. Optimize get_deals_showcases_v2: project narrow columns through dedup/ranking
--    and hydrate full metadata only for final winners
CREATE OR REPLACE FUNCTION public.get_deals_showcases_v2(
    p_category text DEFAULT 'tutti'::text,
    p_per_store integer DEFAULT 12,
    p_gender text DEFAULT NULL::text,
    p_size text DEFAULT NULL::text,
    p_max_price numeric DEFAULT NULL::numeric,
    p_min_discount numeric DEFAULT NULL::numeric,
    p_free_shipping boolean DEFAULT false,
    p_include_kids boolean DEFAULT false,
    p_sort text DEFAULT 'quality'::text,
    p_brand text DEFAULT NULL::text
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
    available_sizes jsonb,
    gallery_images jsonb,
    shipping_cost numeric,
    free_shipping_threshold numeric,
    courier text,
    store_rating numeric,
    store_formatted_review_count text,
    store_review_count integer,
    store_card_theme text,
    store_accent_color text,
    store_logo_url text,
    store_is_verified boolean,
    product_brand text,
    product_category text,
    product_gender text,
    product_canonical_name text,
    size_count integer,
    multi_store_count integer,
    market_min_price numeric,
    is_best_market_price boolean,
    is_all_time_low boolean,
    price_drop_eur numeric,
    deal_score numeric,
    last_checked_at timestamp with time zone,
    store_total_category_deals integer
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_cat text := lower(trim(COALESCE(p_category, 'tutti')));
    v_per_store integer := GREATEST(1, LEAST(COALESCE(p_per_store, 12), 24));
    v_gender text := lower(trim(COALESCE(p_gender, '')));
    v_size text := trim(COALESCE(p_size, ''));
    v_sort text := lower(trim(COALESCE(p_sort, 'quality')));
    v_brand text := lower(trim(COALESCE(p_brand, '')));
BEGIN
    RETURN QUERY
    WITH valid_deals AS MATERIALIZED (
        SELECT
            m.id,
            m.store_id,
            COALESCE(NULLIF(m.product_id, ''), m.id) AS prod_key,
            m.norm_title_key,
            m.deal_score,
            m.eff_discount_pct,
            m.savings_eur,
            m.current_price,
            m.store_rating
        FROM public.mv_deals_catalog_v2 m
        WHERE m.is_refurbished = false
          AND m.is_non_sport = false
          AND (p_include_kids = true OR m.is_kids = false)
          AND public.deals_matches_category(v_cat, m.lcat, m.lbrand, m.lgender, m.lt, m.current_price)
          AND (
              v_gender = '' OR v_gender = 'tutti'
              OR (v_gender = 'donna' AND m.lgender NOT IN ('uomo', 'junior') AND m.lt !~* '\y(uomo|men|man|homme|bambino|bambina|junior|jr)\y' AND (m.lgender = 'donna' OR m.lt ~* '\y(donna|wmn|women|woman|femme|lady|reggiseno|bra)\y'))
              OR (v_gender = 'uomo' AND m.lgender NOT IN ('donna', 'junior') AND m.lt !~* '\y(donna|women|woman|wmn|femme|lady|reggiseno|bra|bambino|bambina|junior|jr)\y' AND (m.lgender = 'uomo' OR m.lt ~* '\y(uomo|men|homme)\y'))
              OR (v_gender = 'unisex' AND m.lgender IN ('unisex', ''))
          )
          AND (v_size = '' OR public.deals_matches_size(m.available_sizes, v_size))
          AND (p_max_price IS NULL OR m.current_price <= p_max_price)
          AND (p_min_discount IS NULL OR m.eff_discount_pct >= p_min_discount)
          AND (p_free_shipping = false OR m.has_free_shipping = true)
          AND (v_brand = '' OR m.lbrand = v_brand OR m.lt ~* ('\y' || regexp_replace(v_brand, '([.*+?^${}()|\[\]\\])', '\\\1', 'g') || '\y'))
    ),
    dedup_by_product AS (
        SELECT DISTINCT ON (vd.store_id, vd.prod_key)
            vd.*
        FROM valid_deals vd
        ORDER BY
            vd.store_id,
            vd.prod_key,
            CASE WHEN v_sort = 'price_asc' THEN -vd.current_price ELSE vd.deal_score END DESC,
            vd.eff_discount_pct DESC,
            vd.current_price ASC
    ),
    dedup_by_title AS (
        SELECT DISTINCT ON (dp.store_id, dp.norm_title_key)
            dp.*
        FROM dedup_by_product dp
        ORDER BY
            dp.store_id,
            dp.norm_title_key,
            CASE WHEN v_sort = 'price_asc' THEN -dp.current_price ELSE dp.deal_score END DESC,
            dp.eff_discount_pct DESC,
            dp.current_price ASC
    ),
    ranked_per_store AS (
        SELECT
            dt.*,
            ROW_NUMBER() OVER (
                PARTITION BY dt.store_id
                ORDER BY
                    CASE WHEN v_sort = 'discount' THEN dt.eff_discount_pct
                         WHEN v_sort = 'savings' THEN dt.savings_eur
                         WHEN v_sort = 'price_asc' THEN -dt.current_price
                         ELSE dt.deal_score
                    END DESC,
                    dt.eff_discount_pct DESC,
                    dt.savings_eur DESC,
                    dt.current_price ASC
            ) AS rn,
            COUNT(*) OVER (PARTITION BY dt.store_id)::integer AS store_cat_count,
            MAX(dt.eff_discount_pct) OVER (PARTITION BY dt.store_id) AS store_max_pct
        FROM dedup_by_title dt
    ),
    store_scores AS (
        SELECT
            r.store_id,
            AVG(r.deal_score) FILTER (WHERE r.rn <= 4)
                + LEAST(MAX(r.store_cat_count), 12) * 0.5
                + COALESCE(MAX(r.store_rating), 4.0) * 1.5 AS store_rank_score
        FROM ranked_per_store r
        WHERE r.rn <= 4
        GROUP BY r.store_id
    ),
    winners AS (
        SELECT r.*, ss.store_rank_score
        FROM ranked_per_store r
        JOIN store_scores ss ON ss.store_id = r.store_id
        WHERE r.rn <= v_per_store
    )
    SELECT
        w.id,
        m.product_id,
        w.store_id,
        m.store_name,
        m.raw_title,
        full_so.current_price,
        full_so.original_price,
        w.eff_discount_pct,
        full_so.product_url,
        full_so.image_url,
        full_so.available_sizes,
        full_so.gallery_images,
        full_so.shipping_cost,
        full_so.free_shipping_threshold,
        full_so.courier,
        m.store_rating,
        m.store_formatted_review_count,
        m.store_review_count,
        m.store_card_theme,
        m.store_accent_color,
        m.store_logo_url,
        m.store_is_verified,
        m.product_brand,
        m.product_category,
        m.product_gender,
        m.product_canonical_name,
        m.size_count,
        m.multi_store_count,
        m.market_min_price,
        m.is_best_market_price,
        m.is_all_time_low,
        m.price_drop_eur,
        w.deal_score,
        full_so.last_checked_at,
        w.store_cat_count AS store_total_category_deals
    FROM winners w
    JOIN public.mv_deals_catalog_v2 m ON m.id = w.id
    JOIN public.store_offers full_so ON full_so.id = w.id
    WHERE full_so.in_stock IS DISTINCT FROM false
      AND full_so.current_price > 0
    ORDER BY
        CASE WHEN v_sort = 'discount' THEN w.store_max_pct ELSE w.store_rank_score END DESC,
        w.store_cat_count DESC,
        w.store_id,
        w.rn;
END;
$function$;

-- 5. Optimize get_top_deals_cross_store_v2: project narrow columns through dedup/ranking
--    and hydrate full metadata only for final winners
CREATE OR REPLACE FUNCTION public.get_top_deals_cross_store_v2(
    p_category text DEFAULT 'tutti'::text,
    p_limit integer DEFAULT 40,
    p_offset integer DEFAULT 0,
    p_gender text DEFAULT NULL::text,
    p_size text DEFAULT NULL::text,
    p_max_price numeric DEFAULT NULL::numeric,
    p_min_discount numeric DEFAULT NULL::numeric,
    p_free_shipping boolean DEFAULT false,
    p_include_kids boolean DEFAULT false,
    p_sort text DEFAULT 'quality'::text,
    p_brand text DEFAULT NULL::text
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
    available_sizes jsonb,
    gallery_images jsonb,
    shipping_cost numeric,
    free_shipping_threshold numeric,
    courier text,
    store_rating numeric,
    store_formatted_review_count text,
    store_review_count integer,
    store_card_theme text,
    store_accent_color text,
    store_logo_url text,
    store_is_verified boolean,
    product_brand text,
    product_category text,
    product_gender text,
    product_canonical_name text,
    size_count integer,
    multi_store_count integer,
    market_min_price numeric,
    is_best_market_price boolean,
    is_all_time_low boolean,
    price_drop_eur numeric,
    deal_score numeric,
    last_checked_at timestamp with time zone,
    store_total_category_deals integer
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_cat text := lower(trim(COALESCE(p_category, 'tutti')));
    v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 40), 60));
    v_offset integer := GREATEST(0, LEAST(COALESCE(p_offset, 0), 600));
    v_gender text := lower(trim(COALESCE(p_gender, '')));
    v_size text := trim(COALESCE(p_size, ''));
    v_sort text := lower(trim(COALESCE(p_sort, 'quality')));
    v_brand text := lower(trim(COALESCE(p_brand, '')));
BEGIN
    RETURN QUERY
    WITH valid_deals AS MATERIALIZED (
        SELECT
            m.id,
            m.store_id,
            COALESCE(NULLIF(m.product_id, ''), m.id) AS prod_key,
            m.norm_title_key,
            m.deal_score,
            m.eff_discount_pct,
            m.savings_eur,
            m.current_price
        FROM public.mv_deals_catalog_v2 m
        WHERE m.is_refurbished = false
          AND m.is_non_sport = false
          AND (p_include_kids = true OR m.is_kids = false)
          AND public.deals_matches_category(v_cat, m.lcat, m.lbrand, m.lgender, m.lt, m.current_price)
          AND (
              v_gender = '' OR v_gender = 'tutti'
              OR (v_gender = 'donna' AND m.lgender NOT IN ('uomo', 'junior') AND m.lt !~* '\y(uomo|men|man|homme|bambino|bambina|junior|jr)\y' AND (m.lgender = 'donna' OR m.lt ~* '\y(donna|wmn|women|woman|femme|lady|reggiseno|bra)\y'))
              OR (v_gender = 'uomo' AND m.lgender NOT IN ('donna', 'junior') AND m.lt !~* '\y(donna|women|woman|wmn|femme|lady|reggiseno|bra|bambino|bambina|junior|jr)\y' AND (m.lgender = 'uomo' OR m.lt ~* '\y(uomo|men|homme)\y'))
              OR (v_gender = 'unisex' AND m.lgender IN ('unisex', ''))
          )
          AND (v_size = '' OR public.deals_matches_size(m.available_sizes, v_size))
          AND (p_max_price IS NULL OR m.current_price <= p_max_price)
          AND (p_min_discount IS NULL OR m.eff_discount_pct >= p_min_discount)
          AND (p_free_shipping = false OR m.has_free_shipping = true)
          AND (v_brand = '' OR m.lbrand = v_brand OR m.lt ~* ('\y' || regexp_replace(v_brand, '([.*+?^${}()|\[\]\\])', '\\\1', 'g') || '\y'))
    ),
    dedup_global_prod AS (
        SELECT DISTINCT ON (vd.prod_key)
            vd.*
        FROM valid_deals vd
        ORDER BY
            vd.prod_key,
            vd.current_price ASC,
            vd.deal_score DESC
    ),
    dedup_global_title AS (
        SELECT DISTINCT ON (dp.norm_title_key)
            dp.*
        FROM dedup_global_prod dp
        ORDER BY
            dp.norm_title_key,
            dp.current_price ASC,
            dp.deal_score DESC
    ),
    store_ranked AS (
        SELECT
            dt.*,
            ROW_NUMBER() OVER (
                PARTITION BY dt.store_id
                ORDER BY
                    CASE WHEN v_sort = 'discount' THEN dt.eff_discount_pct
                         WHEN v_sort = 'savings' THEN dt.savings_eur
                         WHEN v_sort = 'price_asc' THEN -dt.current_price
                         ELSE dt.deal_score
                    END DESC,
                    dt.eff_discount_pct DESC,
                    dt.current_price ASC
            ) AS store_rn
        FROM dedup_global_title dt
    ),
    capped_pool AS (
        SELECT
            sr.*,
            CASE
                WHEN v_sort = 'quality' THEN sr.deal_score - GREATEST(sr.store_rn - 6, 0) * 6.0
                WHEN v_sort = 'discount' THEN sr.eff_discount_pct
                WHEN v_sort = 'savings' THEN sr.savings_eur
                WHEN v_sort = 'price_asc' THEN -sr.current_price
                ELSE sr.deal_score
            END AS effective_rank_key,
            COUNT(*) OVER ()::integer AS total_matching
        FROM store_ranked sr
        WHERE sr.store_rn <= 30
    ),
    winners AS (
        SELECT cp.*
        FROM capped_pool cp
        ORDER BY
            cp.effective_rank_key DESC,
            cp.eff_discount_pct DESC,
            cp.savings_eur DESC,
            cp.current_price ASC,
            cp.id ASC
        OFFSET v_offset
        LIMIT v_limit
    )
    SELECT
        w.id,
        m.product_id,
        w.store_id,
        m.store_name,
        m.raw_title,
        full_so.current_price,
        full_so.original_price,
        w.eff_discount_pct,
        full_so.product_url,
        full_so.image_url,
        full_so.available_sizes,
        NULL::jsonb AS gallery_images,
        full_so.shipping_cost,
        full_so.free_shipping_threshold,
        full_so.courier,
        m.store_rating,
        m.store_formatted_review_count,
        m.store_review_count,
        m.store_card_theme,
        m.store_accent_color,
        m.store_logo_url,
        m.store_is_verified,
        m.product_brand,
        m.product_category,
        m.product_gender,
        m.product_canonical_name,
        m.size_count,
        m.multi_store_count,
        m.market_min_price,
        m.is_best_market_price,
        m.is_all_time_low,
        m.price_drop_eur,
        w.deal_score,
        full_so.last_checked_at,
        w.total_matching AS store_total_category_deals
    FROM winners w
    JOIN public.mv_deals_catalog_v2 m ON m.id = w.id
    JOIN public.store_offers full_so ON full_so.id = w.id
    WHERE full_so.in_stock IS DISTINCT FROM false
      AND full_so.current_price > 0
    ORDER BY
        w.effective_rank_key DESC,
        w.eff_discount_pct DESC,
        w.savings_eur DESC,
        w.current_price ASC,
        w.id ASC;
END;
$function$;

-- 6. Refresh planner statistics
ANALYZE public.mv_deals_catalog_v2;
ANALYZE public.products;
