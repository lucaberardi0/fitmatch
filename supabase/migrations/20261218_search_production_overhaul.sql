-- ============================================================================
-- FitMatch Search Production Overhaul (2026-12-18)
-- 1. Targeted in-place data hygiene (ZERO new indexes — keeps DB under 500 MB)
--    a) Normalize fragmented sub-brands & casing duplicates on products.brand
--    b) Backfill products.brand where NULL from high-confidence name prefixes
--    c) Reclassify real footwear trapped in category = 'gear' -> 'shoes' / 'trail_running'
-- 2. Upgrade search_products_catalog_v5 (100% backward-compatible signature):
--    - Brand-family expansion using LOWER(p.brand) = ANY(v_brand_variants)
--    - Token-exact brand word skip (fixes position() substring bug)
--    - Word-boundary matching for <=2-char model tokens (bw, gt, sc, sl, xt)
--    - Up to 6 search_terms (was 4)
--    - Store-first fast path for FTS (eliminates starvation on store queries!)
--    - Raised FTS pre-offer cap (280 -> 450)
--    - pg_trgm typo recovery up to 4 terms (was <= 2) with 260 pre-offer cap
--    - Reduced store-count score dominance (+4/store max +16 instead of +12 max +48)
-- 3. Upgrade match_products_semantic_v3 (100% backward-compatible signature):
--    - Brand-family expansion + NULL brand fallback
--    - Exact store-filtered semantic fast path (zero starvation on store queries!)
--    - Pre-cap offer existence check for branded+filtered queries (cap 300)
--    - Higher ef_search (400) for filtered brandless semantic queries
-- ============================================================================

-- 1a. Normalize fragmented sub-brands & duplicate casing
UPDATE public.products
SET brand = CASE LOWER(TRIM(brand))
  WHEN 'adidas originals' THEN 'Adidas'
  WHEN 'adidas consortium' THEN 'Adidas'
  WHEN 'adidas performance' THEN 'Adidas'
  WHEN 'adidas sportswear' THEN 'Adidas'
  WHEN 'adidas terrex' THEN 'Adidas'
  WHEN 'asics' THEN 'Asics'
  WHEN 'asics sportstyle' THEN 'Asics'
  WHEN 'asics tiger' THEN 'Asics'
  WHEN 'hoka' THEN 'Hoka'
  WHEN 'hoka one one' THEN 'Hoka'
  WHEN 'nike running footwear' THEN 'Nike'
  WHEN 'nike sportswear' THEN 'Nike'
  WHEN 'nike sb' THEN 'Nike'
  WHEN 'nike acg' THEN 'Nike'
  WHEN 'on running' THEN 'On'
  WHEN 'mm6 maison margiela' THEN 'Maison Margiela'
  WHEN 'maison margiela mm6' THEN 'Maison Margiela'
  WHEN 'carhartt wip' THEN 'Carhartt WIP'
  WHEN 'new era' THEN 'New Era'
  WHEN 'mammut' THEN 'Mammut'
  WHEN 'moon boot' THEN 'Moon Boot'
  WHEN 'levi''s' THEN 'Levi''s'
  WHEN 'ami paris' THEN 'AMI Paris'
  WHEN 'roa' THEN 'ROA'
  WHEN 'twojeys' THEN 'TwoJeys'
  WHEN 'human made' THEN 'Human Made'
  WHEN 'icecream' THEN 'ICECREAM'
  WHEN 'thisisneverthat' THEN 'thisisneverthat'
  ELSE brand
END
WHERE brand IS NOT NULL
  AND LOWER(TRIM(brand)) IN (
    'adidas originals','adidas consortium','adidas performance','adidas sportswear','adidas terrex',
    'asics','asics sportstyle','asics tiger','hoka','hoka one one',
    'nike running footwear','nike sportswear','nike sb','nike acg','on running',
    'mm6 maison margiela','maison margiela mm6',
    'carhartt wip','new era','mammut','moon boot','levi''s',
    'ami paris','roa','twojeys','human made','icecream','thisisneverthat'
  )
  AND brand IS DISTINCT FROM CASE LOWER(TRIM(brand))
    WHEN 'adidas originals' THEN 'Adidas'
    WHEN 'adidas consortium' THEN 'Adidas'
    WHEN 'adidas performance' THEN 'Adidas'
    WHEN 'adidas sportswear' THEN 'Adidas'
    WHEN 'adidas terrex' THEN 'Adidas'
    WHEN 'asics' THEN 'Asics'
    WHEN 'asics sportstyle' THEN 'Asics'
    WHEN 'asics tiger' THEN 'Asics'
    WHEN 'hoka' THEN 'Hoka'
    WHEN 'hoka one one' THEN 'Hoka'
    WHEN 'nike running footwear' THEN 'Nike'
    WHEN 'nike sportswear' THEN 'Nike'
    WHEN 'nike sb' THEN 'Nike'
    WHEN 'nike acg' THEN 'Nike'
    WHEN 'on running' THEN 'On'
    WHEN 'mm6 maison margiela' THEN 'Maison Margiela'
    WHEN 'maison margiela mm6' THEN 'Maison Margiela'
    WHEN 'carhartt wip' THEN 'Carhartt WIP'
    WHEN 'new era' THEN 'New Era'
    WHEN 'mammut' THEN 'Mammut'
    WHEN 'moon boot' THEN 'Moon Boot'
    WHEN 'levi''s' THEN 'Levi''s'
    WHEN 'ami paris' THEN 'AMI Paris'
    WHEN 'roa' THEN 'ROA'
    WHEN 'twojeys' THEN 'TwoJeys'
    WHEN 'human made' THEN 'Human Made'
    WHEN 'icecream' THEN 'ICECREAM'
    WHEN 'thisisneverthat' THEN 'thisisneverthat'
    ELSE brand
  END;

-- 1b. Safe NULL-brand backfill from high-confidence leading brand tokens
-- (excludes ambiguous words like "Scarpa", "On", "Elite", "Head", "Polar")
WITH brand_map(prefix_low, canonical) AS (
  VALUES
    ('the north face', 'The North Face'),
    ('under armour', 'Under Armour'),
    ('new balance', 'New Balance'),
    ('la sportiva', 'La Sportiva'),
    ('black diamond', 'Black Diamond'),
    ('helly hansen', 'Helly Hansen'),
    ('topo athletic', 'Topo Athletic'),
    ('rock experience', 'Rock Experience'),
    ('carhartt wip', 'Carhartt WIP'),
    ('maison margiela', 'Maison Margiela'),
    ('mm6 maison margiela', 'Maison Margiela'),
    ('adidas', 'Adidas'),
    ('nike', 'Nike'),
    ('asics', 'Asics'),
    ('garmin', 'Garmin'),
    ('salomon', 'Salomon'),
    ('hoka', 'Hoka'),
    ('puma', 'Puma'),
    ('brooks', 'Brooks'),
    ('saucony', 'Saucony'),
    ('mizuno', 'Mizuno'),
    ('oakley', 'Oakley'),
    ('patagonia', 'Patagonia'),
    ('columbia', 'Columbia'),
    ('shimano', 'Shimano'),
    ('wilson', 'Wilson'),
    ('babolat', 'Babolat'),
    ('bullpadel', 'Bullpadel'),
    ('suunto', 'Suunto'),
    ('coros', 'Coros'),
    ('compressport', 'Compressport'),
    ('castelli', 'Castelli'),
    ('craft', 'Craft'),
    ('odlo', 'Odlo'),
    ('arena', 'Arena'),
    ('speedo', 'Speedo'),
    ('montura', 'Montura'),
    ('salewa', 'Salewa'),
    ('dynafit', 'Dynafit'),
    ('merrell', 'Merrell'),
    ('altra', 'Altra'),
    ('kiprun', 'Kiprun'),
    ('decathlon', 'Decathlon'),
    ('vans', 'Vans'),
    ('converse', 'Converse'),
    ('reebok', 'Reebok'),
    ('diadora', 'Diadora'),
    ('joma', 'Joma'),
    ('jordan', 'Jordan'),
    ('buff', 'Buff'),
    ('wahoo', 'Wahoo'),
    ('bryton', 'Bryton'),
    ('nnormal', 'Nnormal'),
    ('karpos', 'Karpos'),
    ('osprey', 'Osprey'),
    ('deuter', 'Deuter'),
    ('mammut', 'Mammut'),
    ('millet', 'Millet'),
    ('ortovox', 'Ortovox'),
    ('petzl', 'Petzl'),
    ('tecnica', 'Tecnica'),
    ('aku', 'Aku'),
    ('rossignol', 'Rossignol'),
    ('atomic', 'Atomic'),
    ('burton', 'Burton'),
    ('endura', 'Endura'),
    ('poc', 'Poc'),
    ('abus', 'Abus'),
    ('uvex', 'Uvex'),
    ('shokz', 'Shokz'),
    ('maurten', 'Maurten'),
    ('enervit', 'Enervit'),
    ('compex', 'Compex'),
    ('therabody', 'Therabody'),
    ('specialized', 'Specialized'),
    ('trek', 'Trek'),
    ('cube', 'Cube'),
    ('assos', 'Assos'),
    ('santini', 'Santini'),
    ('sportful', 'Sportful'),
    ('tacx', 'Tacx'),
    ('igpsport', 'iGPSPORT')
),
matches AS (
  SELECT DISTINCT ON (p.id) p.id, bm.canonical
  FROM public.products p
  JOIN brand_map bm
    ON LOWER(p.canonical_name) = bm.prefix_low
    OR LOWER(p.canonical_name) LIKE (bm.prefix_low || ' %')
  WHERE p.brand IS NULL OR TRIM(p.brand) = ''
  ORDER BY p.id, length(bm.prefix_low) DESC
)
UPDATE public.products p
SET brand = m.canonical
FROM matches m
WHERE p.id = m.id;

-- 1c. Reclassify genuine footwear trapped in category = 'gear' (excluding slides/ciabatte/apparel/hardware)
UPDATE public.products p
SET category = CASE
  WHEN LOWER(p.canonical_name) ~ '\m(trail|agravic|speedcross|trabuco|speedgoat|cascadia|hierro|mafate|peregrine|bushido|terrex)\M' THEN 'trail_running'
  ELSE 'shoes'
END
WHERE p.category = 'gear'
  AND EXISTS (
    SELECT 1 FROM public.store_offers o
    WHERE o.product_id = p.id
      AND o.in_stock IS DISTINCT FROM FALSE
      AND o.available_sizes IS NOT NULL
      AND jsonb_typeof(o.available_sizes) = 'array'
      AND (
        SELECT COUNT(*) FROM jsonb_array_elements_text(o.available_sizes) sz
        WHERE sz ~ '^(3[5-9]|4[0-9])(\.5)?$'
      ) >= 2
  )
  AND NOT (
    LOWER(p.canonical_name) ~ '\m(pant|pants|pantalon|short|shorts|tight|tights|legging|jeans|t[\s-]*shirt|maglia|maglietta|felpa|hoodie|giacca|jacket|coat|vest|gilet|casco|helmet|bici|bike|biciclett|telaio|frame|sci|ski|snowboard|scarpon[ei]\s+da\s+sci|attacch|guant|glove|calz[ae]|calzin|sock|zaino|backpack|borsa|bag|racchett|racket|pala|occhial|sunglass|goggle|orolog|watch|cinturin|strap|manubri|sella|coperton|pneumatic|ruot[ae]|pedal|portabic|rull[oi]|muta|costume|pinne|maschera|berretto|cappello|cap|beanie|sciarpa|fascia|hrm|sensore|ciabatt[ae]|slides?|infradito|flip[\s-]*flops?|sandal[oi]|pantofol[ae]|zoccol[oi]|clogs?|adilette|pool|benassi|victori)\M'
  );

-- Also reclassify 1-size genuine BW Army / sneaker rows explicitly labeled as footwear in gear
UPDATE public.products p
SET category = 'shoes'
WHERE p.category = 'gear'
  AND LOWER(p.canonical_name) ~ '\m(bw\s*army|sneakers?|trainers?|scarpe|scarpa|shoes?)\M'
  AND NOT (
    LOWER(p.canonical_name) ~ '\m(pant|pants|pantalon|short|shorts|tight|tights|legging|jeans|t[\s-]*shirt|maglia|maglietta|felpa|hoodie|giacca|jacket|coat|vest|gilet|casco|helmet|bici|bike|sci|ski|guant|glove|calz[ae]|calzin|sock|zaino|backpack|borsa|bag|racchett|racket|occhial|orolog|watch|cinturin|strap|ciabatt[ae]|slides?|infradito|sandal[oi]|pulizia|lacci|laces|solett|insole|spray|kit\s+pulizia|shoe\s*care|cleaner)\M'
  );

-- 2. Upgrade search_products_catalog_v5 (100% backward-compatible signature)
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
  v_branch_limit integer := LEAST(GREATEST(v_limit + 25, 70), 160);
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
  v_fts_cap integer;
BEGIN
  v_combined_cap := CASE WHEN v_sort IS NULL THEN LEAST(v_limit + 45, 220) ELSE LEAST(v_limit * 2 + 50, 300) END;
  v_fts_cap := CASE WHEN v_store IS NOT NULL THEN 2000 ELSE 450 END;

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
    v_brand_variants := CASE v_brand_low
      WHEN 'adidas' THEN ARRAY['adidas', 'adidas originals', 'adidas performance', 'adidas sportswear', 'adidas consortium', 'adidas terrex']
      WHEN 'asics' THEN ARRAY['asics', 'asics sportstyle', 'asics tiger']
      WHEN 'nike' THEN ARRAY['nike', 'nike running footwear', 'nike sportswear', 'nike sb', 'nike acg']
      WHEN 'on' THEN ARRAY['on', 'on running']
      WHEN 'jordan' THEN ARRAY['jordan', 'air jordan']
      WHEN 'maison margiela' THEN ARRAY['maison margiela', 'mm6 maison margiela', 'maison margiela mm6']
      WHEN 'therabody' THEN ARRAY['therabody', 'theragun']
      WHEN 'topo athletic' THEN ARRAY['topo athletic', 'topo']
      WHEN 'alé' THEN ARRAY['alé', 'ale']
      WHEN 'ale' THEN ARRAY['alé', 'ale']
      WHEN 'völkl' THEN ARRAY['völkl', 'volkl']
      WHEN 'volkl' THEN ARRAY['völkl', 'volkl']
      ELSE ARRAY[v_brand_low]
    END;
    v_brand_tokens := regexp_split_to_array(v_brand_low, '[^a-z0-9àèéìòù]+');
    v_brand_esc := regexp_replace(v_brand_low, '([.^$*+?()[\]{}|\\])', '\\\1', 'g');

    IF v_brand_low = 'jordan' THEN
      v_brand_cond := format(
        '(LOWER(p.brand) = ANY(%L::text[]) OR (LOWER(p.brand) = ''nike'' AND p.canonical_name ~* ''\mjordan\M'') OR (p.brand IS NULL AND p.canonical_name ~* ''\mjordan\M''))',
        v_brand_variants
      );
    ELSIF length(v_brand_low) <= 2 THEN
      v_brand_cond := format(
        '(LOWER(p.brand) = ANY(%L::text[]) OR (p.brand IS NULL AND p.canonical_name ~* %L))',
        v_brand_variants,
        '^' || v_brand_esc || '\M'
      );
    ELSE
      v_brand_cond := format(
        '(LOWER(p.brand) = ANY(%L::text[]) OR (p.brand IS NULL AND p.canonical_name ~* %L))',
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
    v_offer_where := v_offer_where || ' AND (o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.current_price >= o.free_shipping_threshold))';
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
    -- Moderate store-count bonus (+4/store, cap +16) so exact matches beat partial multi-store items
    v_final_order := '(e.lex_score + LEAST(e.store_cnt * 4.0, 16.0)) DESC, e.store_cnt DESC, e.min_price ASC NULLS LAST';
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
          v_name_conds := array_append(v_name_conds, format('(p.canonical_name ~* %L OR p.search_tsv @@ to_tsquery(''simple'', %L))', '\m' || v_tok || '\M', v_tok));
        ELSIF v_brand IS NOT NULL AND v_brand_tokens IS NOT NULL AND v_tok = ANY(v_brand_tokens) THEN
          NULL;
        ELSIF length(v_tok) <= 2 THEN
          -- Word-boundary matching for 2-char model tokens (bw, gt, sc, sl, xt, mm)
          v_non_brand_cnt := v_non_brand_cnt + 1;
          v_name_conds := array_append(v_name_conds, format('(p.canonical_name ~* %L OR p.search_tsv @@ to_tsquery(''simple'', %L))', '\m' || v_tok || '\M', v_tok));
        ELSE
          v_non_brand_cnt := v_non_brand_cnt + 1;
          IF v_use_brand_or THEN
            v_name_conds := array_append(v_name_conds, format('(p.canonical_name ILIKE %L OR p.brand ILIKE %L)', '%' || v_tok || '%', '%' || v_tok || '%'));
          ELSE
            v_name_conds := array_append(v_name_conds, format('(p.canonical_name ILIKE %L OR p.search_tsv @@ plainto_tsquery(''simple'', %L))', '%' || v_tok || '%', v_tok));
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

  -- FTS branch: store-first scan when v_store is specified (zero starvation!), else bounded GIN scan
  IF v_fts IS NOT NULL AND length(v_fts) >= 2 THEN
    IF v_store IS NOT NULL THEN
      v_union_parts := array_append(
        v_union_parts,
        format(
          '(SELECT DISTINCT ON (p.id) p.id AS pid, (34.0 + ts_rank_cd(p.search_tsv, websearch_to_tsquery(''simple'', %L)) * 85.0)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s AND p.search_tsv IS NOT NULL AND p.search_tsv @@ websearch_to_tsquery(''simple'', %L)%s ORDER BY p.id, lex_score DESC LIMIT %s)',
          v_fts,
          v_offer_where,
          v_base_where,
          v_fts,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_branch_limit
        )
      );
    ELSE
      v_union_parts := array_append(
        v_union_parts,
        format(
          '(SELECT f.id AS pid, f.lex_score FROM (SELECT p.id, (34.0 + ts_rank_cd(p.search_tsv, websearch_to_tsquery(''simple'', %L)) * 85.0)::double precision AS lex_score FROM public.products p WHERE p.search_tsv IS NOT NULL AND %s AND p.search_tsv @@ websearch_to_tsquery(''simple'', %L) ORDER BY 2 DESC LIMIT %s) f WHERE EXISTS (SELECT 1 FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id = f.id AND %s%s) LIMIT %s)',
          v_fts,
          v_base_where,
          v_fts,
          v_fts_cap,
          v_offer_where,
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
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 6.0, 24.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
          v_base_where,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          v_browse_order,
          LEAST(v_limit + 25, 190)
        )
      ];
    ELSIF v_sort = 'price_asc' THEN
      v_union_parts := ARRAY[
        format(
          '(SELECT s.pid, (20.0 + LEAST(COUNT(DISTINCT s.store_id) * 6.0, 24.0) + LEAST(COALESCE(MAX(s.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM (SELECT o.product_id AS pid, o.current_price, o.store_id, o.discount_pct FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s%s ORDER BY o.current_price ASC LIMIT 600) s GROUP BY s.pid ORDER BY MIN(s.current_price) ASC, COUNT(DISTINCT s.store_id) DESC LIMIT %s)',
          v_offer_where,
          v_base_where_no_brand,
          CASE WHEN v_color_cond IS NOT NULL THEN ' AND ' || v_color_cond ELSE '' END,
          LEAST(v_limit + 25, 190)
        )
      ];
    ELSE
      v_union_parts := ARRAY[
        format(
          '(SELECT o.product_id AS pid, (20.0 + LEAST(COUNT(DISTINCT o.store_id) * 6.0, 24.0) + LEAST(COALESCE(MAX(o.discount_pct), 0), 40.0) * 0.30)::double precision AS lex_score FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id IS NOT NULL AND %s AND %s%s GROUP BY o.product_id ORDER BY %s LIMIT %s)',
          v_offer_where,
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

  -- Bounded pg_trgm typo recovery up to 4 terms (e.g. "Adidas bw army devon")
  IF NOT FOUND AND v_term_count > 0 AND v_term_count <= 4 THEN
    PERFORM set_config('pg_trgm.similarity_threshold', '0.35', true);
    v_term_idx := 0;
    FOREACH v_term IN ARRAY search_terms LOOP
      v_term := TRIM(COALESCE(v_term, ''));
      CONTINUE WHEN length(v_term) < 4;
      v_term_idx := v_term_idx + 1;
      EXIT WHEN v_term_idx > 3;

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
          '(SELECT t.id AS pid, t.lex_score FROM (SELECT p.id, (35.0 + similarity(LOWER(p.canonical_name), %L) * 85.0)::double precision AS lex_score FROM public.products p WHERE %s AND p.canonical_name %% %L%s ORDER BY 2 DESC LIMIT 260) t WHERE EXISTS (SELECT 1 FROM public.store_offers o JOIN public.products p ON p.id = o.product_id WHERE o.product_id = t.id AND %s%s) LIMIT %s)',
          LOWER(v_term),
          v_base_where,
          v_term,
          CASE WHEN array_length(v_trgm_digit_conds, 1) > 0 THEN ' AND ' || array_to_string(v_trgm_digit_conds, ' AND ') ELSE '' END,
          v_offer_where,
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

-- 3. Upgrade match_products_semantic_v3 (100% backward-compatible signature)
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
  v_ef integer := CASE WHEN v_has_prod_filters OR v_has_offer_filters THEN 400 ELSE 180 END;
  v_fp_cap integer := CASE WHEN v_has_offer_filters THEN LEAST(GREATEST(v_limit * 4, 240), 300) ELSE LEAST(v_limit * 2, 100) END;
BEGIN
  IF v_brand IS NOT NULL THEN
    v_brand_variants := CASE v_brand_low
      WHEN 'adidas' THEN ARRAY['adidas', 'adidas originals', 'adidas performance', 'adidas sportswear', 'adidas consortium', 'adidas terrex']
      WHEN 'asics' THEN ARRAY['asics', 'asics sportstyle', 'asics tiger']
      WHEN 'nike' THEN ARRAY['nike', 'nike running footwear', 'nike sportswear', 'nike sb', 'nike acg']
      WHEN 'on' THEN ARRAY['on', 'on running']
      WHEN 'jordan' THEN ARRAY['jordan', 'air jordan']
      WHEN 'maison margiela' THEN ARRAY['maison margiela', 'mm6 maison margiela', 'maison margiela mm6']
      WHEN 'therabody' THEN ARRAY['therabody', 'theragun']
      WHEN 'topo athletic' THEN ARRAY['topo athletic', 'topo']
      WHEN 'alé' THEN ARRAY['alé', 'ale']
      WHEN 'ale' THEN ARRAY['alé', 'ale']
      WHEN 'völkl' THEN ARRAY['völkl', 'volkl']
      WHEN 'volkl' THEN ARRAY['völkl', 'volkl']
      ELSE ARRAY[v_brand_low]
    END;
    v_brand_esc := regexp_replace(v_brand_low, '([.^$*+?()[\]{}|\\])', '\\\1', 'g');
  END IF;

  -- Fast exact store-filtered semantic path (zero HNSW post-filter starvation!)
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
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.current_price >= o.free_shipping_threshold))
        AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
        AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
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
          OR (p.brand IS NULL AND length(v_brand_low) >= 3 AND p.canonical_name ~* ('\m' || v_brand_esc || '\M'))
          OR (p.brand IS NULL AND length(v_brand_low) <= 2 AND p.canonical_name ~* ('^' || v_brand_esc || '\M'))
        )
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
        AND (v_gender IS NULL OR (v_gender = 'uomo' AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M' AND o.raw_title !~* '\m(uomo|uomini|men|mens|homme|herren|unisex)\M')) OR (v_gender = 'donna' AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|homme|herren)\M' AND o.raw_title !~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M')))
        AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
        AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
        AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
        AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.current_price >= o.free_shipping_threshold))
        AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
        AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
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
          OR (p.brand IS NULL AND length(v_brand_low) >= 3 AND p.canonical_name ~* ('\m' || v_brand_esc || '\M'))
          OR (p.brand IS NULL AND length(v_brand_low) <= 2 AND p.canonical_name ~* ('^' || v_brand_esc || '\M'))
        )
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
        AND (
          NOT v_has_offer_filters
          OR EXISTS (
            SELECT 1 FROM public.store_offers o
            WHERE o.product_id = p.id
              AND o.current_price > 0
              AND o.in_stock IS DISTINCT FROM FALSE
              AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
              AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
              AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
              AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
              AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.current_price >= o.free_shipping_threshold))
              AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
              AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
          )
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
        AND (v_gender IS NULL OR (v_gender = 'uomo' AND NOT (o.raw_title ~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady)\M' AND o.raw_title !~* '\m(uomo|uomini|men|mens|homme|herren|unisex)\M')) OR (v_gender = 'donna' AND NOT (o.raw_title ~* '\m(uomo|uomini|men|mens|homme|herren)\M' AND o.raw_title !~* '\m(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\M')))
        AND (max_price_filter IS NULL OR o.current_price <= max_price_filter)
        AND (min_price_filter IS NULL OR o.current_price >= min_price_filter)
        AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
        AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
        AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.current_price >= o.free_shipping_threshold))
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
      AND (excluded_stores IS NULL OR array_length(excluded_stores, 1) IS NULL OR LOWER(o.store_id) <> ALL(excluded_stores))
      AND (size_candidates IS NULL OR array_length(size_candidates, 1) IS NULL OR o.available_sizes ?| size_candidates)
      AND (NOT COALESCE(free_shipping_only, FALSE) OR o.shipping_cost = 0 OR (o.free_shipping_threshold IS NOT NULL AND o.current_price >= o.free_shipping_threshold))
      AND ((min_discount_filter IS NULL OR min_discount_filter <= 0) OR COALESCE(o.discount_pct, CASE WHEN o.original_price IS NOT NULL AND o.original_price > o.current_price AND o.original_price > 0 THEN ROUND(((o.original_price - o.current_price) / o.original_price) * 100.0, 1) ELSE 0 END) >= min_discount_filter)
      AND (NOT COALESCE(on_sale_only, FALSE) OR (min_discount_filter IS NOT NULL AND min_discount_filter > 0) OR COALESCE(o.discount_pct, 0) >= 5 OR (o.original_price IS NOT NULL AND o.original_price > o.current_price + 1))
  ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
  ORDER BY fp.sim DESC
  LIMIT v_limit;
END;
$function$;

-- ----------------------------------------------------------------------------
-- Addendum (reclassify_pack_devices_20261218):
-- Reclassify real Garmin/Polar/Coros/Suunto watches & Edge bike computers
-- trapped in category='pack' (excludes accessories/mounts/cases/cables/lights).
-- ----------------------------------------------------------------------------
UPDATE products
SET category = 'gps_watch', updated_at = now()
WHERE category = 'pack'
  AND canonical_name ~* '\y(forerunner\s+(?:45|55|165|245|255|265|570|645|745|935|945|955|965|970)|fenix\s*[56789e]|instinct\s*[23e]|epix|venu\s*\d|vivoactive|enduro\s*\d|coros\s+(?:pace|apex|vertix)|polar\s+(?:vantage|pacer|grit|ignite)|suunto\s+(?:race|vertical|run))\y'
  AND canonical_name !~* '\y(pellicol|vetro|protezion|custodi|cover|cinturin|strap|ricambio|alett|supporto|staffa|mount|montaggio|quick\s*release|cavo|caricator|luce|luci)\y';

UPDATE products
SET category = 'cycling', updated_at = now()
WHERE category = 'pack'
  AND canonical_name ~* '\ygarmin\s+edge\s*(?:130|530|540|550|830|840|850|1030|1040|1050|explore)\y'
  AND canonical_name !~* '\y(pellicol|vetro|protezion|custodi|cover|ricambio|alett|supporto|staffa|mount|cavo|caricator|eu)\y';
