-- ============================================================================
-- Compress product embeddings from halfvec(1536) -> halfvec(512) using OpenAI
-- text-embedding-3-small Matryoshka truncation + L2 normalization (~115 MB saved)
-- ============================================================================

SET statement_timeout = '0';

DROP INDEX IF EXISTS public.idx_products_embedding_bin_hnsw;

ALTER TABLE public.products
  ALTER COLUMN embedding TYPE halfvec(512)
  USING CASE
    WHEN embedding IS NULL THEN NULL
    ELSE l2_normalize(subvector(embedding, 1, 512))::halfvec(512)
  END;

CREATE INDEX idx_products_embedding_bin_hnsw
  ON public.products
  USING hnsw (((binary_quantize(embedding))::bit(512)) bit_hamming_ops)
  WHERE ((embedding IS NOT NULL) AND (category IS DISTINCT FROM 'non_sport'::text));

CREATE OR REPLACE FUNCTION public.update_product_embeddings(items jsonb)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
 SET statement_timeout TO '60s'
AS $function$
  UPDATE public.products p
  SET embedding = CASE
        WHEN NULLIF(BTRIM(i.embedding), '') IS NULL THEN NULL
        WHEN vector_dims((i.embedding)::halfvec) > 512
          THEN l2_normalize(subvector((i.embedding)::halfvec, 1, 512))::halfvec(512)
        ELSE (i.embedding)::halfvec(512)
      END,
      updated_at = NOW()
  FROM jsonb_to_recordset(items) AS i(id text, embedding text)
  WHERE p.id = i.id;
$function$;

CREATE OR REPLACE FUNCTION public.match_products_semantic(
  query_embedding vector,
  match_threshold double precision DEFAULT 0.5,
  match_count integer DEFAULT 20
)
 RETURNS TABLE(
  id text,
  canonical_name text,
  brand text,
  category text,
  gender text,
  image_url text,
  similarity double precision
)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions'
AS $function$
  WITH q AS (
    SELECT CASE
      WHEN vector_dims(query_embedding::halfvec) > 512
        THEN l2_normalize(subvector(query_embedding::halfvec, 1, 512))::halfvec(512)
      ELSE query_embedding::halfvec(512)
    END AS q_half
  ),
  candidates AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      p.image_url,
      p.embedding
    FROM public.products p, q
    WHERE p.embedding IS NOT NULL
      AND p.category IS DISTINCT FROM 'non_sport'
    ORDER BY (binary_quantize(p.embedding)::bit(512)) <~> (binary_quantize(q.q_half)::bit(512))
    LIMIT GREATEST(match_count * 6, 120)
  )
  SELECT
    c.id,
    c.canonical_name,
    c.brand,
    c.category,
    c.gender,
    c.image_url,
    1 - (c.embedding <=> q.q_half) AS similarity
  FROM candidates c, q
  WHERE EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = c.id)
    AND 1 - (c.embedding <=> q.q_half) > match_threshold
  ORDER BY c.embedding <=> q.q_half
  LIMIT match_count;
$function$;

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
 SET search_path TO 'public', 'extensions'
AS $function$
#variable_conflict use_column
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(match_count, 40), 1), 120);
  v_brand text := NULLIF(TRIM(COALESCE(brand_filter, '')), '');
  v_brand_low text := LOWER(COALESCE(v_brand, ''));
  v_brand_re text := regexp_replace(COALESCE(v_brand, ''), '([.^$*+?()\[\]{}|\\])', '\\\1', 'g');
  v_gender text := NULLIF(LOWER(TRIM(COALESCE(gender_filter, ''))), '');
  v_store text := NULLIF(LOWER(TRIM(COALESCE(store_filter, ''))), '');
  v_q_half halfvec(512) := CASE
    WHEN vector_dims(query_embedding::halfvec) > 512
      THEN l2_normalize(subvector(query_embedding::halfvec, 1, 512))::halfvec(512)
    ELSE query_embedding::halfvec(512)
  END;
  v_q_bin bit(512) := binary_quantize(v_q_half)::bit(512);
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
  v_ef integer := CASE WHEN v_has_prod_filters OR v_has_offer_filters THEN 200 ELSE 140 END;
  v_fp_cap integer := CASE WHEN v_has_offer_filters THEN LEAST(v_limit * 2 + 15, 95) ELSE LEAST(v_limit + 15, 60) END;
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
    ORDER BY (binary_quantize(p.embedding)::bit(512)) <~> v_q_bin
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
      AND (
        v_brand IS NULL
        OR LOWER(c.brand) = v_brand_low
        OR (length(v_brand_low) >= 3 AND c.brand IS NULL AND c.canonical_name ~* ('\m' || v_brand_re || '\M'))
      )
      AND (
        excluded_brands IS NULL
        OR array_length(excluded_brands, 1) IS NULL
        OR NOT EXISTS (
          SELECT 1 FROM unnest(excluded_brands) eb
          WHERE TRIM(COALESCE(eb, '')) <> ''
            AND (
              LOWER(COALESCE(c.brand, '')) = LOWER(TRIM(eb))
              OR (length(TRIM(eb)) >= 3 AND c.canonical_name ~* ('\m' || regexp_replace(TRIM(eb), '([.^$*+?()\[\]{}|\\])', '\\\1', 'g') || '\M'))
            )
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
 SET search_path TO 'public', 'extensions'
AS $function$
#variable_conflict use_column
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(match_count, 40), 1), 120);
  v_brand text := NULLIF(TRIM(COALESCE(brand_filter, '')), '');
  v_brand_low text := LOWER(COALESCE(v_brand, ''));
  v_gender text := NULLIF(LOWER(TRIM(COALESCE(gender_filter, ''))), '');
  v_store text := NULLIF(LOWER(TRIM(COALESCE(store_filter, ''))), '');
  v_q_half halfvec(512) := CASE
    WHEN vector_dims(query_embedding::halfvec) > 512
      THEN l2_normalize(subvector(query_embedding::halfvec, 1, 512))::halfvec(512)
    ELSE query_embedding::halfvec(512)
  END;
  v_q_bin bit(512) := binary_quantize(v_q_half)::bit(512);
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
    (allowed_categories IS NOT NULL AND array_length(allowed_categories, 1) > 0)
    OR v_gender IS NOT NULL
  );
  v_ef integer := CASE WHEN v_has_prod_filters OR v_has_offer_filters THEN 240 ELSE 160 END;
  v_fp_cap integer := CASE WHEN v_has_offer_filters THEN LEAST(v_limit * 3, 140) ELSE LEAST(v_limit * 2, 85) END;
BEGIN
  IF v_brand IS NOT NULL THEN
    RETURN QUERY
    WITH brand_candidates AS (
      SELECT
        p.id, p.canonical_name, p.brand, p.category, p.gender, p.image_url, p.gallery_images,
        (1 - (p.embedding <=> v_q_half))::double precision AS sim
      FROM public.products p
      WHERE LOWER(p.brand) = v_brand_low
        AND p.embedding IS NOT NULL
        AND p.category IS DISTINCT FROM 'non_sport'
        AND (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR p.id <> ALL(exclude_product_ids))
        AND (allowed_categories IS NULL OR array_length(allowed_categories, 1) IS NULL OR p.category = ANY(allowed_categories))
        AND (blocked_categories IS NULL OR array_length(blocked_categories, 1) IS NULL OR COALESCE(p.category, '') <> ALL(blocked_categories))
        AND (
          v_gender IS NULL
          OR (v_gender = 'donna' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%donna%' OR LOWER(p.gender) = 'unisex'))
          OR (v_gender = 'uomo' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%uomo%' OR LOWER(p.gender) = 'unisex'))
        )
        AND (1 - (p.embedding <=> v_q_half)) >= match_threshold
      ORDER BY sim DESC
      LIMIT v_fp_cap
    )
    SELECT
      fp.id, fp.canonical_name, fp.brand, fp.category, fp.gender, fp.image_url, fp.gallery_images,
      fp.sim AS similarity, agg.offers_json AS offers
    FROM brand_candidates fp
    JOIN LATERAL (
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', o.id, 'product_id', o.product_id, 'store_id', o.store_id, 'store_name', o.store_name,
          'raw_title', o.raw_title, 'current_price', o.current_price, 'original_price', o.original_price,
          'discount_pct', o.discount_pct, 'product_url', o.product_url, 'image_url', o.image_url,
          'gallery_images', o.gallery_images, 'available_sizes', o.available_sizes, 'shipping_cost', o.shipping_cost,
          'free_shipping_threshold', o.free_shipping_threshold, 'courier', o.courier, 'last_checked_at', o.last_checked_at
        ) ORDER BY o.current_price ASC
      ) AS offers_json
      FROM public.store_offers o
      WHERE o.product_id = fp.id
        AND o.current_price > 0
        AND o.in_stock IS DISTINCT FROM FALSE
        AND (v_gender IS NULL OR (v_gender = 'uomo' AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M' AND o.raw_title !~* '\m(uomo|uomini|men|mens|homme|herren|unisex)\M')) OR (v_gender = 'donna' AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|homme|herren)\M' AND o.raw_title !~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M')))
        AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
        AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
        AND (v_store IS NULL OR LOWER(o.store_id) = v_store OR LOWER(o.store_name) LIKE ('%' || v_store || '%'))
        AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
        AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0)
        AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
        AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
    ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
    ORDER BY fp.sim DESC
    LIMIT v_limit;
    RETURN;
  END IF;

  PERFORM set_config('hnsw.iterative_scan', 'off', true);
  PERFORM set_config('hnsw.ef_search', v_ef::text, true);

  RETURN QUERY
  WITH raw_ann AS MATERIALIZED (
    SELECT
      p.id, p.canonical_name, p.brand, p.category, p.gender, p.image_url, p.gallery_images, p.embedding
    FROM public.products p
    WHERE p.embedding IS NOT NULL
      AND p.category IS DISTINCT FROM 'non_sport'
    ORDER BY (binary_quantize(p.embedding)::bit(512)) <~> v_q_bin
    LIMIT v_ef
  ),
  filtered_products AS (
    SELECT
      c.id, c.canonical_name, c.brand, c.category, c.gender, c.image_url, c.gallery_images,
      (1 - (c.embedding <=> v_q_half))::double precision AS sim
    FROM raw_ann c
    WHERE (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR c.id <> ALL(exclude_product_ids))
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
    fp.id, fp.canonical_name, fp.brand, fp.category, fp.gender, fp.image_url, fp.gallery_images,
    fp.sim AS similarity, agg.offers_json AS offers
  FROM filtered_products fp
  JOIN LATERAL (
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', o.id, 'product_id', o.product_id, 'store_id', o.store_id, 'store_name', o.store_name,
        'raw_title', o.raw_title, 'current_price', o.current_price, 'original_price', o.original_price,
        'discount_pct', o.discount_pct, 'product_url', o.product_url, 'image_url', o.image_url,
        'gallery_images', o.gallery_images, 'available_sizes', o.available_sizes, 'shipping_cost', o.shipping_cost,
        'free_shipping_threshold', o.free_shipping_threshold, 'courier', o.courier, 'last_checked_at', o.last_checked_at
      ) ORDER BY o.current_price ASC
    ) AS offers_json
    FROM public.store_offers o
    WHERE o.product_id = fp.id
      AND o.current_price > 0
      AND o.in_stock IS DISTINCT FROM FALSE
      AND (v_gender IS NULL OR (v_gender = 'uomo' AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M' AND o.raw_title !~* '\m(uomo|uomini|men|mens|homme|herren|unisex)\M')) OR (v_gender = 'donna' AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|homme|herren)\M' AND o.raw_title !~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M')))
      AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
      AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
      AND (v_store IS NULL OR LOWER(o.store_id) = v_store OR LOWER(o.store_name) LIKE ('%' || v_store || '%'))
      AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
      AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
      AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0)
      AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
      AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
  ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
  ORDER BY fp.sim DESC
  LIMIT v_limit;
END;
$function$;
