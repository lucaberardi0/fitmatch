-- ============================================================================
-- FitMatch Search Systemic Overhaul (2026-12-19)
-- ZERO new indexes — keeps DB under 500 MB (currently ~493 MB).
-- 1. Fix corrupted products.gender from active store_offers (Uomo | Donna).
-- 2. Harden preserve_rich_product_metadata() trigger against gender/brand/category regressions.
-- 3. Reclassify real footwear trapped in gear/racket -> shoes, and Garmin Edge trapped in pack -> cycling.
-- 4. Upgrade search_products_catalog_v5 (100% backward-compatible signature):
--    - Offer-level gender predicate (title + URL + trailing M/W) pushed into ALL pre-cap EXISTS/joins
--    - Broadened p.gender check (uomo/unisex/men/male, donna/unisex/women/woman/wmns/female)
--    - Fixed store-first FTS ORDER BY lex_score DESC (fixes DISTINCT ON p.id alphabetical bug!)
--    - Fixed excluded_brands (brand-family exact + word-boundary NULL-brand fallback; NO ILIKE '%on%'!)
--    - Expanded v_brand_variants + empty-string p.brand treated like NULL
--    - FTS: sanitize hyphens to spaces, preserve accents, match BOTH 'simple' and 'italian'
--    - Single-letter model tokens (x, e, r, s, k) preserved in multi-token terms
--    - Single-token terms also check p.search_tsv
--    - Do NOT skip terms when v_trgm_tok_cnt = 0 (gt 2000, xt 6, 990 v6)
--    - pg_trgm typo recovery up to 6 terms using word_similarity (<%)
--    - Discount SQL recomputes when discount_pct <= 0
--    - Multi-word color tokens keep internal spaces & match o.raw_title cleanly
-- 5. Upgrade match_products_semantic_v3 (100% backward-compatible signature):
--    - Enable hnsw.iterative_scan = 'relaxed_order' + hnsw.max_scan_tuples = 4000
--    - Offer-level gender filter in store_pids, brand_candidates EXISTS, and all LATERALs
--    - Always check EXISTS (active in-stock offers) in brand_candidates
--    - Fixed excluded_brands (no substring ILIKE) + expanded v_brand_variants
-- ============================================================================

-- 1. Fix corrupted products.gender from active store_offers
WITH offer_g AS (
  SELECT
    o.product_id,
    BOOL_OR(
      o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M'
      OR o.raw_title ~* '\s+m$'
      OR (
        o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)'
        OR (
          o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)'
          AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)'
          AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)'
        )
      )
    ) AS has_uomo,
    BOOL_OR(
      o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M'
      OR o.raw_title ~* '\s+w$'
      OR (
        o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)'
        OR (
          o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)'
          AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)'
        )
      )
    ) AS has_donna
  FROM public.store_offers o
  WHERE o.in_stock IS DISTINCT FROM FALSE
    AND o.current_price > 0
    AND o.product_id IS NOT NULL
  GROUP BY o.product_id
),
fixes AS (
  SELECT
    p.id,
    CASE
      WHEN og.has_uomo AND og.has_donna THEN 'Uomo | Donna'
      WHEN p.gender = 'Donna' AND og.has_uomo AND NOT og.has_donna THEN 'Uomo'
      WHEN p.gender = 'Uomo' AND og.has_donna AND NOT og.has_uomo THEN 'Donna'
    END AS new_gender
  FROM public.products p
  JOIN offer_g og ON og.product_id = p.id
  WHERE (og.has_uomo AND og.has_donna AND p.gender IS DISTINCT FROM 'Uomo | Donna')
     OR (p.gender = 'Donna' AND og.has_uomo AND NOT og.has_donna)
     OR (p.gender = 'Uomo' AND og.has_donna AND NOT og.has_uomo)
)
UPDATE public.products p
SET gender = f.new_gender,
    updated_at = NOW()
FROM fixes f
WHERE p.id = f.id
  AND f.new_gender IS NOT NULL
  AND p.gender IS DISTINCT FROM f.new_gender;

-- 2. Harden preserve_rich_product_metadata() trigger
CREATE OR REPLACE FUNCTION public.preserve_rich_product_metadata()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    old_gal_len int := 0;
    new_gal_len int := 0;
    old_gal_corrupted boolean := false;
    old_img_valid boolean := false;
BEGIN
    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
        old_gal_corrupted := (
            OLD.gallery_images::text LIKE '%|%'
            OR OLD.gallery_images::text ILIKE '%productserve.com%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/h/%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/%\_1/%' ESCAPE '\'
            OR OLD.gallery_images::text ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/images/w_[0-9]+"|placeholder)'
        );
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    IF NOT old_gal_corrupted AND new_gal_len <= 1 AND old_gal_len > new_gal_len THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    old_img_valid := (
        OLD.image_url IS NOT NULL
        AND BTRIM(OLD.image_url) <> ''
        AND OLD.image_url ~* '^https?://'
        AND OLD.image_url !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
        AND OLD.image_url !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
    );

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND old_img_valid THEN
        NEW.image_url := OLD.image_url;
    END IF;

    IF NEW.embedding IS NULL AND OLD.embedding IS NOT NULL THEN
        NEW.embedding := OLD.embedding;
    END IF;

    -- Preserve dual-gender and promote conflicting Uomo/Donna upserts to 'Uomo | Donna'
    IF OLD.gender = 'Uomo | Donna' AND NEW.gender IN ('Uomo', 'Donna', 'Unisex') THEN
        NEW.gender := 'Uomo | Donna';
    ELSIF (OLD.gender = 'Uomo' AND NEW.gender = 'Donna')
       OR (OLD.gender = 'Donna' AND NEW.gender = 'Uomo') THEN
        NEW.gender := 'Uomo | Donna';
    END IF;

    -- Never wipe a known brand with NULL/empty
    IF (NEW.brand IS NULL OR BTRIM(NEW.brand) = '')
       AND OLD.brand IS NOT NULL AND BTRIM(OLD.brand) <> '' THEN
        NEW.brand := OLD.brand;
    END IF;

    -- Never downgrade high-specificity categories back to generic 'gear' / 'pack'
    IF OLD.category IN ('shoes', 'football_boots', 'basketball', 'tennis', 'gps_watch', 'cycling')
       AND NEW.category IN ('gear', 'pack') THEN
        NEW.category := OLD.category;
    END IF;

    IF OLD.updated_at IS NOT NULL
       AND OLD.updated_at >= NOW() - INTERVAL '24 hours'
       AND NEW.canonical_name IS NOT DISTINCT FROM OLD.canonical_name
       AND NEW.brand IS NOT DISTINCT FROM OLD.brand
       AND NEW.category IS NOT DISTINCT FROM OLD.category
       AND NEW.gender IS NOT DISTINCT FROM OLD.gender
       AND NEW.image_url IS NOT DISTINCT FROM OLD.image_url
       AND NEW.gallery_images IS NOT DISTINCT FROM OLD.gallery_images
       AND NEW.embedding IS NOT DISTINCT FROM OLD.embedding
       AND NEW.search_tsv IS NOT DISTINCT FROM OLD.search_tsv
    THEN
        RETURN NULL;
    END IF;

    RETURN NEW;
END;
$function$;

-- 3. Reclassify real footwear trapped in gear/racket -> shoes & Garmin Edge trapped in pack -> cycling
UPDATE public.products p
SET category = 'shoes',
    updated_at = NOW()
WHERE p.category IN ('gear', 'racket')
  AND EXISTS (
    SELECT 1 FROM public.store_offers o
    WHERE o.product_id = p.id
      AND o.in_stock IS DISTINCT FROM FALSE
      AND o.current_price > 0
      AND o.raw_title ~* '\m(scarpe|scarpa|shoes?|sneakers?|chaussures|laufschuhe|prodigio|ultra\s*glide|experience\s*wild|fwd\s*via|cloud\s*6|roger\s*pro|wave\s*lightning|sonicsmash|slam\s*padel)\M'
  )
  AND p.canonical_name !~* '\m(racchett|pala|borsa|sacca|bag|lacci|laces|solett|insole|calz[ae]|sock|ciabatt|slide|sandal|adilette|spray|pulizia|scarpone|scarponi\s+da\s+sci|ski\s+boot|maglia|t[\s-]*shirt|short|pantalon|giacca|jacket|cappello|cap|guant|glove|zaino|fascia)\M';

UPDATE public.products
SET category = 'cycling',
    updated_at = NOW()
WHERE category = 'pack'
  AND canonical_name ~* '\ygarmin\s+edge\s*(?:130|530|540|550|830|840|850|1030|1040|1050|explore)\y'
  AND canonical_name !~* '\y(pellicol|vetro|protezion|custodi|cover|ricambio|alett|supporto|staffa|mount|cavo|caricator)\y';

-- 4. Upgrade search_products_catalog_v5 (100% backward-compatible signature)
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
SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
#variable_conflict use_column
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(result_limit, 100), 1), 240);
  v_branch_limit integer := LEAST(GREATEST(v_limit + 30, 80), 180);
  v_combined_cap integer;
  v_brand text := NULLIF(TRIM(COALESCE(brand_filter, '')), '');
  v_brand_low text := LOWER(COALESCE(v_brand, ''));
  v_brand_variants text[];
  v_brand_tokens text[];
  v_brand_esc text;
  v_brand_cond text;
  v_gender text := NULLIF(LOWER(TRIM(COALESCE(gender_filter, ''))), '');
  v_store text := NULLIF(LOWER(TRIM(COALESCE(store_filter, ''))), '');
  v_sort text := NULLIF(LOWER(TRIM(COALESCE(sort_mode, ''))), '');
  -- Sanitize hyphens to spaces so websearch_to_tsquery NEVER treats "-word" as boolean NOT
  v_fts text := NULLIF(TRIM(regexp_replace(regexp_replace(COALESCE(fts_query, ''), '[-–—]+', ' ', 'g'), '[^a-zA-Z0-9àèéìòùáéíóúöüäçñÀÈÉÌÒÙÁÉÍÓÚÖÜÄÇÑ\s]+', ' ', 'g')), '');
  v_term text;
  v_exb text;
  v_exb_low text;
  v_exb_variants text[];
  v_exb_esc text;
  v_term_idx integer := 0;
  v_tokens text[];
  v_tok text;
  v_non_brand_cnt integer;
  v_use_brand_or boolean;
  v_spec_bonus double precision;
  v_name_conds text[];
  v_union_parts text[] := ARRAY[]::text[];
  v_trgm_parts text[] := ARRAY[]::text[];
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
  v_fts_cap integer;
  v_disc_expr text := 'COALESCE(NULLIF(GREATEST(o.discount_pct, 0), 0), CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END)';
BEGIN
  v_combined_cap := CASE WHEN v_sort IS NULL THEN LEAST(v_limit + 50, 240) ELSE LEAST(v_limit * 2 + 80, 360) END;
  v_fts_cap := CASE WHEN v_store IS NOT NULL THEN 2000 ELSE 600 END;

  v_base_where_no_brand := 'p.category IS DISTINCT FROM ''non_sport''';
  IF exclude_product_ids IS NOT NULL AND array_length(exclude_product_ids, 1) > 0 THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND p.id <> ALL($8)';
  END IF;
  -- Fixed excluded_brands: brand-family exact match + word-boundary fallback ONLY for NULL/empty brand (NO ILIKE '%on%'!)
  IF excluded_brands IS NOT NULL AND array_length(excluded_brands, 1) > 0 THEN
    FOREACH v_exb IN ARRAY excluded_brands LOOP
      v_exb := NULLIF(TRIM(COALESCE(v_exb, '')), '');
      CONTINUE WHEN v_exb IS NULL;
      v_exb_low := LOWER(v_exb);
      v_exb_variants := CASE v_exb_low
        WHEN 'adidas' THEN ARRAY['adidas', 'adidas originals', 'adidas performance', 'adidas sportswear', 'adidas consortium', 'adidas terrex']
        WHEN 'asics' THEN ARRAY['asics', 'asics sportstyle', 'asics tiger']
        WHEN 'nike' THEN ARRAY['nike', 'nike running footwear', 'nike sportswear', 'nike sb', 'nike acg']
        WHEN 'hoka' THEN ARRAY['hoka', 'hoka one one']
        WHEN 'on' THEN ARRAY['on', 'on running']
        WHEN 'jordan' THEN ARRAY['jordan', 'air jordan']
        WHEN 'maison margiela' THEN ARRAY['maison margiela', 'mm6 maison margiela', 'maison margiela mm6']
        WHEN 'therabody' THEN ARRAY['therabody', 'theragun']
        WHEN 'topo athletic' THEN ARRAY['topo athletic', 'topo']
        WHEN 'gorewear' THEN ARRAY['gorewear', 'gore wear']
        WHEN 'x-bionic' THEN ARRAY['x-bionic', 'xbionic', 'x bionic']
        WHEN 'arc''teryx' THEN ARRAY['arc''teryx', 'arcteryx']
        WHEN 'inov-8' THEN ARRAY['inov-8', 'inov8']
        WHEN 'k-way' THEN ARRAY['k-way', 'kway']
        WHEN 'k-swiss' THEN ARRAY['k-swiss', 'kswiss']
        WHEN 'fox' THEN ARRAY['fox', 'fox racing', 'fox head']
        WHEN 'rh+' THEN ARRAY['rh+', 'rh']
        WHEN 'alé' THEN ARRAY['alé', 'ale']
        WHEN 'ale' THEN ARRAY['alé', 'ale']
        WHEN 'völkl' THEN ARRAY['völkl', 'volkl']
        WHEN 'volkl' THEN ARRAY['völkl', 'volkl']
        ELSE ARRAY[v_exb_low]
      END;
      v_exb_esc := regexp_replace(v_exb_low, '([.^$*+?()[\]{}|\\])', '\\\1', 'g');
      IF v_exb_low = 'jordan' THEN
        v_base_where_no_brand := v_base_where_no_brand || format(
          ' AND NOT (LOWER(COALESCE(p.brand, '''')) = ANY(%L::text[]) OR (LOWER(COALESCE(p.brand, '''')) = ''nike'' AND p.canonical_name ~* ''\mjordan\M'') OR (TRIM(COALESCE(p.brand, '''')) = '''' AND p.canonical_name ~* ''\mjordan\M''))',
          v_exb_variants
        );
      ELSIF length(v_exb_low) <= 2 THEN
        v_base_where_no_brand := v_base_where_no_brand || format(
          ' AND NOT (LOWER(COALESCE(p.brand, '''')) = ANY(%L::text[]) OR (TRIM(COALESCE(p.brand, '''')) = '''' AND p.canonical_name ~* %L))',
          v_exb_variants,
          '^' || v_exb_esc || '\M'
        );
      ELSE
        v_base_where_no_brand := v_base_where_no_brand || format(
          ' AND NOT (LOWER(COALESCE(p.brand, '''')) = ANY(%L::text[]) OR (TRIM(COALESCE(p.brand, '''')) = '''' AND p.canonical_name ~* %L))',
          v_exb_variants,
          '\m' || v_exb_esc || '\M'
        );
      END IF;
    END LOOP;
  END IF;
  IF allowed_categories IS NOT NULL AND array_length(allowed_categories, 1) > 0 THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND p.category = ANY($1)';
  END IF;
  IF blocked_categories IS NOT NULL AND array_length(blocked_categories, 1) > 0 THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND COALESCE(p.category, '''') <> ALL($2)';
  END IF;

  -- Gender filter: broadened p.gender + offer-level gender predicate (title + URL + trailing M/W) applied in ALL pre-cap filters & LATERALs
  IF v_gender = 'donna' THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND (p.gender IS NULL OR TRIM(p.gender) = '''' OR LOWER(p.gender) ~ ''(donna|unisex|women|woman|wmns|female|femme|damen)'')';
    v_offer_gender_where := $g$ AND NOT (
      (
        o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M'
        OR o.raw_title ~* '\s+m$'
        OR (
          o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)'
          OR (o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)' AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)')
        )
      )
      AND NOT (
        o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer|unisex)\M'
        OR o.raw_title ~* '\s+w$'
        OR o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen|unisex)(?:/|-|_|\.)'
      )
    )$g$;
  ELSIF v_gender = 'uomo' THEN
    v_base_where_no_brand := v_base_where_no_brand || ' AND (p.gender IS NULL OR TRIM(p.gender) = '''' OR LOWER(p.gender) ~ ''(uomo|unisex|\mmen\M|male|homme|herren)'')';
    v_offer_gender_where := $g$ AND NOT (
      (
        o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M'
        OR o.raw_title ~* '\s+w$'
        OR (
          o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)'
          OR (o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)')
        )
      )
      AND NOT (
        o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre|unisex)\M'
        OR o.raw_title ~* '\s+m$'
        OR o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren|unisex)(?:/|-|_|\.)'
      )
    )$g$;
  END IF;

  v_base_where := v_base_where_no_brand;
  IF v_brand IS NOT NULL THEN
    v_brand_variants := CASE v_brand_low
      WHEN 'adidas' THEN ARRAY['adidas', 'adidas originals', 'adidas performance', 'adidas sportswear', 'adidas consortium', 'adidas terrex']
      WHEN 'asics' THEN ARRAY['asics', 'asics sportstyle', 'asics tiger']
      WHEN 'nike' THEN ARRAY['nike', 'nike running footwear', 'nike sportswear', 'nike sb', 'nike acg']
      WHEN 'hoka' THEN ARRAY['hoka', 'hoka one one']
      WHEN 'on' THEN ARRAY['on', 'on running']
      WHEN 'jordan' THEN ARRAY['jordan', 'air jordan']
      WHEN 'maison margiela' THEN ARRAY['maison margiela', 'mm6 maison margiela', 'maison margiela mm6']
      WHEN 'therabody' THEN ARRAY['therabody', 'theragun']
      WHEN 'topo athletic' THEN ARRAY['topo athletic', 'topo']
      WHEN 'gorewear' THEN ARRAY['gorewear', 'gore wear']
      WHEN 'x-bionic' THEN ARRAY['x-bionic', 'xbionic', 'x bionic']
      WHEN 'arc''teryx' THEN ARRAY['arc''teryx', 'arcteryx']
      WHEN 'inov-8' THEN ARRAY['inov-8', 'inov8']
      WHEN 'k-way' THEN ARRAY['k-way', 'kway']
      WHEN 'k-swiss' THEN ARRAY['k-swiss', 'kswiss']
      WHEN 'fox' THEN ARRAY['fox', 'fox racing', 'fox head']
      WHEN 'rh+' THEN ARRAY['rh+', 'rh']
      WHEN 'alé' THEN ARRAY['alé', 'ale']
      WHEN 'ale' THEN ARRAY['alé', 'ale']
      WHEN 'völkl' THEN ARRAY['völkl', 'volkl']
      WHEN 'volkl' THEN ARRAY['völkl', 'volkl']
      ELSE ARRAY[v_brand_low]
    END;
    v_brand_tokens := regexp_split_to_array(v_brand_low, '[^a-z0-9àèéìòùáéíóúöüäçñ]+');
    v_brand_esc := regexp_replace(v_brand_low, '([.^$*+?()[\]{}|\\])', '\\\1', 'g');

    IF v_brand_low = 'jordan' THEN
      v_brand_cond := format(
        '(LOWER(p.brand) = ANY(%L::text[]) OR (LOWER(p.brand) = ''nike'' AND p.canonical_name ~* ''\mjordan\M'') OR (TRIM(COALESCE(p.brand, '''')) = '''' AND p.canonical_name ~* ''\mjordan\M''))',
        v_brand_variants
      );
    ELSIF length(v_brand_low) <= 2 THEN
      v_brand_cond := format(
        '(LOWER(p.brand) = ANY(%L::text[]) OR (TRIM(COALESCE(p.brand, '''')) = '''' AND p.canonical_name ~* %L))',
        v_brand_variants,
        '^' || v_brand_esc || '\M'
      );
    ELSE
      v_brand_cond := format(
        '(LOWER(p.brand) = ANY(%L::text[]) OR (TRIM(COALESCE(p.brand, '''')) = '''' AND p.canonical_name ~* %L))',
        v_brand_variants,
        '\m' || v_brand_esc || '\M'
      );
    END IF;
    v_base_where := v_base_where || ' AND ' || v_brand_cond;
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
    v_offer_where := v_offer_where || ' AND (o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.free_shipping_threshold > 0 AND o.current_price >= o.free_shipping_threshold))';
  END IF;
  IF min_discount_filter IS NOT NULL AND min_discount_filter > 0 THEN
    v_offer_where := v_offer_where || format(' AND (%s >= $6)', v_disc_expr);
  ELSIF COALESCE(on_sale_only, FALSE) THEN
    v_offer_where := v_offer_where || ' AND (COALESCE(GREATEST(o.discount_pct, 0), 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))';
  END IF;

  -- Multi-word color tokens keep internal spaces & match o.raw_title cleanly
  IF color_tokens IS NOT NULL AND array_length(color_tokens, 1) > 0 AND COALESCE(require_color, FALSE) THEN
    SELECT ARRAY(
      SELECT TRIM(regexp_replace(LOWER(TRIM(ct)), '[^a-z0-9àèéìòùáéíóúöüäçñ\s]+', ' ', 'g'))
      FROM unnest(color_tokens) AS ct
      WHERE length(TRIM(COALESCE(ct, ''))) >= 2
    ) INTO v_clean_ctoks;
    SELECT ARRAY(
      SELECT regexp_replace(ct, '\s+', '\\s+', 'g')
      FROM unnest(v_clean_ctoks) AS ct
      WHERE length(ct) >= 2
    ) INTO v_clean_ctoks;
    IF v_clean_ctoks IS NOT NULL AND array_length(v_clean_ctoks, 1) > 0 THEN
      v_color_re := '\m(' || array_to_string(v_clean_ctoks, '|') || ')\M';
      v_color_cond := format('(o.raw_title ~* %L)', v_color_re);
    END IF;
  END IF;

  IF v_sort = 'price_asc' THEN
    v_browse_order := 'MIN(o.current_price) ASC, COUNT(DISTINCT o.store_id) DESC';
    v_final_order := 'e.min_price ASC NULLS LAST, e.lex_score DESC';
  ELSIF v_sort = 'price_desc' THEN
    v_browse_order := 'MIN(o.current_price) DESC, COUNT(DISTINCT o.store_id) DESC';
    v_final_order := 'e.min_price DESC NULLS LAST, e.lex_score DESC';
  ELSIF v_sort = 'discount_desc' THEN
    v_browse_order := format('MAX(%s) DESC, COUNT(DISTINCT o.store_id) DESC, MIN(o.current_price) ASC', v_disc_expr);
    v_final_order := 'e.max_disc DESC NULLS LAST, e.min_price ASC NULLS LAST';
  ELSE
    v_browse_order := format('COUNT(DISTINCT o.store_id) DESC, LEAST(COUNT(*), 8) DESC, MAX(%s) DESC, MIN(o.current_price) ASC', v_disc_expr);
    v_final_order := '(e.lex_score + LEAST(e.store_cnt * 4.0, 16.0)) DESC, e.store_cnt DESC, e.min_price ASC NULLS LAST';
  END IF;

  IF search_terms IS NOT NULL AND array_length(search_terms, 1) > 0 THEN
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN v_term = '';
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 6;

      -- Keep single-letter model tokens (x, e, r, s, k) in multi-token terms (cielo x 1, fenix e, fast r)
      v_tokens := ARRAY(
        SELECT tok
        FROM unnest(regexp_split_to_array(LOWER(v_term), '[^a-z0-9àèéìòùáéíóúöüäçñ]+')) AS tok
        WHERE length(tok) >= 2 OR tok ~ '^[0-9xersk]$'
        LIMIT 6
      );
      CONTINUE WHEN v_tokens IS NULL OR array_length(v_tokens, 1) IS NULL;

      v_mult := CASE WHEN v_term_idx = 1 THEN 1.08 WHEN v_term_idx <= 3 THEN 1.04 ELSE 1.0 END;
      v_name_conds := ARRAY[]::text[];
      v_non_brand_cnt := 0;
      v_use_brand_or := (v_brand IS NULL AND array_length(v_tokens, 1) = 1);

      FOREACH v_tok IN ARRAY v_tokens LOOP
        IF v_tok ~ '^[0-9]+$' THEN
          v_non_brand_cnt := v_non_brand_cnt + 1;
          v_name_conds := array_append(v_name_conds, format('(p.canonical_name ~* %L OR p.search_tsv @@ to_tsquery(''simple'', %L))', '\m' || v_tok || '\M', v_tok));
        ELSIF v_brand IS NOT NULL AND v_brand_tokens IS NOT NULL AND v_tok = ANY(v_brand_tokens) THEN
          NULL;
        ELSIF length(v_tok) <= 2 THEN
          v_non_brand_cnt := v_non_brand_cnt + 1;
          v_name_conds := array_append(v_name_conds, format('(p.canonical_name ~* %L OR p.search_tsv @@ to_tsquery(''simple'', %L))', '\m' || v_tok || '\M', v_tok));
        ELSE
          v_non_brand_cnt := v_non_brand_cnt + 1;
          IF v_use_brand_or THEN
            v_name_conds := array_append(
              v_name_conds,
              format('(p.canonical_name ILIKE %L OR p.brand ILIKE %L OR p.search_tsv @@ plainto_tsquery(''simple'', %L) OR p.search_tsv @@ plainto_tsquery(''italian'', %L))', '%' || v_tok || '%', '%' || v_tok || '%', v_tok, v_tok)
            );
          ELSE
            v_name_conds := array_append(
              v_name_conds,
              format('(p.canonical_name ILIKE %L OR p.search_tsv @@ plainto_tsquery(''simple'', %L) OR p.search_tsv @@ plainto_tsquery(''italian'', %L))', '%' || v_tok || '%', v_tok, v_tok)
            );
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
          '(SELECT p.id AS pid, (%s * (CASE WHEN LOWER(p.canonical_name) = %L THEN 90.0 WHEN p.canonical_name ILIKE %L THEN 65.0 ELSE 45.0 END + %s + similarity(LOWER(p.canonical_name), %L) * 25.0))::double precision AS lex_score FROM public.products p WHERE %s AND %s AND EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = p.id AND %s%s%s) ORDER BY lex_score DESC LIMIT %s)',
          v_mult,
          LOWER(v_term),
          '%' || v_term || '%',
          v_spec_bonus,
          LOWER(v_term),
          v_base_where,
          array_to_string(v_name_conds, ' AND '),
          v_offer_where,
          v_offer_gender_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_branch_limit
        )
      );
    END LOOP;
  END IF;

  -- FTS branch: matches BOTH 'simple' and 'italian' configs; fixed store-first ORDER BY lex_score DESC!
  IF v_fts IS NOT NULL AND length(v_fts) >= 2 THEN
    IF v_store IS NOT NULL THEN
      v_union_parts := array_append(
        v_union_parts,
        format(
          '(SELECT p.id AS pid, MAX(34.0 + GREATEST(ts_rank_cd(p.search_tsv, websearch_to_tsquery(''simple'', %L)), ts_rank_cd(p.search_tsv, websearch_to_tsquery(''italian'', %L))) * 85.0)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s%s AND %s AND p.search_tsv IS NOT NULL AND (p.search_tsv @@ websearch_to_tsquery(''simple'', %L) OR p.search_tsv @@ websearch_to_tsquery(''italian'', %L))%s GROUP BY p.id ORDER BY lex_score DESC LIMIT %s)',
          v_fts,
          v_fts,
          v_offer_where,
          v_offer_gender_where,
          v_base_where,
          v_fts,
          v_fts,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_branch_limit
        )
      );
    ELSE
      v_union_parts := array_append(
        v_union_parts,
        format(
          '(SELECT f.id AS pid, f.lex_score FROM (SELECT p.id, (34.0 + GREATEST(ts_rank_cd(p.search_tsv, websearch_to_tsquery(''simple'', %L)), ts_rank_cd(p.search_tsv, websearch_to_tsquery(''italian'', %L))) * 85.0)::double precision AS lex_score FROM public.products p WHERE p.search_tsv IS NOT NULL AND %s AND (p.search_tsv @@ websearch_to_tsquery(''simple'', %L) OR p.search_tsv @@ websearch_to_tsquery(''italian'', %L)) ORDER BY 2 DESC LIMIT %s) f WHERE EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = f.id AND %s%s%s) ORDER BY f.lex_score DESC LIMIT %s)',
          v_fts,
          v_fts,
          v_base_where,
          v_fts,
          v_fts,
          v_fts_cap,
          v_offer_where,
          v_offer_gender_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_branch_limit
        )
      );
    END IF;
  END IF;

  IF array_length(v_union_parts, 1) IS NULL THEN
    IF v_brand IS NOT NULL THEN
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 6.0, 24.0) + LEAST(COALESCE(MAX(%s), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s%s AND %s%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_disc_expr,
          v_offer_where,
          v_offer_gender_where,
          v_base_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 25, 190)
        )
      ];
    ELSIF v_sort = 'price_asc' THEN
      v_union_parts := ARRAY[
        format(
          '(SELECT s.pid, (20.0 + LEAST(COUNT(DISTINCT s.store_id) * 6.0, 24.0) + LEAST(COALESCE(MAX(s.disc), 0), 40.0) * 0.30)::double precision AS lex_score FROM (SELECT o.product_id AS pid, o.current_price, o.store_id, %s AS disc FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s%s AND %s%s ORDER BY o.current_price ASC LIMIT 1200) s GROUP BY s.pid ORDER BY MIN(s.current_price) ASC, COUNT(DISTINCT s.store_id) DESC LIMIT %s)',
          v_disc_expr,
          v_offer_where,
          v_offer_gender_where,
          v_base_where_no_brand,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          LEAST(v_limit + 25, 190)
        )
      ];
    ELSE
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 6.0, 24.0) + LEAST(COALESCE(MAX(%s), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s%s AND %s%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_disc_expr,
          v_offer_where,
          v_offer_gender_where,
          v_base_where_no_brand,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 25, 190)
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
          MAX(%s) AS max_disc,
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
    v_disc_expr,
    v_offer_where,
    v_offer_gender_where,
    CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
    v_final_order,
    v_limit
  );

  RETURN QUERY EXECUTE v_sql
    USING allowed_categories, blocked_categories, max_price_filter, min_price_filter, size_candidates, min_discount_filter, excluded_stores, exclude_product_ids;

  -- Bounded pg_trgm word_similarity typo recovery up to 6 terms
  IF NOT FOUND AND v_term_count > 0 AND v_term_count <= 6 THEN
    PERFORM set_config('pg_trgm.word_similarity_threshold', '0.45', true);
    v_term_idx := 0;
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN length(v_term) < 4;
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 4;

      v_trgm_parts := array_append(
        v_trgm_parts,
        format(
          '(SELECT t.id AS pid, t.lex_score FROM (SELECT p.id, (35.0 + word_similarity(%L, LOWER(p.canonical_name)) * 85.0)::double precision AS lex_score FROM public.products p WHERE %s AND %L <%% LOWER(p.canonical_name) ORDER BY 2 DESC LIMIT 320) t WHERE EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = t.id AND %s%s%s) ORDER BY t.lex_score DESC LIMIT %s)',
          LOWER(v_term),
          v_base_where,
          LOWER(v_term),
          v_offer_where,
          v_offer_gender_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          LEAST(v_limit + 25, 120)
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
              MAX(%s) AS max_disc,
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
        v_disc_expr,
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

-- 5. Upgrade match_products_semantic_v3 (100% backward-compatible signature)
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
  v_brand_variants text[];
  v_brand_esc text;
  v_exb_all_variants text[] := ARRAY[]::text[];
  v_exb_null_regex text[] := ARRAY[]::text[];
  v_exb text;
  v_exb_low text;
  v_exb_v text[];
  v_exb_esc text;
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
  v_ef integer := CASE WHEN v_has_prod_filters OR v_has_offer_filters THEN 400 ELSE 200 END;
  v_fp_cap integer := CASE WHEN v_has_offer_filters THEN LEAST(GREATEST(v_limit * 4, 240), 320) ELSE LEAST(v_limit * 2, 120) END;
BEGIN
  IF v_brand IS NOT NULL THEN
    v_brand_variants := CASE v_brand_low
      WHEN 'adidas' THEN ARRAY['adidas', 'adidas originals', 'adidas performance', 'adidas sportswear', 'adidas consortium', 'adidas terrex']
      WHEN 'asics' THEN ARRAY['asics', 'asics sportstyle', 'asics tiger']
      WHEN 'nike' THEN ARRAY['nike', 'nike running footwear', 'nike sportswear', 'nike sb', 'nike acg']
      WHEN 'hoka' THEN ARRAY['hoka', 'hoka one one']
      WHEN 'on' THEN ARRAY['on', 'on running']
      WHEN 'jordan' THEN ARRAY['jordan', 'air jordan']
      WHEN 'maison margiela' THEN ARRAY['maison margiela', 'mm6 maison margiela', 'maison margiela mm6']
      WHEN 'therabody' THEN ARRAY['therabody', 'theragun']
      WHEN 'topo athletic' THEN ARRAY['topo athletic', 'topo']
      WHEN 'gorewear' THEN ARRAY['gorewear', 'gore wear']
      WHEN 'x-bionic' THEN ARRAY['x-bionic', 'xbionic', 'x bionic']
      WHEN 'arc''teryx' THEN ARRAY['arc''teryx', 'arcteryx']
      WHEN 'inov-8' THEN ARRAY['inov-8', 'inov8']
      WHEN 'k-way' THEN ARRAY['k-way', 'kway']
      WHEN 'k-swiss' THEN ARRAY['k-swiss', 'kswiss']
      WHEN 'fox' THEN ARRAY['fox', 'fox racing', 'fox head']
      WHEN 'rh+' THEN ARRAY['rh+', 'rh']
      WHEN 'alé' THEN ARRAY['alé', 'ale']
      WHEN 'ale' THEN ARRAY['alé', 'ale']
      WHEN 'völkl' THEN ARRAY['völkl', 'volkl']
      WHEN 'volkl' THEN ARRAY['völkl', 'volkl']
      ELSE ARRAY[v_brand_low]
    END;
    v_brand_esc := regexp_replace(v_brand_low, '([.^$*+?()[\]{}|\\])', '\\\1', 'g');
  END IF;

  -- Precompute excluded_brands variants (NO substring ILIKE '%on%'!)
  IF excluded_brands IS NOT NULL AND array_length(excluded_brands, 1) > 0 THEN
    FOREACH v_exb IN ARRAY excluded_brands LOOP
      v_exb := NULLIF(TRIM(COALESCE(v_exb, '')), '');
      CONTINUE WHEN v_exb IS NULL;
      v_exb_low := LOWER(v_exb);
      v_exb_v := CASE v_exb_low
        WHEN 'adidas' THEN ARRAY['adidas', 'adidas originals', 'adidas performance', 'adidas sportswear', 'adidas consortium', 'adidas terrex']
        WHEN 'asics' THEN ARRAY['asics', 'asics sportstyle', 'asics tiger']
        WHEN 'nike' THEN ARRAY['nike', 'nike running footwear', 'nike sportswear', 'nike sb', 'nike acg']
        WHEN 'hoka' THEN ARRAY['hoka', 'hoka one one']
        WHEN 'on' THEN ARRAY['on', 'on running']
        WHEN 'jordan' THEN ARRAY['jordan', 'air jordan']
        WHEN 'maison margiela' THEN ARRAY['maison margiela', 'mm6 maison margiela', 'maison margiela mm6']
        WHEN 'therabody' THEN ARRAY['therabody', 'theragun']
        WHEN 'topo athletic' THEN ARRAY['topo athletic', 'topo']
        WHEN 'gorewear' THEN ARRAY['gorewear', 'gore wear']
        WHEN 'x-bionic' THEN ARRAY['x-bionic', 'xbionic', 'x bionic']
        WHEN 'arc''teryx' THEN ARRAY['arc''teryx', 'arcteryx']
        WHEN 'inov-8' THEN ARRAY['inov-8', 'inov8']
        WHEN 'k-way' THEN ARRAY['k-way', 'kway']
        WHEN 'k-swiss' THEN ARRAY['k-swiss', 'kswiss']
        WHEN 'fox' THEN ARRAY['fox', 'fox racing', 'fox head']
        WHEN 'rh+' THEN ARRAY['rh+', 'rh']
        WHEN 'alé' THEN ARRAY['alé', 'ale']
        WHEN 'ale' THEN ARRAY['alé', 'ale']
        WHEN 'völkl' THEN ARRAY['völkl', 'volkl']
        WHEN 'volkl' THEN ARRAY['völkl', 'volkl']
        ELSE ARRAY[v_exb_low]
      END;
      v_exb_all_variants := v_exb_all_variants || v_exb_v;
      v_exb_esc := regexp_replace(v_exb_low, '([.^$*+?()[\]{}|\\])', '\\\1', 'g');
      IF length(v_exb_low) <= 2 THEN
        v_exb_null_regex := array_append(v_exb_null_regex, '^' || v_exb_esc || '\M');
      ELSE
        v_exb_null_regex := array_append(v_exb_null_regex, '\m' || v_exb_esc || '\M');
      END IF;
    END LOOP;
  END IF;

  -- Fast exact store-filtered semantic path (with offer-level gender inside store_pids!)
  IF v_store IS NOT NULL THEN
    RETURN QUERY
    WITH store_pids AS (
      SELECT DISTINCT o.product_id
      FROM public.store_offers o
      WHERE o.product_id IS NOT NULL
        AND o.current_price > 0
        AND o.in_stock IS DISTINCT FROM FALSE
        AND (LOWER(o.store_id) = v_store OR LOWER(o.store_name) LIKE ('%' || v_store || '%'))
        AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
        AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
        AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
        AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.free_shipping_threshold > 0 AND o.current_price >= o.free_shipping_threshold))
        AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(NULLIF(GREATEST(o.discount_pct, 0), 0), CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
        AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(GREATEST(o.discount_pct, 0), 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
        AND (
          v_gender IS NULL
          OR (v_gender = 'uomo' AND NOT (
            (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M' OR o.raw_title ~* '\s+w$' OR (o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)')))
            AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre|unisex)\M' OR o.raw_title ~* '\s+m$' OR o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren|unisex)(?:/|-|_|\.)')
          ))
          OR (v_gender = 'donna' AND NOT (
            (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M' OR o.raw_title ~* '\s+m$' OR (o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)' AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)')))
            AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer|unisex)\M' OR o.raw_title ~* '\s+w$' OR o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen|unisex)(?:/|-|_|\.)')
          ))
        )
    ),
    scored AS (
      SELECT
        p.id, p.canonical_name, p.brand, p.category, p.gender, p.image_url, p.gallery_images,
        (1 - (p.embedding <=> v_q_half))::double precision AS sim
      FROM store_pids sp
      JOIN public.products p ON p.id = sp.product_id
      WHERE p.embedding IS NOT NULL
        AND p.category IS DISTINCT FROM 'non_sport'
        AND (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR p.id <> ALL(exclude_product_ids))
        AND (
          v_brand IS NULL
          OR LOWER(p.brand) = ANY(v_brand_variants)
          OR (v_brand_low = 'jordan' AND LOWER(p.brand) = 'nike' AND p.canonical_name ~* '\mjordan\M')
          OR (TRIM(COALESCE(p.brand, '')) = '' AND length(v_brand_low) >= 3 AND p.canonical_name ~* ('\m' || v_brand_esc || '\M'))
          OR (TRIM(COALESCE(p.brand, '')) = '' AND length(v_brand_low) <= 2 AND p.canonical_name ~* ('^' || v_brand_esc || '\M'))
        )
        AND (
          array_length(v_exb_all_variants, 1) IS NULL
          OR NOT (
            LOWER(COALESCE(p.brand, '')) = ANY(v_exb_all_variants)
            OR (TRIM(COALESCE(p.brand, '')) = '' AND array_length(v_exb_null_regex, 1) IS NOT NULL AND p.canonical_name ~* ('(' || array_to_string(v_exb_null_regex, '|') || ')'))
          )
        )
        AND (allowed_categories IS NULL OR array_length(allowed_categories, 1) IS NULL OR p.category = ANY(allowed_categories))
        AND (blocked_categories IS NULL OR array_length(blocked_categories, 1) IS NULL OR COALESCE(p.category, '') <> ALL(blocked_categories))
        AND (
          v_gender IS NULL
          OR (v_gender = 'donna' AND (p.gender IS NULL OR TRIM(p.gender) = '' OR LOWER(p.gender) ~ '(donna|unisex|women|woman|wmns|female|femme|damen)'))
          OR (v_gender = 'uomo' AND (p.gender IS NULL OR TRIM(p.gender) = '' OR LOWER(p.gender) ~ '(uomo|unisex|\mmen\M|male|homme|herren)'))
        )
        AND (1 - (p.embedding <=> v_q_half)) >= match_threshold
      ORDER BY sim DESC
      LIMIT v_limit
    )
    SELECT
      fp.id, fp.canonical_name, fp.brand, fp.category, fp.gender, fp.image_url, fp.gallery_images,
      fp.sim AS similarity, agg.offers_json AS offers
    FROM scored fp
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
        AND (LOWER(o.store_id) = v_store OR LOWER(o.store_name) LIKE ('%' || v_store || '%'))
        AND (
          v_gender IS NULL
          OR (v_gender = 'uomo' AND NOT (
            (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M' OR o.raw_title ~* '\s+w$' OR (o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)')))
            AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre|unisex)\M' OR o.raw_title ~* '\s+m$' OR o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren|unisex)(?:/|-|_|\.)')
          ))
          OR (v_gender = 'donna' AND NOT (
            (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M' OR o.raw_title ~* '\s+m$' OR (o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)' AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)')))
            AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer|unisex)\M' OR o.raw_title ~* '\s+w$' OR o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen|unisex)(?:/|-|_|\.)')
          ))
        )
        AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
        AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
        AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
        AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.free_shipping_threshold > 0 AND o.current_price >= o.free_shipping_threshold))
        AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(NULLIF(GREATEST(o.discount_pct, 0), 0), CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
        AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(GREATEST(o.discount_pct, 0), 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
    ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
    ORDER BY fp.sim DESC
    LIMIT v_limit;
    RETURN;
  END IF;

  IF v_brand IS NOT NULL THEN
    RETURN QUERY
    WITH brand_candidates AS (
      SELECT
        p.id, p.canonical_name, p.brand, p.category, p.gender, p.image_url, p.gallery_images,
        (1 - (p.embedding <=> v_q_half))::double precision AS sim
      FROM public.products p
      WHERE (
          LOWER(p.brand) = ANY(v_brand_variants)
          OR (v_brand_low = 'jordan' AND LOWER(p.brand) = 'nike' AND p.canonical_name ~* '\mjordan\M')
          OR (TRIM(COALESCE(p.brand, '')) = '' AND length(v_brand_low) >= 3 AND p.canonical_name ~* ('\m' || v_brand_esc || '\M'))
          OR (TRIM(COALESCE(p.brand, '')) = '' AND length(v_brand_low) <= 2 AND p.canonical_name ~* ('^' || v_brand_esc || '\M'))
        )
        AND p.embedding IS NOT NULL
        AND p.category IS DISTINCT FROM 'non_sport'
        AND (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR p.id <> ALL(exclude_product_ids))
        AND (allowed_categories IS NULL OR array_length(allowed_categories, 1) IS NULL OR p.category = ANY(allowed_categories))
        AND (blocked_categories IS NULL OR array_length(blocked_categories, 1) IS NULL OR COALESCE(p.category, '') <> ALL(blocked_categories))
        AND (
          v_gender IS NULL
          OR (v_gender = 'donna' AND (p.gender IS NULL OR TRIM(p.gender) = '' OR LOWER(p.gender) ~ '(donna|unisex|women|woman|wmns|female|femme|damen)'))
          OR (v_gender = 'uomo' AND (p.gender IS NULL OR TRIM(p.gender) = '' OR LOWER(p.gender) ~ '(uomo|unisex|\mmen\M|male|homme|herren)'))
        )
        AND (1 - (p.embedding <=> v_q_half)) >= match_threshold
        AND EXISTS (
          SELECT 1 FROM public.store_offers o
          WHERE o.product_id = p.id
            AND o.current_price > 0
            AND o.in_stock IS DISTINCT FROM FALSE
            AND (
              v_gender IS NULL
              OR (v_gender = 'uomo' AND NOT (
                (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M' OR o.raw_title ~* '\s+w$' OR (o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)')))
                AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre|unisex)\M' OR o.raw_title ~* '\s+m$' OR o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren|unisex)(?:/|-|_|\.)')
              ))
              OR (v_gender = 'donna' AND NOT (
                (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M' OR o.raw_title ~* '\s+m$' OR (o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)' AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)')))
                AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer|unisex)\M' OR o.raw_title ~* '\s+w$' OR o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen|unisex)(?:/|-|_|\.)')
              ))
            )
            AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
            AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
            AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
            AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
            AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.free_shipping_threshold > 0 AND o.current_price >= o.free_shipping_threshold))
            AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(NULLIF(GREATEST(o.discount_pct, 0), 0), CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
            AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(GREATEST(o.discount_pct, 0), 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
        )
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
        AND (
          v_gender IS NULL
          OR (v_gender = 'uomo' AND NOT (
            (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M' OR o.raw_title ~* '\s+w$' OR (o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)')))
            AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre|unisex)\M' OR o.raw_title ~* '\s+m$' OR o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren|unisex)(?:/|-|_|\.)')
          ))
          OR (v_gender = 'donna' AND NOT (
            (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M' OR o.raw_title ~* '\s+m$' OR (o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)' AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)')))
            AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer|unisex)\M' OR o.raw_title ~* '\s+w$' OR o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen|unisex)(?:/|-|_|\.)')
          ))
        )
        AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
        AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
        AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
        AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.free_shipping_threshold > 0 AND o.current_price >= o.free_shipping_threshold))
        AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(NULLIF(GREATEST(o.discount_pct, 0), 0), CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
        AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(GREATEST(o.discount_pct, 0), 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
    ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
    ORDER BY fp.sim DESC
    LIMIT v_limit;
    RETURN;
  END IF;

  -- Brandless HNSW path with pgvector 0.8 iterative scan so filtered queries never starve!
  PERFORM set_config('hnsw.iterative_scan', 'relaxed_order', true);
  PERFORM set_config('hnsw.max_scan_tuples', '4000', true);
  PERFORM set_config('hnsw.ef_search', v_ef::text, true);

  RETURN QUERY
  WITH filtered_ann AS (
    SELECT
      p.id, p.canonical_name, p.brand, p.category, p.gender, p.image_url, p.gallery_images,
      (1 - (p.embedding <=> v_q_half))::double precision AS sim
    FROM public.products p
    WHERE p.embedding IS NOT NULL
      AND p.category IS DISTINCT FROM 'non_sport'
      AND (exclude_product_ids IS NULL OR array_length(exclude_product_ids, 1) IS NULL OR p.id <> ALL(exclude_product_ids))
      AND (
        array_length(v_exb_all_variants, 1) IS NULL
        OR NOT (
          LOWER(COALESCE(p.brand, '')) = ANY(v_exb_all_variants)
          OR (TRIM(COALESCE(p.brand, '')) = '' AND array_length(v_exb_null_regex, 1) IS NOT NULL AND p.canonical_name ~* ('(' || array_to_string(v_exb_null_regex, '|') || ')'))
        )
      )
      AND (allowed_categories IS NULL OR array_length(allowed_categories, 1) IS NULL OR p.category = ANY(allowed_categories))
      AND (blocked_categories IS NULL OR array_length(blocked_categories, 1) IS NULL OR COALESCE(p.category, '') <> ALL(blocked_categories))
      AND (
        v_gender IS NULL
        OR (v_gender = 'donna' AND (p.gender IS NULL OR TRIM(p.gender) = '' OR LOWER(p.gender) ~ '(donna|unisex|women|woman|wmns|female|femme|damen)'))
        OR (v_gender = 'uomo' AND (p.gender IS NULL OR TRIM(p.gender) = '' OR LOWER(p.gender) ~ '(uomo|unisex|\mmen\M|male|homme|herren)'))
      )
    ORDER BY (binary_quantize(p.embedding)::bit(512)) <~> v_q_bin
    LIMIT v_fp_cap
  ),
  filtered_products AS (
    SELECT
      c.id, c.canonical_name, c.brand, c.category, c.gender, c.image_url, c.gallery_images, c.sim
    FROM filtered_ann c
    WHERE c.sim >= match_threshold
    ORDER BY c.sim DESC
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
      AND (
        v_gender IS NULL
        OR (v_gender = 'uomo' AND NOT (
          (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\M' OR o.raw_title ~* '\s+w$' OR (o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)w(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9])-w(?:/|-|_|\.)')))
          AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre|unisex)\M' OR o.raw_title ~* '\s+m$' OR o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren|unisex)(?:/|-|_|\.)')
        ))
        OR (v_gender = 'donna' AND NOT (
          (o.raw_title ~* '\m(uomo|uomini|men|mens|male|homme|herren|hombre)\M' OR o.raw_title ~* '\s+m$' OR (o.product_url ~* '(?:/|-|_)(?:uomo|men|mens|homme|herren)(?:/|-|_|\.)' OR (o.product_url ~* '(?:/|-|_)m(?:/|-|_|\.)' AND o.product_url !~* '(?:[0-9]|s|xs)-m(?:/|-|_|\.)' AND o.product_url !~* '(?:/|-|_)m-(?:l|xl|xxl)(?:/|-|_|\.)')))
          AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer|unisex)\M' OR o.raw_title ~* '\s+w$' OR o.product_url ~* '(?:/|-|_)(?:donna|women|womens|wmns|femme|damen|unisex)(?:/|-|_|\.)')
        ))
      )
      AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
      AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
      AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
      AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
      AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.free_shipping_threshold > 0 AND o.current_price >= o.free_shipping_threshold))
      AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(NULLIF(GREATEST(o.discount_pct, 0), 0), CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
      AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(GREATEST(o.discount_pct, 0), 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
  ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
  ORDER BY fp.sim DESC
  LIMIT v_limit;
END;
$function$;
