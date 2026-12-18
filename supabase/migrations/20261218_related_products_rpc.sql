-- Hybrid semantic + trigram + subtype + user-personalized recommendations RPC
-- Uses ONLY existing indexes (0 new indexes, 0 MB storage bloat).

CREATE OR REPLACE FUNCTION public.get_related_products_v1(
  p_product_id text DEFAULT NULL,
  p_canonical_name text DEFAULT NULL,
  p_category text DEFAULT NULL,
  p_brand text DEFAULT NULL,
  p_gender text DEFAULT NULL,
  p_reference_price numeric DEFAULT NULL,
  p_user_brands text[] DEFAULT NULL,
  p_user_stores text[] DEFAULT NULL,
  p_user_size_candidates text[] DEFAULT NULL,
  p_user_sports text[] DEFAULT NULL,
  p_exclude_ids text[] DEFAULT NULL,
  p_result_limit integer DEFAULT 10
)
RETURNS TABLE(
  id text,
  canonical_name text,
  brand text,
  category text,
  gender text,
  image_url text,
  gallery_images jsonb,
  relevance_score double precision,
  offers jsonb
)
LANGUAGE plpgsql
SET search_path TO 'public', 'extensions'
AS $function$
#variable_conflict use_column
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(p_result_limit, 10), 1), 32);
  v_pool_limit integer := LEAST(GREATEST(v_limit * 2, 20), 40);
  v_src_id text := NULLIF(TRIM(COALESCE(p_product_id, '')), '');
  v_src_name text := NULLIF(TRIM(COALESCE(p_canonical_name, '')), '');
  v_src_cat text := NULLIF(LOWER(TRIM(COALESCE(p_category, ''))), '');
  v_src_brand text := NULLIF(LOWER(TRIM(COALESCE(p_brand, ''))), '');
  v_src_gender text := NULLIF(LOWER(TRIM(COALESCE(p_gender, ''))), '');
  v_src_emb halfvec(512) := NULL;
  v_src_bin bit(512) := NULL;
  v_src_is_junior boolean := false;
  v_ref_price numeric := CASE WHEN p_reference_price IS NOT NULL AND p_reference_price > 0 THEN p_reference_price ELSE NULL END;
  v_subtype text := 'generic';
  v_subtype_re text := NULL;
  v_anti_subtype_re text := NULL;
  v_allowed_cats text[] := NULL;
  v_user_brands_low text[] := ARRAY[]::text[];
  v_user_stores_low text[] := ARRAY[]::text[];
  v_user_sports_low text[] := ARRAY[]::text[];
  v_excl_ids text[] := ARRAY[]::text[];
  v_name_low text;
  v_is_footwear boolean := false;
  v_rec record;
BEGIN
  -- 1. Resolve authoritative source product metadata & embedding
  IF v_src_id IS NOT NULL THEN
    SELECT
      p.canonical_name,
      LOWER(NULLIF(TRIM(p.category), '')) AS category,
      LOWER(NULLIF(TRIM(p.brand), '')) AS brand,
      LOWER(NULLIF(TRIM(p.gender), '')) AS gender,
      p.embedding
    INTO v_rec
    FROM public.products p
    WHERE p.id = v_src_id
    LIMIT 1;
    IF FOUND THEN
      v_src_name := COALESCE(v_rec.canonical_name, v_src_name);
      v_src_cat := COALESCE(v_rec.category, v_src_cat);
      v_src_brand := COALESCE(v_rec.brand, v_src_brand);
      v_src_gender := COALESCE(NULLIF(v_rec.gender, ''), v_src_gender);
      IF v_rec.embedding IS NOT NULL THEN
        v_src_emb := CASE
          WHEN vector_dims(v_rec.embedding::halfvec) > 512
            THEN l2_normalize(subvector(v_rec.embedding::halfvec, 1, 512))::halfvec(512)
          ELSE v_rec.embedding::halfvec(512)
        END;
        v_src_bin := binary_quantize(v_src_emb)::bit(512);
      END IF;
    END IF;
  END IF;

  IF v_src_emb IS NULL AND v_src_name IS NOT NULL THEN
    SELECT p.id, p.category, p.brand, p.gender, p.embedding
    INTO v_rec
    FROM public.products p
    WHERE LOWER(p.canonical_name) = LOWER(v_src_name)
      AND p.embedding IS NOT NULL
    LIMIT 1;
    IF FOUND THEN
      v_src_id := COALESCE(v_src_id, v_rec.id);
      v_src_cat := COALESCE(v_src_cat, LOWER(NULLIF(TRIM(v_rec.category), '')));
      v_src_brand := COALESCE(v_src_brand, LOWER(NULLIF(TRIM(v_rec.brand), '')));
      v_src_gender := COALESCE(v_src_gender, LOWER(NULLIF(TRIM(v_rec.gender), '')));
      v_src_emb := CASE
        WHEN vector_dims(v_rec.embedding::halfvec) > 512
          THEN l2_normalize(subvector(v_rec.embedding::halfvec, 1, 512))::halfvec(512)
        ELSE v_rec.embedding::halfvec(512)
      END;
      v_src_bin := binary_quantize(v_src_emb)::bit(512);
    END IF;
  END IF;

  -- Fallback reference price from source product offers
  IF v_ref_price IS NULL AND v_src_id IS NOT NULL THEN
    SELECT MIN(o.current_price) INTO v_ref_price
    FROM public.store_offers o
    WHERE o.product_id = v_src_id AND o.current_price > 0 AND o.in_stock IS DISTINCT FROM FALSE;
  END IF;

  -- Normalize gender
  IF v_src_gender LIKE '%donna%' AND v_src_gender NOT LIKE '%uomo%' THEN
    v_src_gender := 'donna';
  ELSIF v_src_gender LIKE '%uomo%' AND v_src_gender NOT LIKE '%donna%' THEN
    v_src_gender := 'uomo';
  ELSIF v_src_gender = 'junior' THEN
    v_src_is_junior := true;
    v_src_gender := NULL;
  ELSE
    v_src_gender := NULL;
  END IF;

  v_name_low := LOWER(COALESCE(v_src_name, ''));
  IF v_name_low ~* '\y(junior|jr|kids?|youth|bambin[oi]|ragazz[oi])\y' THEN
    v_src_is_junior := true;
  END IF;

  -- Normalize user arrays
  IF p_user_brands IS NOT NULL THEN
    SELECT COALESCE(array_agg(DISTINCT LOWER(TRIM(b))), ARRAY[]::text[]) INTO v_user_brands_low
    FROM unnest(p_user_brands) b WHERE TRIM(COALESCE(b, '')) <> '';
  END IF;
  IF p_user_stores IS NOT NULL THEN
    SELECT COALESCE(array_agg(DISTINCT LOWER(TRIM(s))), ARRAY[]::text[]) INTO v_user_stores_low
    FROM unnest(p_user_stores) s WHERE TRIM(COALESCE(s, '')) <> '';
  END IF;
  IF p_user_sports IS NOT NULL THEN
    SELECT COALESCE(array_agg(DISTINCT LOWER(TRIM(sp))), ARRAY[]::text[]) INTO v_user_sports_low
    FROM unnest(p_user_sports) sp WHERE TRIM(COALESCE(sp, '')) <> '';
  END IF;
  IF p_exclude_ids IS NOT NULL THEN
    SELECT COALESCE(array_agg(DISTINCT TRIM(x)), ARRAY[]::text[]) INTO v_excl_ids
    FROM unnest(p_exclude_ids) x WHERE TRIM(COALESCE(x, '')) <> '';
  END IF;
  IF v_src_id IS NOT NULL AND NOT (v_src_id = ANY(v_excl_ids)) THEN
    v_excl_ids := array_append(v_excl_ids, v_src_id);
  END IF;

  -- 2. Fine-grained subtype & compatible category whitelist
  IF v_name_low ~* '\y(forerunner|fenix|instinct|epix|venu|vivoactive|enduro|coros\s+(pace|apex|vertix)|polar\s+(vantage|pacer|grit|ignite)|suunto\s+(race|vertical|run|ocean)|amazfit\s+(t[\s-]*rex|cheetah|balance)|smartwatch|sportwatch)\y'
     OR v_src_cat = 'gps_watch' THEN
    v_subtype := 'gps_watch';
    v_allowed_cats := ARRAY['gps_watch', 'outdoor'];
    v_subtype_re := '\y(forerunner|fenix|instinct|epix|venu|vivoactive|enduro|coros|pace|apex|vertix|vantage|pacer|grit|ignite|suunto|race|vertical|smartwatch|sportwatch)\y';
    v_anti_subtype_re := '\y(cinturin[oi]|strap|quickfit|pellicol[ae]|vetro|custodi[ae]|cover|cav[oi]|caricator[ei]|fascia\s*cardio|hrm|edge|ciclocomputer)\y';

  ELSIF v_name_low ~* '\y(garmin\s+edge|edge\s+(130|530|540|550|830|840|850|1030|1040|1050|explore)|wahoo\s+elemnt|elemnt\s+(roam|bolt)|hammerhead\s+karoo|bryton\s+rider|igpsport|bsc\d+|ciclocomputer|bike\s*computer|contachilometri)\y' THEN
    v_subtype := 'bike_computer';
    v_allowed_cats := ARRAY['cycling', 'gps_watch', 'gear'];
    v_subtype_re := '\y(edge\s*(130|530|540|550|830|840|850|1030|1040|1050|explore)|ciclocomputer|bike\s*computer|contachilometri|elemnt|karoo|bryton|igpsport|bsc\d+|varia)\y';
    v_anti_subtype_re := '\y(custodi[ae]|cover|case|pellicol[ae]|vetro|supporto|staff[ae]|mount|ricambi[o]?|alett[ae]|pedali?|coperton[ei]|pneumatic[oi]|casco|scarpe|magli[ae]|pantalon|cassetta|catena|freno|forerunner|fenix|venu|instinct)\y';

  ELSIF v_name_low ~* '\y(fascia\s*cardio|hrm[\s-]|hrm\y|polar\s+h10|polar\s+h9|verity\s+sense|trackr\s+hr|tickr|sensore\s+(di\s+)?frequenza\s+cardiaca|heart\s*rate)\y'
        OR v_src_cat = 'sensor' THEN
    v_subtype := 'hrm_sensor';
    v_allowed_cats := ARRAY['sensor', 'gear', 'strap'];
    v_subtype_re := '\y(fascia\s*cardio|hrm|h10|h9|verity|trackr\s*hr|tickr|heart\s*rate|frequenza\s*cardiaca|sensore\s+cardiaco|cardiofrequenzimetro)\y';
    v_anti_subtype_re := '\y(custodi[ae]|cover|cavo|caricator|forerunner|fenix|edge|scarpe|magli[ae])\y';

  ELSIF v_src_cat IN ('eyewear') OR v_name_low ~* '\y(occhial[ie]|sutro|radar\s*(ev|lock|path)|jawbreaker|holbrook|encoder|bisphaera|sphaera|sunglasses|aeroshade|cutline)\y' THEN
    v_subtype := 'eyewear';
    v_allowed_cats := ARRAY['eyewear', 'cycling', 'outdoor'];
    v_subtype_re := '\y(occhial[ie]|sunglasses|oakley|sutro|radar|jawbreaker|holbrook|encoder|bisphaera|sphaera|rudy\s*project|bliz|smith|100%|aeroshade|cutline|speedcraft)\y';
    v_anti_subtype_re := '\y(lenti\s+(di\s+)?ricambio|replacement\s+lens|maschera\s+(da\s+)?sci|custodi[ae]|astuccio|casco|helmet|scarpe|magli[ae]|pantalon)\y';

  ELSIF v_src_cat IN ('racket', 'padel') OR v_name_low ~* '\y(racchett[ae]|pala\s+padel|vertex|hack\s+0|at10|ml10|metalbone|adipower|pure\s+drive|pure\s+aero|ezone|vcore)\y' THEN
    v_subtype := 'racket';
    v_allowed_cats := ARRAY['racket', 'padel', 'tennis'];
    v_subtype_re := '\y(racchett[ae]|pala|vertex|hack|at10|ml10|metalbone|adipower|viper|veron|pure\s+drive|pure\s+aero|ezone|vcore|percept|blade|clash)\y';
    v_anti_subtype_re := '\y(pallin[ae]|ball|balls|tub[oi]|overgrip|grip|borsa|borsone|zaino|paletero|scarpe|magli[ae]|shorts?|pantalon)\y';

  ELSIF v_name_low ~* '\y(ciabatt[ae]|slides?|adilette|sandal[oi]|infradito|flip[\s-]*flops?|pantofol[ae])\y' THEN
    v_subtype := 'slides';
    v_allowed_cats := ARRAY['gear', 'shoes'];
    v_subtype_re := '\y(ciabatt[ae]|slides?|adilette|sandal[oi]|infradito|flip[\s-]*flops?|pantofol[ae])\y';
    v_anti_subtype_re := '\y(running|trail|gore[\s-]*tex|gtx|carbon|golf|scarpin[oi]|calcio)\y';

  ELSIF v_name_low ~* '\y(guant[oi]|gloves?)\y' OR v_src_cat = 'gloves' THEN
    v_subtype := 'gloves';
    v_allowed_cats := ARRAY['gloves', 'gear', 'apparel'];
    v_subtype_re := '\y(guant[oi]|gloves?)\y';
    v_anti_subtype_re := '\y(scarpe|giacca|pantalon|cappell|calz[ae])\y';

  ELSIF v_name_low ~* '\y(cappell[oi]|cappellin[oi]|berrett[oi]|beanie|visier[ae]|fascia\s+(testa|fronte|running)|headband)\y' THEN
    v_subtype := 'headwear';
    v_allowed_cats := ARRAY['gear', 'apparel'];
    v_subtype_re := '\y(cappell[oi]|cappellin[oi]|berrett[oi]|beanie|visier[ae]|fascia|headband|scaldacollo|neck)\y';
    v_anti_subtype_re := '\y(scarpe|magli[ae]|giacca|pantalon|zaino|borracc|guant)\y';

  ELSIF v_src_cat IN ('hydration', 'pack') OR v_name_low ~* '\y(zain[oi]|backpack|gilet\s+idratazione|active\s+skin|adv\s+skin|soft\s*flask|borracc|camelbak)\y' THEN
    v_subtype := 'bag_pack';
    v_allowed_cats := ARRAY['hydration', 'pack', 'gear', 'outdoor'];
    v_subtype_re := '\y(zain[oi]|backpack|gilet|vest|active\s+skin|adv\s+skin|flask|borracc|camelbak|marsupio|belt)\y';
    v_anti_subtype_re := '\y(scarpe|magli[ae]|giacca|pantalon|orologio|forerunner|edge)\y';

  ELSIF v_src_cat = 'socks' OR v_name_low ~* '\y(calz[ae]|calzin[oi]|calzetton[ei]|socks?)\y' THEN
    v_subtype := 'socks';
    v_allowed_cats := ARRAY['socks', 'apparel', 'gear'];
    v_subtype_re := '\y(calz[ae]|calzin[oi]|calzetton[ei]|socks?)\y';
    v_anti_subtype_re := '\y(scarpe|magli[ae]|giacca|pantalon)\y';

  ELSIF v_src_cat IN ('shoes', 'running_shoes', 'trail_running', 'fitness', 'football_boots', 'basketball', 'tennis', 'padel')
        OR v_name_low ~* '\y(scarp[ae]|sneakers?|shoes?|trainers?|bw\s+army|samba|gazelle|spezial|campus|stan\s+smith|superstar|air\s+force|dunk|air\s+max|jordan|9060|1906|2002r|574|550|990|handball|cortez|blazer|club\s+c|speedcat|palermo|suede|pegasus|clifton|bondi|novablast|nimbus|ghost|glycerin|speedgoat|speedcross|mc70|golf|dropset|metcon)\y' THEN
    v_is_footwear := true;
    IF v_name_low ~* '\y(golf|mc70|spikeless|tour360|codechaos)\y' THEN
      v_subtype := 'golf_shoe';
      v_allowed_cats := ARRAY['shoes', 'running_shoes', 'fitness'];
      v_subtype_re := '\y(golf|mc70|spikeless|tour360|codechaos|s2g)\y';
      v_anti_subtype_re := '\y(trail|speedcross|ciabatt|slide|adilette)\y';
    ELSIF v_name_low ~* '\y(trail|speedcross|speedgoat|trabuco|bushido|cascadia|peregrine|mafate|prodigio|ultra\s*raptor|hiking|scarpon[ei]|wildhorse|zegama|hierro|tx[245])\y'
          OR v_src_cat = 'trail_running' THEN
      v_subtype := 'trail_shoe';
      v_allowed_cats := ARRAY['trail_running', 'shoes', 'running_shoes', 'outdoor'];
      v_subtype_re := '\y(trail|speedcross|speedgoat|trabuco|bushido|cascadia|peregrine|mafate|prodigio|ultra\s*raptor|hiking|wildhorse|zegama|hierro|agravic|terrex)\y';
      v_anti_subtype_re := '\y(golf|mc70|ciabatt|slide|adilette|samba|gazelle|bw\s+army|stan\s+smith|campus)\y';
    ELSIF v_name_low ~* '\y(bw\s+army|samba|gazelle|spezial|campus|stan\s+smith|superstar|air\s+force|dunk|jordan\s+[13456]|9060|1906|2002r|574|550|990|handball|cortez|blazer|club\s+c|speedcat|palermo|suede|sneaker|originals|mm6|decon|forum|sl\s*72|air\s+max|tokyo|paris|taekwondo|sl\s+72|japan)\y' THEN
      v_subtype := 'lifestyle_sneaker';
      v_allowed_cats := ARRAY['shoes', 'running_shoes', 'fitness'];
      v_subtype_re := '\y(bw\s+army|samba|gazelle|spezial|campus|stan\s+smith|superstar|air\s+force|dunk|9060|1906|2002r|574|550|990|handball|cortez|blazer|club\s+c|speedcat|palermo|suede|sneaker|originals|mm6|decon|forum|sl\s*72|air\s+max|mexico|gel[\s-]*nyc|gel[\s-]*1130|kayano[\s-]*14|xt[\s-]*6)\y';
      v_anti_subtype_re := '\y(golf|mc70|tour360|codechaos|trail|speedcross|speedgoat|bushido|scarpon[ei]|ciabatt|slide|adilette|calcio|calcetto|fg\y|sg\y|tf\y|chiodat|spike|vaporfly|alphafly|adios\s*pro|metaspeed|magli[ae]|felp[ae]|pantalon|shorts?|giacc[ae]|cappell|borsa|zaino|calz[ae])\y';
    ELSIF v_name_low ~* '\y(metcon|dropset|nano\s*x|tribase|romaleos|savaleos|weightlift)\y' THEN
      v_subtype := 'gym_shoe';
      v_allowed_cats := ARRAY['shoes', 'fitness', 'running_shoes'];
      v_subtype_re := '\y(metcon|dropset|nano|tribase|romaleos|savaleos|training|fitness|hyrox)\y';
      v_anti_subtype_re := '\y(golf|mc70|trail|ciabatt|slide|adilette)\y';
    ELSIF v_src_cat = 'football_boots' OR v_name_low ~* '\y(calcio|calcetto|futsal|mercurial|superfly|phantom|predator|copa|f50|fg\y|ag\y|tf\y|turf)\y' THEN
      v_subtype := 'football_boots';
      v_allowed_cats := ARRAY['football_boots', 'shoes'];
      v_subtype_re := '\y(calcio|calcetto|futsal|mercurial|superfly|phantom|predator|copa|f50|furon|tekela|top\s*sala|top\s*flex|fg|ag|tf|mg)\y';
      v_anti_subtype_re := '\y(golf|magli[ae]|jersey|pantalon|calz|parastinch|pallon)\y';
    ELSE
      v_subtype := 'road_shoe';
      v_allowed_cats := ARRAY['running_shoes', 'shoes', 'fitness'];
      v_subtype_re := '\y(pegasus|vomero|structure|nimbus|cumulus|novablast|superblast|kayano|clifton|bondi|mach|rincon|arahi|ghost|glycerin|adrenaline|hyperion|ride|triumph|endorphin|kinvara|1080|880|rebel|more|ultraboost|supernova|adizero|boston|adios|wave\s*rider|wave\s*sky|wave\s*inspire|cloudmonster|cloudsurfer|cloudrunner|deviate\s*nitro|velocity\s*nitro|foreverrun|running)\y';
      v_anti_subtype_re := '\y(golf|mc70|tour360|codechaos|trail|speedcross|speedgoat|bushido|scarpon[ei]|ciabatt|slide|adilette|dropset|metcon|nano|calcio|calcetto|fg\y|sg\y|samba|gazelle|bw\s+army|stan\s+smith|superstar|air\s+force|dunk|campus|spezial)\y';
    END IF;

  ELSIF v_src_cat IN ('top', 'apparel') THEN
    IF v_name_low ~* '\y(manic[ae]\s*lung|long[\s-]*sleeve|longsleeve|half[\s-]*zip|1/4[\s-]*zip|quarter[\s-]*zip|felp[ae]|hoodie|pile|fleece|ls\y)\y' THEN
      v_subtype := 'long_sleeve';
      v_allowed_cats := ARRAY['top', 'apparel', 'jacket'];
      v_subtype_re := '\y(manic[ae]\s*lung|long[\s-]*sleeve|longsleeve|half[\s-]*zip|1/4[\s-]*zip|quarter[\s-]*zip|felp[ae]|hoodie|pile|fleece|ls\y)\y';
      v_anti_subtype_re := '\y(canott|singlet|tank|manic[ae]\s*cort[ae]|short[\s-]*sleeve|cappell|cap\y|beanie|shorts?|pantalon|scarpe|zaino|calz[ae])\y';
    ELSIF v_name_low ~* '\y(canott[ae]|singlet|tank\s*top|tank\y|snglt)\y' THEN
      v_subtype := 'singlet';
      v_allowed_cats := ARRAY['top', 'apparel'];
      v_subtype_re := '\y(canott[ae]|singlet|tank|snglt)\y';
      v_anti_subtype_re := '\y(manic[ae]\s*lung[ae]|long[\s-]*sleeve|giacc|felp|hoodie|shorts?|pantalon|cappell|scarpe)\y';
    ELSE
      v_subtype := 'short_sleeve';
      v_allowed_cats := ARRAY['top', 'apparel'];
      v_subtype_re := '\y(t[\s-]*shirt|magli[ae]|magliett[ae]|tee\y|manic[ae]\s*cort[ae]|polo)\y';
      v_anti_subtype_re := '\y(canott|singlet|tank|cappell|shorts?|pantalon|leggings?|giacc|felp|scarpe|calz[ae]|manic[ae]\s*lung[ae]|long[\s-]*sleeve)\y';
    END IF;

  ELSIF v_src_cat = 'pants' THEN
    IF v_name_low ~* '\y(leggings?|tights?|calzamagli[ae]|fuseaux|lung[oi])\y' THEN
      v_subtype := 'tights';
      v_allowed_cats := ARRAY['pants', 'apparel'];
      v_subtype_re := '\y(leggings?|tights?|calzamagli[ae]|fuseaux)\y';
      v_anti_subtype_re := '\y(shorts?|pantaloncin|magli[ae]|giacc|scarpe)\y';
    ELSE
      v_subtype := 'shorts';
      v_allowed_cats := ARRAY['pants', 'apparel'];
      v_subtype_re := '\y(shorts?|pantaloncin[oi]|coscial[ei]|ciclist[oi]|2[\s-]*in[\s-]*1)\y';
      v_anti_subtype_re := '\y(leggings?|calzamagli|magli[ae]|giacc|scarpe)\y';
    END IF;

  ELSIF v_src_cat = 'jacket' THEN
    v_subtype := 'jacket';
    v_allowed_cats := ARRAY['jacket', 'apparel'];
    v_subtype_re := '\y(giacc[ae]|jacket|gilet|smanicat|impermeabil|antivento|windbreaker|shell|piumin[oi]|anorak|gtx|gore[\s-]*tex)\y';
    v_anti_subtype_re := '\y(shorts?|pantalon|leggings?|calz[ae]|cappell|scarpe|zaino|guant)\y';

  ELSIF v_src_cat IS NOT NULL AND v_src_cat <> 'non_sport' THEN
    v_allowed_cats := ARRAY[v_src_cat];
  END IF;

  -- 3. Hybrid candidate pool (Semantic HNSW + Trigram/Subtype/User-Brand)
  IF v_src_emb IS NOT NULL THEN
    PERFORM set_config('hnsw.iterative_scan', 'off', true);
    PERFORM set_config('hnsw.ef_search', '320', true);
  END IF;

  RETURN QUERY
  WITH vec_ann AS (
    SELECT
      p.id,
      (1 - (p.embedding <=> v_src_emb))::double precision AS vec_sim
    FROM public.products p
    WHERE v_src_bin IS NOT NULL
      AND p.embedding IS NOT NULL
      AND p.category IS DISTINCT FROM 'non_sport'
      AND (v_allowed_cats IS NULL OR p.category = ANY(v_allowed_cats))
    ORDER BY (binary_quantize(p.embedding)::bit(512)) <~> v_src_bin
    LIMIT CASE WHEN v_src_bin IS NOT NULL THEN 260 ELSE 0 END
  ),
  lex_pool AS (
    SELECT
      p.id,
      CASE WHEN v_src_name IS NOT NULL THEN similarity(p.canonical_name, v_src_name)::double precision ELSE 0.0 END AS trgm_sim
    FROM public.products p
    WHERE p.category IS DISTINCT FROM 'non_sport'
      AND p.image_url IS NOT NULL
      AND (v_allowed_cats IS NULL OR p.category = ANY(v_allowed_cats))
      AND (cardinality(v_excl_ids) = 0 OR p.id <> ALL(v_excl_ids))
      AND (v_src_is_junior OR COALESCE(LOWER(p.gender), '') <> 'junior')
      AND (
        v_src_gender IS NULL
        OR (v_src_gender = 'donna' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%donna%' OR LOWER(p.gender) = 'unisex'))
        OR (v_src_gender = 'uomo' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%uomo%' OR LOWER(p.gender) = 'unisex'))
      )
      AND (v_subtype_re IS NULL OR p.canonical_name ~* v_subtype_re)
      AND (v_anti_subtype_re IS NULL OR p.canonical_name !~* v_anti_subtype_re)
    ORDER BY
      (CASE WHEN cardinality(v_user_brands_low) > 0 AND LOWER(COALESCE(p.brand, '')) = ANY(v_user_brands_low) THEN 0.25 ELSE 0.0 END)
      + (CASE WHEN v_src_name IS NOT NULL THEN similarity(p.canonical_name, v_src_name)::double precision ELSE 0.0 END) DESC
    LIMIT 120
  ),
  union_ids AS (
    SELECT
      COALESCE(v.id, l.id) AS pid,
      COALESCE(v.vec_sim, 0.0) AS vec_sim,
      COALESCE(l.trgm_sim, 0.0) AS trgm_sim
    FROM vec_ann v
    FULL OUTER JOIN lex_pool l ON l.id = v.id
  ),
  scored_products AS (
    SELECT
      p.id,
      p.canonical_name,
      p.brand,
      p.category,
      p.gender,
      p.image_url,
      p.gallery_images,
      (
        -- Similarity (~60%)
        (CASE WHEN v_src_emb IS NOT NULL AND p.embedding IS NOT NULL
          THEN (1 - (p.embedding <=> v_src_emb))::double precision * 120.0
          ELSE u.vec_sim * 120.0 END)
        + (CASE WHEN v_src_name IS NOT NULL THEN similarity(p.canonical_name, v_src_name)::double precision * 55.0 ELSE 0.0 END)
        + (CASE WHEN v_subtype_re IS NOT NULL AND p.canonical_name ~* v_subtype_re THEN 42.0 ELSE 0.0 END)
        + (CASE WHEN v_anti_subtype_re IS NOT NULL AND p.canonical_name ~* v_anti_subtype_re THEN -120.0 ELSE 0.0 END)
        -- Price proximity
        + (CASE
            WHEN v_ref_price IS NULL OR agg.min_price IS NULL THEN 0.0
            WHEN agg.min_price / v_ref_price BETWEEN 0.60 AND 1.50 THEN 26.0
            WHEN agg.min_price / v_ref_price BETWEEN 0.40 AND 2.00 THEN 10.0
            WHEN agg.min_price / v_ref_price < 0.25 OR agg.min_price / v_ref_price > 2.80 THEN -28.0
            ELSE -6.0
          END)
        -- User personalization (~25%)
        + (CASE WHEN cardinality(v_user_brands_low) > 0 AND LOWER(COALESCE(p.brand, '')) = ANY(v_user_brands_low) THEN 24.0 ELSE 0.0 END)
        + (CASE WHEN agg.has_user_size THEN 22.0 ELSE 0.0 END)
        + (CASE WHEN agg.has_user_store THEN 12.0 ELSE 0.0 END)
        + (CASE WHEN cardinality(v_user_sports_low) > 0 AND (
            ('running' = ANY(v_user_sports_low) AND p.category IN ('running_shoes', 'shoes', 'gps_watch', 'sensor'))
            OR ('trail' = ANY(v_user_sports_low) AND p.category IN ('trail_running', 'hydration', 'outdoor'))
            OR ('ciclismo' = ANY(v_user_sports_low) AND p.category IN ('cycling', 'eyewear'))
            OR ('padel' = ANY(v_user_sports_low) AND p.category IN ('padel', 'racket'))
          ) THEN 8.0 ELSE 0.0 END)
        -- Offer quality (~15%)
        + (CASE WHEN agg.store_cnt >= 2 THEN 10.0 ELSE 0.0 END)
        + (CASE WHEN agg.max_disc >= 15 THEN 8.0 ELSE 0.0 END)
        -- Mild cross-brand encouragement so alternatives aren't just clones of the exact same brand
        + (CASE WHEN v_src_brand IS NOT NULL AND LOWER(COALESCE(p.brand, '')) = v_src_brand THEN 4.0 ELSE 6.0 END)
      )::double precision AS rel_score,
      agg.offers_json AS offers_json
    FROM union_ids u
    JOIN public.products p ON p.id = u.pid
    JOIN LATERAL (
      SELECT
        MIN(o.current_price) AS min_price,
        COUNT(DISTINCT o.store_id) AS store_cnt,
        MAX(COALESCE(o.discount_pct, 0)) AS max_disc,
        BOOL_OR(p_user_size_candidates IS NOT NULL AND array_length(p_user_size_candidates, 1) > 0 AND o.available_sizes ?| p_user_size_candidates) AS has_user_size,
        BOOL_OR(cardinality(v_user_stores_low) > 0 AND LOWER(o.store_id) = ANY(v_user_stores_low)) AS has_user_store,
        jsonb_agg(
          jsonb_build_object(
            'id', o.id, 'product_id', o.product_id, 'store_id', o.store_id, 'store_name', o.store_name,
            'raw_title', o.raw_title, 'current_price', o.current_price, 'original_price', o.original_price,
            'discount_pct', o.discount_pct, 'product_url', o.product_url, 'image_url', o.image_url,
            'gallery_images', o.gallery_images, 'available_sizes', o.available_sizes, 'shipping_cost', o.shipping_cost,
            'free_shipping_threshold', o.free_shipping_threshold, 'courier', o.courier, 'last_checked_at', o.last_checked_at
          ) ORDER BY o.current_price ASC
        ) AS offers_json
      FROM public.store_offers o
      WHERE o.product_id = p.id
        AND o.current_price > 0
        AND o.in_stock IS DISTINCT FROM FALSE
        AND o.image_url IS NOT NULL
        AND o.image_url ~* '^https?://'
        AND o.image_url !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
        AND o.image_url !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
        AND (
          v_src_gender IS NULL
          OR (v_src_gender = 'uomo' AND NOT (o.raw_title ~* '\y(donna|donne|wmns|woman|women|womens|femme|damen|lady)\y' AND o.raw_title !~* '\y(uomo|uomini|men|mens|homme|herren|unisex)\y'))
          OR (v_src_gender = 'donna' AND NOT (o.raw_title ~* '\y(uomo|uomini|men|mens|homme|herren)\y' AND o.raw_title !~* '\y(donna|donne|wmns|woman|women|womens|femme|damen|lady|unisex)\y'))
        )
    ) agg ON agg.offers_json IS NOT NULL AND jsonb_array_length(agg.offers_json) > 0
    WHERE p.category IS DISTINCT FROM 'non_sport'
      AND p.image_url IS NOT NULL
      AND p.image_url ~* '^https?://'
      AND p.image_url !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
      AND p.image_url !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
      AND (cardinality(v_excl_ids) = 0 OR p.id <> ALL(v_excl_ids))
      AND (v_src_name IS NULL OR LOWER(TRIM(p.canonical_name)) <> LOWER(v_src_name))
      AND (v_src_is_junior OR (COALESCE(LOWER(p.gender), '') <> 'junior' AND p.canonical_name !~* '\y(junior|jr|kids?|youth|bambin[oi])\y'))
      AND (
        v_src_gender IS NULL
        OR (v_src_gender = 'donna' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%donna%' OR LOWER(p.gender) = 'unisex'))
        OR (v_src_gender = 'uomo' AND (p.gender IS NULL OR LOWER(p.gender) LIKE '%uomo%' OR LOWER(p.gender) = 'unisex'))
      )
      AND (v_anti_subtype_re IS NULL OR p.canonical_name !~* v_anti_subtype_re)
  )
  SELECT
    sp.id,
    sp.canonical_name,
    sp.brand,
    sp.category,
    sp.gender,
    sp.image_url,
    sp.gallery_images,
    sp.rel_score AS relevance_score,
    sp.offers_json AS offers
  FROM scored_products sp
  ORDER BY sp.rel_score DESC
  LIMIT v_pool_limit;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_related_products_v1 TO anon, authenticated, service_role;
