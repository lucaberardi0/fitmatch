-- ============================================================================
-- FitMatch General Invariant Search & Consensus Canonical Naming (2026-12-21)
-- ZERO new indexes — keeps DB well under 500 MB (currently ~485 MB).
-- 1. Harden preserve_rich_product_metadata() trigger so clean canonical_name
--    values are NEVER overwritten by longer colorway/refurbished single-offer upserts.
-- 2. Upgrade search_products_catalog_v5 (100% backward-compatible signature):
--    - Split glued alpha-digit tokens ("pegasus41" -> "pegasus 41", "gt2000" -> "gt 2000")
--    - Fix pg_trgm GIN index usage: '%L <% p.canonical_name' WITHOUT LOWER()
--      (35x speedup: ~1805 ms seq/index-only scan -> ~17-50 ms Bitmap Index Scan on idx_products_name_trgm!)
--    - Adaptive word_similarity threshold (0.38 brand-scoped / 0.42 brandless)
--    - Include 3-char model codes & brand-stripped probes in pg_trgm recovery
-- 3. Statistical consensus cleanup of colorway/condition-polluted canonical_name
--    across all multi-offer clusters (zero hardcoded colorway lists!).
-- ============================================================================

-- 1. Harden preserve_rich_product_metadata() trigger with canonical_name prefix protection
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
    old_cname text;
    new_cname text;
    cname_suffix text;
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

    -- Preserve clean canonical_name against longer colorway/refurbished single-offer overwrites
    -- (while still allowing genuine version-digit additions like "Pegasus Trail" -> "Pegasus Trail 4"
    -- and allowing shorter cleanups like "Asics Superblast 3 Fosforescente" -> "Asics Superblast 3").
    old_cname := BTRIM(COALESCE(OLD.canonical_name, ''));
    new_cname := BTRIM(COALESCE(NEW.canonical_name, ''));
    IF old_cname <> '' AND new_cname <> ''
       AND length(old_cname) >= 6
       AND array_length(regexp_split_to_array(old_cname, '\s+'), 1) >= 2
       AND old_cname !~* '\m(ricondizionat[ao]|second\s*hand)\M'
    THEN
        IF new_cname ~* '\m(ricondizionat[ao]|second\s*hand)\M' THEN
            NEW.canonical_name := OLD.canonical_name;
        ELSIF LOWER(new_cname) LIKE LOWER(old_cname) || ' %' THEN
            cname_suffix := BTRIM(substring(LOWER(new_cname) FROM length(old_cname) + 2));
            IF cname_suffix !~ '^([0-9]+(\.[0-9]+)?|v[0-9]{1,2})$' THEN
                NEW.canonical_name := OLD.canonical_name;
            END IF;
        END IF;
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

-- 2. Upgrade search_products_catalog_v5 (GIN-indexed pg_trgm + glued alpha-digit split)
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
  v_term_norm text;
  v_trgm_probe text;
  v_trgm_probes text[] := ARRAY[]::text[];
  v_trgm_thresh text;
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

      -- General glued alpha-digit boundary splitting ("pegasus41" -> "pegasus 41", "gt2000" -> "gt 2000")
      v_term_norm := regexp_replace(
        regexp_replace(LOWER(v_term), '([a-z]{3,})([0-9]+)', '\1 \2', 'g'),
        '\m([a-z]{2})([0-9]{3,})\M', '\1 \2', 'g'
      );

      -- Keep single-letter model tokens (x, e, r, s, k) in multi-token terms (cielo x 1, fenix e, fast r)
      v_tokens := ARRAY(
        SELECT tok
        FROM unnest(regexp_split_to_array(v_term_norm, '[^a-z0-9àèéìòùáéíóúöüäçñ]+')) AS tok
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
          '(SELECT p.id AS pid, (%s * (CASE WHEN LOWER(p.canonical_name) = %L THEN 90.0 WHEN p.canonical_name ILIKE %L THEN 65.0 ELSE 45.0 END + %s + similarity(p.canonical_name, %L) * 25.0))::double precision AS lex_score FROM public.products p WHERE %s AND %s AND EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = p.id AND %s%s%s) ORDER BY lex_score DESC LIMIT %s)',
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

  -- Fast GIN-indexed pg_trgm word_similarity recovery (uses idx_products_name_trgm WITHOUT LOWER() -> ~17-50ms!)
  -- Handles merged compounds ("zoomfly 6"), split compounds ("cloud monster 3"), short codes ("xt6"), and typos ("superblst 3")
  IF NOT FOUND AND v_term_count > 0 AND v_term_count <= 6 THEN
    v_trgm_thresh := CASE WHEN v_brand IS NOT NULL THEN '0.38' ELSE '0.42' END;
    PERFORM set_config('pg_trgm.word_similarity_threshold', v_trgm_thresh, true);

    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := LOWER(TRIM(COALESCE(v_term, '')));
      CONTINUE WHEN length(v_term) < 3;
      IF NOT (v_term = ANY(v_trgm_probes)) THEN
        v_trgm_probes := array_append(v_trgm_probes, v_term);
      END IF;
      -- Also add brand-stripped suffix when v_brand is active so DB titles omitting brand prefix ("Cloudmonster 3") match cleanly
      IF v_brand IS NOT NULL AND v_term LIKE (v_brand_low || ' %') THEN
        v_trgm_probe := TRIM(substring(v_term FROM length(v_brand_low) + 2));
        IF length(v_trgm_probe) >= 3 AND NOT (v_trgm_probe = ANY(v_trgm_probes)) THEN
          v_trgm_probes := array_append(v_trgm_probes, v_trgm_probe);
        END IF;
      END IF;
      EXIT WHEN array_length(v_trgm_probes, 1) >= 6;
    END LOOP;

    v_term_idx := 0;
    FOREACH v_trgm_probe IN ARRAY v_trgm_probes LOOP
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 5;

      v_trgm_parts := array_append(
        v_trgm_parts,
        format(
          '(SELECT t.id AS pid, t.lex_score FROM (SELECT p.id, (35.0 + word_similarity(%L, p.canonical_name) * 85.0)::double precision AS lex_score FROM public.products p WHERE %s AND %L <%% p.canonical_name ORDER BY 2 DESC LIMIT 320) t WHERE EXISTS (SELECT 1 FROM public.store_offers o WHERE o.product_id = t.id AND %s%s%s) ORDER BY t.lex_score DESC LIMIT %s)',
          v_trgm_probe,
          v_base_where,
          v_trgm_probe,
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

-- 3. Statistical Consensus Cleanup of colorway/condition-polluted canonical_name across multi-offer clusters
-- Preserves any token present in >= 35% of distinct offer titles, OR in the product's own clean id slug,
-- OR a core garment/product-type noun (zero hardcoded colorway dictionaries!).
WITH offer_titles AS (
  SELECT
    o.product_id,
    ARRAY_AGG(DISTINCT LOWER(regexp_replace(o.raw_title, '[^a-zA-Z0-9àèéìòùáéíóúöüäçñ]+', ' ', 'g'))) AS norm_titles
  FROM public.store_offers o
  WHERE o.product_id IS NOT NULL
    AND o.in_stock IS DISTINCT FROM FALSE
    AND o.current_price > 0
    AND o.raw_title IS NOT NULL
  GROUP BY o.product_id
  HAVING COUNT(DISTINCT LOWER(regexp_replace(o.raw_title, '[^a-zA-Z0-9àèéìòùáéíóúöüäçñ]+', ' ', 'g'))) >= 3
),
cleaned AS (
  SELECT
    p.id,
    p.canonical_name AS old_name,
    (
      WITH id_slug AS (
        SELECT ' ' || LOWER(regexp_replace(regexp_replace(p.id, '\s*\[[^\]]+\]\s*', ' ', 'g'), '[^a-zA-Z0-9àèéìòùáéíóúöüäçñ]+', ' ', 'g')) || ' ' AS slug_pad
      ),
      words AS (
        SELECT ord, w,
          (
            SELECT COUNT(*)::float / array_length(ot.norm_titles, 1)
            FROM unnest(ot.norm_titles) AS t
            WHERE (' ' || t || ' ') LIKE ('% ' || LOWER(w) || ' %')
          ) AS ratio,
          (
            (SELECT slug_pad FROM id_slug) LIKE ('% ' || LOWER(w) || ' %')
            OR LOWER(w) ~ '^(tshirt|shirt|shorts?|pantalon[ei]|pantaloncin[oi]|magli[ae]|magliett[ae]|giacc[ae]|jacket|felp[ae]|hoodie|scaldacollo|leggings?|tights?|calzamagli[ae]|calz[ae]|calzin[oi]|socks?|zain[oi]|backpack|borracc(ia|e)|racchett[ae]|occhial[ie]|occhialin[oi]|cappellin[oi]|cappell[oi]|reggisen[oi]|canott[ae]|singlet|guant[oi]|casco|ciabatt[ae]|sandal[oi]|gilet|vest|polo|fascia|cardio|hrm)$'
          ) AS is_protected
        FROM unnest(regexp_split_to_array(BTRIM(p.canonical_name), '\s+')) WITH ORDINALITY AS u(w, ord)
      ),
      last_core AS (
        SELECT COALESCE(MAX(ord) FILTER (WHERE (ratio >= 0.35 OR is_protected) AND LOWER(w) !~ '^(ricondizionat[ao]|second)$'), 2) AS cut_ord
        FROM words
      )
      SELECT string_agg(words.w, ' ' ORDER BY words.ord)
      FROM words, last_core
      WHERE words.ord <= GREATEST(last_core.cut_ord, 2)
    ) AS new_name
  FROM public.products p
  JOIN offer_titles ot ON ot.product_id = p.id
)
UPDATE public.products p
SET canonical_name = c.new_name,
    updated_at = NOW()
FROM cleaned c
WHERE p.id = c.id
  AND c.new_name IS NOT NULL
  AND length(c.new_name) >= 5
  AND c.new_name IS DISTINCT FROM p.canonical_name;
