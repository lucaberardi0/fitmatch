-- FitMatch SOTA Search v5.2: Fast price_asc index/browse, bounded FTS/trgm branches, and catalog hygiene

-- 1. Partial index for ultra-fast cheapest-first browse (used by sort_mode = 'price_asc')
CREATE INDEX IF NOT EXISTS idx_store_offers_active_price_asc
ON public.store_offers (current_price ASC, product_id)
WHERE (current_price > 0 AND in_stock IS DISTINCT FROM FALSE AND product_id IS NOT NULL);

-- 2. Data hygiene: move confirmed misclassified caps and 1-word brandless garbage out of 'shoes'
UPDATE public.products
SET category = 'gear'
WHERE category IN ('shoes', 'running_shoes', 'trail_running')
  AND (
    canonical_name ~* '\m(mitchell\s*(?:&|and)\s*ness|snapback|pro\s+crown|boston\s*celtics|arch\s*classic)\M'
    OR id ILIKE 'generic mitchell and ness%'
  );

UPDATE public.products
SET category = 'other'
WHERE id = 'generic star [shoes] [Donna]'
  AND brand IS NULL
  AND LOWER(TRIM(canonical_name)) = 'star';

ANALYZE public.store_offers;
ANALYZE public.products;

-- 3. Optimized search_products_catalog_v5:
--    - Unbranded price_asc browse scans idx_store_offers_active_price_asc with early LIMIT 500
--    - Bounded FTS branch (LIMIT 280 ranked candidates before EXISTS probe)
--    - Bounded trigram fallback (only when <= 2 search_terms, max 2 branches, LIMIT 180 before EXISTS)
CREATE OR REPLACE FUNCTION public.search_products_catalog_v5(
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
  exclude_product_ids text[] DEFAULT NULL::text[],
  fts_query text DEFAULT NULL::text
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
  v_branch_limit integer := LEAST(GREATEST(v_limit + 20, 60), 140);
  v_combined_cap integer;
  v_brand text := NULLIF(TRIM(COALESCE(brand_filter, '')), '');
  v_brand_low text := LOWER(COALESCE(v_brand, ''));
  v_gender text := NULLIF(LOWER(TRIM(COALESCE(gender_filter, ''))), '');
  v_store text := NULLIF(LOWER(TRIM(COALESCE(store_filter, ''))), '');
  v_sort text := NULLIF(LOWER(TRIM(COALESCE(sort_mode, ''))), '');
  v_fts text := NULLIF(TRIM(regexp_replace(COALESCE(fts_query, ''), '[^a-zA-Z0-9àèéìòùÀÈÉÌÒÙ\s-]+', ' ', 'g')), '');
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
  v_offer_gender_where text := '';
  v_color_cond text := NULL;
  v_color_re text := NULL;
  v_clean_ctoks text[];
  v_browse_order text;
  v_final_order text;
  v_term_count integer := COALESCE(array_length(search_terms, 1), 0);
BEGIN
  v_combined_cap := CASE WHEN v_sort IS NULL THEN LEAST(v_limit + 35, 200) ELSE LEAST(v_limit * 2 + 40, 280) END;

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
    v_offer_gender_where := ' AND NOT (o.raw_title ~* ''\m(uomo|uomini|men|mens|homme|herren)\M'' AND o.raw_title !~* ''\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M'')';
  ELSIF v_gender = 'uomo' THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND (p.gender IS NULL OR LOWER(p.gender) LIKE ''%uomo%'' OR LOWER(p.gender) = ''unisex'')';
    v_offer_gender_where := ' AND NOT (o.raw_title ~* ''\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M'' AND o.raw_title !~* ''\m(uomo|uomini|men|mens|homme|herren|unisex)\M'')';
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
    v_browse_order := 'MIN(o.current_price) ASC, COUNT(DISTINCT o.store_id) DESC';
    v_final_order := 'e.min_price ASC NULLS LAST, e.lex_score DESC';
  ELSIF v_sort = 'price_desc' THEN
    v_browse_order := 'MIN(o.current_price) DESC, COUNT(DISTINCT o.store_id) DESC';
    v_final_order := 'e.min_price DESC NULLS LAST, e.lex_score DESC';
  ELSIF v_sort = 'discount_desc' THEN
    v_browse_order := 'MAX(COALESCE(o.discount_pct, 0)) DESC, COUNT(DISTINCT o.store_id) DESC, MIN(o.current_price) ASC';
    v_final_order := 'e.max_disc DESC NULLS LAST, e.min_price ASC NULLS LAST';
  ELSE
    v_browse_order := 'COUNT(DISTINCT o.store_id) DESC, LEAST(COUNT(*), 8) DESC, MAX(COALESCE(o.discount_pct, 0)) DESC, MIN(o.current_price) ASC';
    v_final_order := '(e.lex_score + LEAST(e.store_cnt * 12.0, 48.0)) DESC, e.store_cnt DESC, e.min_price ASC NULLS LAST';
  END IF;

  IF search_terms IS NOT NULL AND array_length(search_terms, 1) > 0 THEN
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN v_term = '';
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 4;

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

  -- Bounded FTS branch: cap ranked search_tsv candidates BEFORE probing store_offers
  IF v_fts IS NOT NULL AND length(v_fts) >= 3 THEN
    v_union_parts := array_append(
      v_union_parts,
      format(
        '(SELECT f.id AS pid, f.lex_score FROM (SELECT p.id, (34.0 + ts_rank_cd(p.search_tsv, websearch_to_tsquery(''simple'', %L)) * 85.0)::double precision AS lex_score FROM public.products p WHERE p.search_tsv IS NOT NULL AND %s AND p.search_tsv @@ websearch_to_tsquery(''simple'', %L) ORDER BY 2 DESC LIMIT 280) f WHERE EXISTS (SELECT 1 FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id = f.id AND %s%s) LIMIT %s)',
        v_fts,
        v_base_where,
        v_fts,
        v_offer_where,
        CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
        v_branch_limit
      )
    );
  END IF;

  IF array_length(v_union_parts, 1) IS NULL THEN
    IF v_brand IS NOT NULL THEN
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 9.0, 36.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s AND LOWER(p.brand) = %L%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          v_brand_low,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 20, 180)
        ),
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 9.0, 36.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s AND p.brand IS NULL AND p.canonical_name ILIKE %L%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          '%' || v_brand || '%',
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit, 50)
        )
      ];
    ELSIF v_sort = 'price_asc' THEN
      -- Ultra-fast cheapest-first browse using idx_store_offers_active_price_asc (LIMIT 550 cheapest valid offers)
      v_union_parts := ARRAY[
        format(
          '(SELECT s.pid, (20.0 + LEAST(COUNT(DISTINCT s.store_id) * 9.0, 36.0) + LEAST(COALESCE(MAX(s.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM (SELECT o.product_id AS pid, o.current_price, o.store_id, o.discount_pct FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s%s ORDER BY o.current_price ASC LIMIT 550) s GROUP BY s.pid ORDER BY MIN(s.current_price) ASC, COUNT(DISTINCT s.store_id) DESC LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          LEAST(v_limit + 20, 180)
        )
      ];
    ELSE
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 9.0, 36.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 20, 180)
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
        agg.store_cnt,
        agg.offers_json
      FROM combined c
      JOIN public.products p ON p.id = c.pid
      LEFT JOIN LATERAL (
        SELECT
          MIN(o.current_price) AS min_price,
          COUNT(DISTINCT o.store_id)::integer AS store_cnt,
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
        WHERE o.product_id = p.id AND %s%s%s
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
    v_offer_gender_where,
    CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
    v_final_order,
    v_limit
  );

  RETURN QUERY EXECUTE v_sql
    USING allowed_categories, blocked_categories, max_price_filter, min_price_filter, size_candidates, min_discount_filter, excluded_stores, exclude_product_ids;

  -- Bounded pg_trgm typo recovery ONLY for concise 1-2 term exact/typo lookups
  IF NOT FOUND AND v_term_count > 0 AND v_term_count <= 2 THEN
    PERFORM set_config('pg_trgm.similarity_threshold', '0.35', true);
    v_term_idx := 0;
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN length(v_term) < 4;
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 2;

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
          '(SELECT t.id AS pid, t.lex_score FROM (SELECT p.id, (35.0 + similarity(LOWER(p.canonical_name), %L) * 85.0)::double precision AS lex_score FROM public.products p WHERE %s AND p.canonical_name %% %L%s ORDER BY 2 DESC LIMIT 180) t WHERE EXISTS (SELECT 1 FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id = t.id AND %s%s) LIMIT %s)',
          LOWER(v_term),
          v_base_where,
          v_term,
          CASE WHEN array_length(v_trgm_digit_conds, 1) > 0 THEN ' AND ' || array_to_string(v_trgm_digit_conds, ' AND ') ELSE '' END,
          v_offer_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          LEAST(v_limit + 20, 100)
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
            agg.store_cnt,
            agg.offers_json
          FROM combined c
          JOIN public.products p ON p.id = c.pid
          LEFT JOIN LATERAL (
            SELECT
              MIN(o.current_price) AS min_price,
              COUNT(DISTINCT o.store_id)::integer AS store_cnt,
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
            WHERE o.product_id = p.id AND %s%s%s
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
        v_offer_gender_where,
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
