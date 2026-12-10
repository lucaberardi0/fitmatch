-- Replace 6.8s full-table scan in store_health_metrics / get_store_health_metrics()
-- with a sub-5ms cached summary table refreshed lazily every 15 minutes (and safely guarded against 57014).

DROP INDEX IF EXISTS public.idx_store_offers_health_metrics;

CREATE TABLE IF NOT EXISTS public.store_health_metrics_cache (
  store_id text PRIMARY KEY,
  total_offers bigint NOT NULL DEFAULT 0,
  with_sizes bigint NOT NULL DEFAULT 0,
  size_coverage_pct numeric NOT NULL DEFAULT 0,
  avg_price numeric,
  avg_discount numeric,
  last_checked_at timestamp with time zone,
  refreshed_at timestamp with time zone NOT NULL DEFAULT now()
);

ALTER TABLE public.store_health_metrics_cache ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS store_health_metrics_cache_read_all ON public.store_health_metrics_cache;
CREATE POLICY store_health_metrics_cache_read_all
  ON public.store_health_metrics_cache
  FOR SELECT
  USING (true);

GRANT SELECT ON public.store_health_metrics_cache TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.refresh_store_health_metrics()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
SET statement_timeout TO '25s'
AS $function$
DECLARE
  v_now timestamp with time zone := now();
BEGIN
  WITH agg AS (
    SELECT
      store_id,
      count(*)::bigint AS total_offers,
      count(*) FILTER (WHERE available_sizes IS NOT NULL AND jsonb_array_length(available_sizes) > 0)::bigint AS with_sizes,
      round(
        count(*) FILTER (WHERE available_sizes IS NOT NULL AND jsonb_array_length(available_sizes) > 0)::numeric
        / NULLIF(count(*), 0)::numeric * 100::numeric,
        1
      ) AS size_coverage_pct,
      round(avg(current_price), 2) AS avg_price,
      round(avg(discount_pct), 1) AS avg_discount,
      max(last_checked_at) AS last_checked_at
    FROM public.store_offers
    WHERE store_id IS NOT NULL
    GROUP BY store_id
  )
  INSERT INTO public.store_health_metrics_cache (
    store_id, total_offers, with_sizes, size_coverage_pct, avg_price, avg_discount, last_checked_at, refreshed_at
  )
  SELECT
    store_id, total_offers, with_sizes, COALESCE(size_coverage_pct, 0), avg_price, avg_discount, last_checked_at, v_now
  FROM agg
  ON CONFLICT (store_id) DO UPDATE SET
    total_offers = EXCLUDED.total_offers,
    with_sizes = EXCLUDED.with_sizes,
    size_coverage_pct = EXCLUDED.size_coverage_pct,
    avg_price = EXCLUDED.avg_price,
    avg_discount = EXCLUDED.avg_discount,
    last_checked_at = EXCLUDED.last_checked_at,
    refreshed_at = EXCLUDED.refreshed_at;

  DELETE FROM public.store_health_metrics_cache c
  WHERE c.refreshed_at < v_now
    AND NOT EXISTS (SELECT 1 FROM public.store_offers o WHERE o.store_id = c.store_id LIMIT 1);
END;
$function$;

SELECT public.refresh_store_health_metrics();

CREATE OR REPLACE VIEW public.store_health_metrics AS
SELECT
  store_id,
  total_offers,
  with_sizes,
  size_coverage_pct,
  avg_price,
  avg_discount,
  last_checked_at
FROM public.store_health_metrics_cache;

CREATE OR REPLACE FUNCTION public.get_store_health_metrics()
RETURNS TABLE(
  store_id text,
  total_offers bigint,
  with_sizes bigint,
  size_coverage_pct numeric,
  avg_price numeric,
  avg_discount numeric,
  last_checked_at timestamp with time zone
)
LANGUAGE plpgsql
VOLATILE SECURITY DEFINER
SET search_path TO 'public'
SET statement_timeout TO '15s'
AS $function$
DECLARE
  v_last_refresh timestamp with time zone;
BEGIN
  SELECT max(c.refreshed_at) INTO v_last_refresh FROM public.store_health_metrics_cache c;
  IF v_last_refresh IS NULL OR v_last_refresh < now() - interval '15 minutes' THEN
    BEGIN
      PERFORM public.refresh_store_health_metrics();
    EXCEPTION WHEN OTHERS THEN
      -- Serve cached metrics cleanly if a concurrent refresh/sync hits lock or statement timeout
      NULL;
    END;
  END IF;

  RETURN QUERY
  SELECT
    c.store_id,
    c.total_offers,
    c.with_sizes,
    c.size_coverage_pct,
    c.avg_price,
    c.avg_discount,
    c.last_checked_at
  FROM public.store_health_metrics_cache c
  ORDER BY c.total_offers DESC;
END;
$function$;
