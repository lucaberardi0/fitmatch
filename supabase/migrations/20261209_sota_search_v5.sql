-- FitMatch State-of-the-Art Search v5:
-- 1. Targeted data hygiene (mixed-gender flagships -> Unisex, misclassified GPS watches & La Sportiva trail shoes)
-- 2. Bilingual Weighted Full-Text Search (search_tsv) aggregating canonical_name, brand, category & active store_offers.raw_title
-- 3. search_products_catalog_v5 with FTS branch, offer-level gender filtering & stock-depth honesty metrics
-- 4. match_products_semantic_v3 using pgvector 0.8.2 HNSW iterative_scan for high recall on filtered queries

-- ---------------------------------------------------------------------------
-- 1. Data Hygiene (Targeted, Non-Destructive)
-- ---------------------------------------------------------------------------

-- Products flagged single-gender ('Uomo' or 'Donna') that actually hold active offers for BOTH men and women -> 'Unisex'
UPDATE public.products p
SET gender = 'Unisex'
FROM (
  SELECT o.product_id
  FROM public.store_offers o
  WHERE o.product_id IS NOT NULL
    AND o.in_stock IS DISTINCT FROM FALSE
    AND o.current_price > 0
  GROUP BY o.product_id
  HAVING COUNT(*) FILTER (WHERE o.raw_title ~* '\m(uomo|uomini|men|mens|homme|herren)\M') > 0
     AND COUNT(*) FILTER (WHERE o.raw_title ~* '\m(donna|donne|women|womens|wmns|femme|damen)\M') > 0
) mixed
WHERE p.id = mixed.product_id
  AND p.gender IN ('Uomo', 'Donna');

-- GPS watches misclassified in 'outdoor' -> 'gps_watch'
UPDATE public.products p
SET category = 'gps_watch'
WHERE p.category = 'outdoor'
  AND p.canonical_name ~* '\m(fenix|forerunner|instinct|epix|venu|coros|suunto|polar)\M'
  AND p.canonical_name !~* '\m(etrex|cinturino|cinghia|strap|pellicola|cover|custodia|montaggio|supporto|staffa|cavo|protezione)\M';

-- La Sportiva trail/running shoes misclassified in 'gear' -> 'shoes'
UPDATE public.products p
SET category = 'shoes'
WHERE p.category = 'gear'
  AND p.canonical_name ~* '\m(prodigio|bushido|ultra\s*raptor|mutant|akasha|jackal|karacal|kimbia|levant|cyklon)\M'
  AND p.canonical_name !~* '\m(zaino|gilet|vest|calze|socks|cappellino|cap|pantaloncini|shorts|maglia|giacca|tights|ramponc|suoletta|insole)\M';

-- ---------------------------------------------------------------------------
-- 2. Weighted Bilingual Full-Text Search Column & Trigger
-- ---------------------------------------------------------------------------

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS search_tsv tsvector;

CREATE OR REPLACE FUNCTION public.compute_product_search_tsv(
  p_id text,
  p_name text,
  p_brand text,
  p_cat text
) RETURNS tsvector
LANGUAGE sql
STABLE
AS $$
  WITH offer_sample AS (
    SELECT string_agg(sub.raw_title, ' ') AS titles
    FROM (
      SELECT DISTINCT o.raw_title
      FROM public.store_offers o
      WHERE o.product_id = p_id
        AND o.in_stock IS DISTINCT FROM FALSE
        AND o.current_price > 0
        AND o.raw_title IS NOT NULL
      LIMIT 8
    ) sub
  )
  SELECT
    setweight(to_tsvector('simple', COALESCE(p_brand, '') || ' ' || COALESCE(p_name, '')), 'A')
    || setweight(to_tsvector('simple', COALESCE(p_cat, '') || ' ' || COALESCE((SELECT titles FROM offer_sample), '')), 'B')
    || setweight(to_tsvector('italian', COALESCE(p_name, '') || ' ' || COALESCE((SELECT titles FROM offer_sample), '')), 'C');
$$;

CREATE OR REPLACE FUNCTION public.trg_products_set_search_tsv()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.search_tsv := public.compute_product_search_tsv(NEW.id, NEW.canonical_name, NEW.brand, NEW.category);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_products_search_tsv ON public.products;
CREATE TRIGGER trg_products_search_tsv
  BEFORE INSERT OR UPDATE OF canonical_name, brand, category
  ON public.products
  FOR EACH ROW
  EXECUTE FUNCTION public.trg_products_set_search_tsv();

-- ---------------------------------------------------------------------------
-- 3. search_products_catalog_v5
-- ---------------------------------------------------------------------------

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
  v_branch_limit integer := LEAST(GREATEST(v_limit + 25, 70), 150);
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
  v_color_cond text := NULL;
  v_color_re text := NULL;
  v_clean_ctoks text[];
  v_browse_order text;
  v_final_order text;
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
  ELSIF v_gender = 'uomo' THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND (p.gender IS NULL OR LOWER(p.gender) LIKE ''%uomo%'' OR LOWER(p.gender) = ''unisex'')';
  END IF;

  v_base_where := v_base_where_no_brand;
  IF v_brand IS NOT NULL THEN
    v_base_where := v_base_where || format(' AND (LOWER(p.brand) = %L OR (p.brand IS NULL AND p.canonical_name ILIKE %L))', v_brand_low, '%' || v_brand || '%');
  END IF;

  v_offer_where := 'o.current_price > 0 AND o.in_stock IS DISTINCT FROM FALSE';
  IF v_gender = 'uomo' THEN
    v_offer_where := v_offer_where || ' AND NOT (o.raw_title ~* ''\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M'' AND o.raw_title !~* ''\m(uomo|uomini|men|mens|homme|herren|unisex)\M'')';
    v_offer_where := v_offer_where || ' AND o.product_url !~* ''/(donna|women|womens|wmns|femme)/''';
  ELSIF v_gender = 'donna' THEN
    v_offer_where := v_offer_where || ' AND NOT (o.raw_title ~* ''\m(uomo|uomini|men|mens|homme|herren)\M'' AND o.raw_title !~* ''\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M'')';
    v_offer_where := v_offer_where || ' AND o.product_url !~* ''/(uomo|men|mens|homme)/''';
  END IF;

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
      EXIT WHEN v_term_idx > 6;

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

  -- Weighted bilingual Full-Text Search branch (covers offer raw_title technical terms + stem variants!)
  IF v_fts IS NOT NULL AND length(v_fts) >= 3 THEN
    v_union_parts := array_append(
      v_union_parts,
      format(
        '(SELECT p.id AS pid, (32.0 + ts_rank_cd(p.search_tsv, websearch_to_tsquery(''simple'', %L)) * 75.0 + ts_rank_cd(p.search_tsv, websearch_to_tsquery(''italian'', %L)) * 35.0)::double precision AS lex_score FROM public.products p WHERE p.search_tsv IS NOT NULL AND %s AND (p.search_tsv @@ websearch_to_tsquery(''simple'', %L) OR p.search_tsv @@ websearch_to_tsquery(''italian'', %L)) AND EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = p.id AND %s%s) ORDER BY lex_score DESC LIMIT %s)',
        v_fts,
        v_fts,
        v_base_where,
        v_fts,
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

-- ---------------------------------------------------------------------------
-- 4. match_products_semantic_v3 (pgvector 0.8.2 iterative_scan + offer-level gender filter)
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.match_products_semantic_v3(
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
  v_has_filters boolean := (
    v_brand IS NOT NULL
    OR (allowed_categories IS NOT NULL AND array_length(allowed_categories, 1) > 0)
    OR v_gender IS NOT NULL
    OR max_price_filter IS NOT NULL
    OR min_price_filter IS NOT NULL
    OR v_store IS NOT NULL
    OR (size_candidates IS NOT NULL AND array_length(size_candidates, 1) > 0)
  );
  v_ef integer := CASE WHEN v_has_filters THEN 240 ELSE 160 END;
  v_ann_cap integer := CASE WHEN v_has_filters THEN LEAST(v_limit * 5, 220) ELSE LEAST(v_limit * 3, 120) END;
BEGIN
  PERFORM set_config('hnsw.iterative_scan', 'relaxed_order', true);
  PERFORM set_config('hnsw.max_scan_tuples', '25000', true);
  PERFORM set_config('hnsw.ef_search', v_ef::text, true);

  RETURN QUERY
  WITH ann_candidates AS MATERIALIZED (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      p.image_url,
      p.gallery_images,
      (1 - (p.embedding <=> v_q_half))::double precision AS sim
    FROM public.products p
    WHERE p.embedding IS NOT NULL
      AND p.category IS DISTINCT FROM 'non_sport'
      AND (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR p.id <> ALL(exclude_product_ids))
      AND (v_brand IS NULL OR LOWER(p.brand) = v_brand_low OR p.canonical_name ILIKE ('%' || v_brand || '%'))
      AND (
        excluded_brands IS NULL
        OR array_length(excluded_brands, 1) IS NULL
        OR NOT EXISTS (
          SELECT 1 FROM unnest(excluded_brands) eb
          WHERE TRIM(COALESCE(eb, '')) <> ''
            AND (LOWER(COALESCE(p.brand, '')) = LOWER(TRIM(eb)) OR p.canonical_name ILIKE ('%' || TRIM(eb) || '%'))
        )
      )
      AND (allowed_categories IS NULL OR array_length(allowed_categories, 1) IS NULL OR p.category = ANY(allowed_categories))
      AND (blocked_categories IS NULL OR array_length(blocked_categories, 1) IS NULL OR COALESCE(p.category, '') <> ALL(blocked_categories))
      AND (
        v_gender IS NULL
        OR (v_gender = 'donna' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%donna%' OR LOWER(p.gender) = 'unisex'))
        OR (v_gender = 'uomo' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%uomo%' OR LOWER(p.gender) = 'unisex'))
      )
    ORDER BY (binary_quantize(p.embedding)::bit(1536)) <~> v_q_bin
    LIMIT v_ann_cap
  ),
  filtered_products AS (
    SELECT c.*
    FROM ann_candidates c
    WHERE c.sim >= match_threshold
    ORDER BY c.sim DESC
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
      AND (
        v_gender IS NULL
        OR (v_gender = 'uomo' AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M' AND o.raw_title !~* '\m(uomo|uomini|men|mens|homme|herren|unisex)\M') AND o.product_url !~* '/(donna|women|womens|wmns|femme)/')
        OR (v_gender = 'donna' AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|homme|herren)\M' AND o.raw_title !~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M') AND o.product_url !~* '/(uomo|men|mens|homme)/')
      )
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
