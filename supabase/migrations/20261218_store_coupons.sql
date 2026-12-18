-- ============================================================================
-- Partner Store Coupons & Per-Product Eligibility Rules (Awin + Sovrn + Manual)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.store_coupons (
  id text PRIMARY KEY,
  source text NOT NULL DEFAULT 'awin' CHECK (source IN ('awin', 'sovrn', 'manual')),
  external_id text,
  store_id text NOT NULL REFERENCES public.stores(id) ON DELETE CASCADE,
  store_name text NOT NULL,
  awin_merchant_id text,
  offer_type text NOT NULL DEFAULT 'voucher' CHECK (offer_type IN ('voucher', 'promotion')),
  code text,
  title text NOT NULL,
  description text,
  terms text,
  discount_type text CHECK (discount_type IN ('percent', 'fixed', 'free_shipping', 'unknown')),
  discount_value numeric(10,2),
  min_spend numeric(10,2),
  only_sale_items boolean NOT NULL DEFAULT false,
  only_full_price boolean NOT NULL DEFAULT false,
  applies_to_brands jsonb NOT NULL DEFAULT '[]'::jsonb,
  excluded_brands jsonb NOT NULL DEFAULT '[]'::jsonb,
  applies_to_categories jsonb NOT NULL DEFAULT '[]'::jsonb,
  match_confidence text NOT NULL DEFAULT 'conditional' CHECK (match_confidence IN ('exact', 'store_wide', 'conditional')),
  is_verified boolean NOT NULL DEFAULT true,
  regions jsonb NOT NULL DEFAULT '[]'::jsonb,
  landing_url text,
  affiliate_url text,
  starts_at timestamptz,
  ends_at timestamptz,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'upcoming', 'expired')),
  is_active boolean NOT NULL DEFAULT true,
  raw_payload jsonb,
  last_synced_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_store_coupons_active_status_ends
  ON public.store_coupons (is_active, status, ends_at);

CREATE INDEX IF NOT EXISTS idx_store_coupons_store_status_active
  ON public.store_coupons (store_id, status, is_active);

CREATE INDEX IF NOT EXISTS idx_store_coupons_source_external
  ON public.store_coupons (source, external_id);

ALTER TABLE public.store_coupons ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read active store coupons" ON public.store_coupons;
CREATE POLICY "Public read active store coupons"
  ON public.store_coupons
  FOR SELECT
  TO anon, authenticated
  USING (
    is_active = true
    AND (ends_at IS NULL OR ends_at > (now() - interval '1 hour'))
  );

GRANT SELECT ON public.store_coupons TO anon, authenticated, service_role;

-- Pipeline RPC: safely upsert normalized coupons & expire stale ones
CREATE OR REPLACE FUNCTION public.pipeline_upsert_coupons(
  p_secret text,
  p_source text,
  p_coupons jsonb DEFAULT '[]'::jsonb,
  p_prune_missing boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
SET statement_timeout TO '30s'
AS $$
DECLARE
  v_upserted integer := 0;
  v_expired integer := 0;
  v_ids text[] := ARRAY[]::text[];
  v_clean_source text := LOWER(COALESCE(NULLIF(BTRIM(p_source), ''), 'awin'));
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  IF p_coupons IS NOT NULL AND jsonb_typeof(p_coupons) = 'array' AND jsonb_array_length(p_coupons) > 0 THEN
    WITH incoming AS (
      SELECT DISTINCT ON (NULLIF(BTRIM(elem->>'id'), ''))
        NULLIF(BTRIM(elem->>'id'), '') AS id,
        LOWER(COALESCE(NULLIF(BTRIM(elem->>'source'), ''), v_clean_source)) AS source,
        NULLIF(BTRIM(elem->>'external_id'), '') AS external_id,
        NULLIF(BTRIM(elem->>'store_id'), '') AS store_id,
        COALESCE(NULLIF(BTRIM(elem->>'store_name'), ''), NULLIF(BTRIM(elem->>'store_id'), '')) AS store_name,
        NULLIF(BTRIM(elem->>'awin_merchant_id'), '') AS awin_merchant_id,
        LOWER(COALESCE(NULLIF(BTRIM(elem->>'offer_type'), ''), 'voucher')) AS offer_type,
        NULLIF(BTRIM(elem->>'code'), '') AS code,
        COALESCE(NULLIF(BTRIM(elem->>'title'), ''), 'Promozione partner') AS title,
        NULLIF(BTRIM(elem->>'description'), '') AS description,
        NULLIF(BTRIM(elem->>'terms'), '') AS terms,
        CASE
          WHEN elem->>'discount_type' IN ('percent', 'fixed', 'free_shipping', 'unknown') THEN elem->>'discount_type'
          ELSE 'unknown'
        END AS discount_type,
        CASE
          WHEN NULLIF(BTRIM(elem->>'discount_value'), '') IS NOT NULL THEN (elem->>'discount_value')::numeric(10,2)
          ELSE NULL
        END AS discount_value,
        CASE
          WHEN NULLIF(BTRIM(elem->>'min_spend'), '') IS NOT NULL THEN (elem->>'min_spend')::numeric(10,2)
          ELSE NULL
        END AS min_spend,
        COALESCE((elem->>'only_sale_items')::boolean, false) AS only_sale_items,
        COALESCE((elem->>'only_full_price')::boolean, false) AS only_full_price,
        CASE
          WHEN jsonb_typeof(elem->'applies_to_brands') = 'array' THEN elem->'applies_to_brands'
          ELSE '[]'::jsonb
        END AS applies_to_brands,
        CASE
          WHEN jsonb_typeof(elem->'excluded_brands') = 'array' THEN elem->'excluded_brands'
          ELSE '[]'::jsonb
        END AS excluded_brands,
        CASE
          WHEN jsonb_typeof(elem->'applies_to_categories') = 'array' THEN elem->'applies_to_categories'
          ELSE '[]'::jsonb
        END AS applies_to_categories,
        CASE
          WHEN elem->>'match_confidence' IN ('exact', 'store_wide', 'conditional') THEN elem->>'match_confidence'
          ELSE 'conditional'
        END AS match_confidence,
        COALESCE((elem->>'is_verified')::boolean, true) AS is_verified,
        CASE
          WHEN jsonb_typeof(elem->'regions') = 'array' THEN elem->'regions'
          ELSE '[]'::jsonb
        END AS regions,
        NULLIF(BTRIM(elem->>'landing_url'), '') AS landing_url,
        NULLIF(BTRIM(elem->>'affiliate_url'), '') AS affiliate_url,
        CASE
          WHEN NULLIF(BTRIM(elem->>'starts_at'), '') IS NOT NULL THEN (elem->>'starts_at')::timestamptz
          ELSE NULL
        END AS starts_at,
        CASE
          WHEN NULLIF(BTRIM(elem->>'ends_at'), '') IS NOT NULL THEN (elem->>'ends_at')::timestamptz
          ELSE NULL
        END AS ends_at,
        CASE
          WHEN elem->>'status' IN ('active', 'upcoming', 'expired') THEN elem->>'status'
          ELSE 'active'
        END AS status,
        COALESCE((elem->>'is_active')::boolean, true) AS is_active,
        elem->'raw_payload' AS raw_payload
      FROM jsonb_array_elements(p_coupons) AS elem
      WHERE NULLIF(BTRIM(elem->>'id'), '') IS NOT NULL
        AND NULLIF(BTRIM(elem->>'store_id'), '') IS NOT NULL
    ),
    valid_incoming AS (
      SELECT i.*
      FROM incoming i
      JOIN public.stores s ON s.id = i.store_id
    ),
    upserted AS (
      INSERT INTO public.store_coupons (
        id, source, external_id, store_id, store_name, awin_merchant_id,
        offer_type, code, title, description, terms,
        discount_type, discount_value, min_spend, only_sale_items, only_full_price,
        applies_to_brands, excluded_brands, applies_to_categories, match_confidence,
        is_verified, regions, landing_url, affiliate_url,
        starts_at, ends_at, status, is_active, raw_payload,
        last_synced_at, created_at, updated_at
      )
      SELECT
        v.id, v.source, v.external_id, v.store_id, v.store_name, v.awin_merchant_id,
        v.offer_type, v.code, v.title, v.description, v.terms,
        v.discount_type, v.discount_value, v.min_spend, v.only_sale_items, v.only_full_price,
        v.applies_to_brands, v.excluded_brands, v.applies_to_categories, v.match_confidence,
        v.is_verified, v.regions, v.landing_url, v.affiliate_url,
        v.starts_at, v.ends_at, v.status, v.is_active, v.raw_payload,
        now(), now(), now()
      FROM valid_incoming v
      ON CONFLICT (id) DO UPDATE SET
        source = EXCLUDED.source,
        external_id = EXCLUDED.external_id,
        store_id = EXCLUDED.store_id,
        store_name = EXCLUDED.store_name,
        awin_merchant_id = COALESCE(EXCLUDED.awin_merchant_id, public.store_coupons.awin_merchant_id),
        offer_type = EXCLUDED.offer_type,
        code = EXCLUDED.code,
        title = EXCLUDED.title,
        description = EXCLUDED.description,
        terms = EXCLUDED.terms,
        discount_type = EXCLUDED.discount_type,
        discount_value = EXCLUDED.discount_value,
        min_spend = EXCLUDED.min_spend,
        only_sale_items = EXCLUDED.only_sale_items,
        only_full_price = EXCLUDED.only_full_price,
        applies_to_brands = EXCLUDED.applies_to_brands,
        excluded_brands = EXCLUDED.excluded_brands,
        applies_to_categories = EXCLUDED.applies_to_categories,
        match_confidence = EXCLUDED.match_confidence,
        is_verified = EXCLUDED.is_verified,
        regions = EXCLUDED.regions,
        landing_url = COALESCE(EXCLUDED.landing_url, public.store_coupons.landing_url),
        affiliate_url = COALESCE(EXCLUDED.affiliate_url, public.store_coupons.affiliate_url),
        starts_at = EXCLUDED.starts_at,
        ends_at = EXCLUDED.ends_at,
        status = EXCLUDED.status,
        is_active = EXCLUDED.is_active,
        raw_payload = EXCLUDED.raw_payload,
        last_synced_at = now(),
        updated_at = now()
      RETURNING id
    )
    SELECT COUNT(*)::int, COALESCE(ARRAY_AGG(id), ARRAY[]::text[])
    INTO v_upserted, v_ids
    FROM upserted;
  END IF;

  -- Mark time-expired coupons across the table
  WITH time_expired AS (
    UPDATE public.store_coupons
    SET status = 'expired', is_active = false, updated_at = now()
    WHERE is_active = true
      AND ends_at IS NOT NULL
      AND ends_at < now()
    RETURNING id
  ),
  pruned AS (
    UPDATE public.store_coupons
    SET status = 'expired', is_active = false, updated_at = now()
    WHERE p_prune_missing = true
      AND source = v_clean_source
      AND is_active = true
      AND NOT (id = ANY(v_ids))
    RETURNING id
  )
  SELECT
    (SELECT COUNT(*)::int FROM time_expired) + (SELECT COUNT(*)::int FROM pruned)
  INTO v_expired;

  RETURN jsonb_build_object(
    'upserted', v_upserted,
    'expired', v_expired
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_upsert_coupons(text, text, jsonb, boolean) TO anon, authenticated, service_role;
