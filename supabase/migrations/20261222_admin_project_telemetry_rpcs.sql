-- ============================================================================
-- FitMatchAdmin Control Center: Read-Only Telemetry & Secret-Protected Admin RPCs
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_admin_project_snapshot_v1()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'cron', 'pg_temp'
SET statement_timeout TO '25s'
AS $$
DECLARE
  v_db_size_mb numeric := 0;
  v_top_tables jsonb := '[]'::jsonb;
  v_catalog jsonb := '{}'::jsonb;
  v_engagement jsonb := '{}'::jsonb;
  v_affiliate jsonb := '{}'::jsonb;
  v_daily_chats jsonb := '[]'::jsonb;
  v_cron_jobs jsonb := '[]'::jsonb;
BEGIN
  -- 1. Database size & top 10 relations (tables + materialized views)
  v_db_size_mb := ROUND(pg_database_size(current_database()) / (1024.0 * 1024.0), 2);

  SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb)
  INTO v_top_tables
  FROM (
    SELECT
      c.relname AS table_name,
      CASE WHEN c.relkind = 'm' THEN 'mv' ELSE 'table' END AS kind,
      ROUND(pg_total_relation_size(c.oid) / (1024.0 * 1024.0), 2) AS size_mb,
      GREATEST(COALESCE(c.reltuples, 0)::bigint, 0) AS approx_rows
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind IN ('r', 'm')
    ORDER BY pg_total_relation_size(c.oid) DESC
    LIMIT 10
  ) t;

  -- 2. Catalog, freshness, stores & coupons metrics
  WITH prod_stats AS (
    SELECT
      COUNT(*)::bigint AS total_products,
      COUNT(*) FILTER (WHERE embedding IS NOT NULL)::bigint AS products_with_embedding,
      COUNT(*) FILTER (WHERE image_url IS NULL OR btrim(image_url) = '')::bigint AS products_missing_image
    FROM public.products
  ),
  offer_stats AS (
    SELECT
      COUNT(*)::bigint AS total_offers,
      COUNT(*) FILTER (WHERE in_stock IS DISTINCT FROM false)::bigint AS offers_in_stock,
      COUNT(*) FILTER (WHERE in_stock = false)::bigint AS offers_out_of_stock,
      COUNT(*) FILTER (
        WHERE available_sizes IS NOT NULL
          AND jsonb_typeof(available_sizes) = 'array'
          AND jsonb_array_length(available_sizes) > 0
      )::bigint AS offers_with_sizes,
      COUNT(*) FILTER (WHERE last_checked_at >= NOW() - INTERVAL '24 hours')::bigint AS offers_checked_24h,
      COUNT(*) FILTER (WHERE last_checked_at >= NOW() - INTERVAL '7 days')::bigint AS offers_checked_7d,
      COUNT(*) FILTER (WHERE last_checked_at IS NULL OR last_checked_at < NOW() - INTERVAL '7 days')::bigint AS offers_stale_7d,
      MAX(last_checked_at) AS latest_offer_check_at
    FROM public.store_offers
  ),
  cluster_stats AS (
    SELECT
      COUNT(*)::bigint AS active_products,
      COUNT(*) FILTER (WHERE offer_cnt >= 2)::bigint AS multi_store_products,
      COALESCE(ROUND(AVG(offer_cnt)::numeric, 2), 0) AS avg_offers_per_product
    FROM (
      SELECT product_id, COUNT(DISTINCT store_id) AS offer_cnt
      FROM public.store_offers
      WHERE in_stock IS DISTINCT FROM false
      GROUP BY product_id
    ) s
  ),
  store_stats AS (
    SELECT
      COUNT(*)::bigint AS total_stores,
      COUNT(*) FILTER (WHERE awin_merchant_id IS NOT NULL AND btrim(awin_merchant_id) <> '')::bigint AS awin_stores_count
    FROM public.stores
  ),
  coupon_stats AS (
    SELECT
      COUNT(*) FILTER (WHERE is_active = true AND (ends_at IS NULL OR ends_at > NOW()))::bigint AS active_coupons_count,
      COUNT(*) FILTER (
        WHERE is_active = true
          AND (ends_at IS NULL OR ends_at > NOW())
          AND code IS NOT NULL AND btrim(code) <> ''
      )::bigint AS coupons_with_code_count,
      COUNT(*) FILTER (
        WHERE is_active = true
          AND ends_at IS NOT NULL
          AND ends_at > NOW()
          AND ends_at <= NOW() + INTERVAL '48 hours'
      )::bigint AS expiring_coupons_48h
    FROM public.store_coupons
  )
  SELECT jsonb_build_object(
    'total_products', p.total_products,
    'active_products', cl.active_products,
    'multi_store_products', cl.multi_store_products,
    'avg_offers_per_product', cl.avg_offers_per_product,
    'products_with_embedding', p.products_with_embedding,
    'products_missing_image', p.products_missing_image,
    'total_offers', o.total_offers,
    'offers_in_stock', o.offers_in_stock,
    'offers_out_of_stock', o.offers_out_of_stock,
    'offers_with_sizes', o.offers_with_sizes,
    'offers_checked_24h', o.offers_checked_24h,
    'offers_checked_7d', o.offers_checked_7d,
    'offers_stale_7d', o.offers_stale_7d,
    'latest_offer_check_at', o.latest_offer_check_at,
    'price_history_points', (SELECT COUNT(*)::bigint FROM public.price_history),
    'total_stores', st.total_stores,
    'awin_stores_count', st.awin_stores_count,
    'active_coupons_count', cp.active_coupons_count,
    'coupons_with_code_count', cp.coupons_with_code_count,
    'expiring_coupons_48h', cp.expiring_coupons_48h
  )
  INTO v_catalog
  FROM prod_stats p, offer_stats o, cluster_stats cl, store_stats st, coupon_stats cp;

  -- 3. Aggregate engagement metrics (strictly zero PII)
  SELECT jsonb_build_object(
    'total_users', (SELECT COUNT(*)::bigint FROM auth.users),
    'active_users_7d', (SELECT COUNT(*)::bigint FROM auth.users WHERE last_sign_in_at >= NOW() - INTERVAL '7 days'),
    'active_users_30d', (SELECT COUNT(*)::bigint FROM auth.users WHERE last_sign_in_at >= NOW() - INTERVAL '30 days'),
    'device_tokens_count', (SELECT COUNT(*)::bigint FROM public.device_tokens),
    'wishlists_count', (SELECT COUNT(*)::bigint FROM public.wishlists),
    'active_price_alerts', (SELECT COUNT(*)::bigint FROM public.wishlists WHERE is_alert_enabled = true AND target_alert_price IS NOT NULL),
    'collections_count', (SELECT COUNT(*)::bigint FROM public.collections),
    'followed_stores_count', (SELECT COUNT(*)::bigint FROM public.followed_stores),
    'chat_sessions_total', (SELECT COUNT(*)::bigint FROM public.chat_sessions),
    'chat_sessions_7d', (SELECT COUNT(*)::bigint FROM public.chat_sessions WHERE created_at >= NOW() - INTERVAL '7 days'),
    'chat_sessions_24h', (SELECT COUNT(*)::bigint FROM public.chat_sessions WHERE created_at >= NOW() - INTERVAL '24 hours'),
    'chat_messages_total', (SELECT COUNT(*)::bigint FROM public.chat_messages),
    'search_cache_entries', (SELECT COUNT(*)::bigint FROM public.smart_search_cache),
    'notifications_total', (SELECT COUNT(*)::bigint FROM public.notifications),
    'notifications_7d', (SELECT COUNT(*)::bigint FROM public.notifications WHERE created_at >= NOW() - INTERVAL '7 days'),
    'recent_activity_7d', (SELECT COUNT(*)::bigint FROM public.recent_activity WHERE created_at >= NOW() - INTERVAL '7 days'),
    'feedback_total', (SELECT COUNT(*)::bigint FROM public.search_feedback),
    'feedback_positive', (SELECT COUNT(*)::bigint FROM public.search_feedback WHERE lower(COALESCE(feedback_type, '')) = 'positive'),
    'feedback_negative', (SELECT COUNT(*)::bigint FROM public.search_feedback WHERE lower(COALESCE(feedback_type, '')) = 'negative'),
    'store_reports_total', (SELECT COUNT(*)::bigint FROM public.store_reports),
    'store_reports_7d', (SELECT COUNT(*)::bigint FROM public.store_reports WHERE created_at >= NOW() - INTERVAL '7 days'),
    'store_reviews_total', (SELECT COUNT(*)::bigint FROM public.store_reviews)
  )
  INTO v_engagement;

  -- 4. Affiliate click monetization breakdown (separating test clicks from real clicks)
  WITH classified AS (
    SELECT
      store_id,
      created_at,
      COALESCE(source, '') IN ('unit_test', 'test_runner', 'verify') AS is_test,
      CASE
        WHEN COALESCE(monetized_url, '') ILIKE '%awin1.com%' OR COALESCE(monetized_url, '') ILIKE '%zenaps%' THEN 'awin'
        WHEN COALESCE(monetized_url, '') ILIKE '%viglink%' OR COALESCE(monetized_url, '') ILIKE '%sovrn%' THEN 'sovrn'
        ELSE 'direct'
      END AS network
    FROM public.affiliate_clicks
  ),
  totals AS (
    SELECT
      COUNT(*)::bigint AS total_clicks,
      COUNT(*) FILTER (WHERE NOT is_test)::bigint AS real_clicks_total,
      COUNT(*) FILTER (WHERE NOT is_test AND created_at >= NOW() - INTERVAL '7 days')::bigint AS real_clicks_7d,
      COUNT(*) FILTER (WHERE NOT is_test AND created_at >= NOW() - INTERVAL '24 hours')::bigint AS real_clicks_24h,
      COUNT(*) FILTER (WHERE is_test)::bigint AS test_clicks_total
    FROM classified
  ),
  by_net AS (
    SELECT jsonb_build_object(
      'awin', COUNT(*) FILTER (WHERE NOT is_test AND network = 'awin')::bigint,
      'sovrn', COUNT(*) FILTER (WHERE NOT is_test AND network = 'sovrn')::bigint,
      'direct', COUNT(*) FILTER (WHERE NOT is_test AND network = 'direct')::bigint
    ) AS net_map
    FROM classified
  ),
  by_store AS (
    SELECT COALESCE(jsonb_object_agg(store_id, cnt), '{}'::jsonb) AS store_map
    FROM (
      SELECT store_id, COUNT(*)::bigint AS cnt
      FROM classified
      WHERE NOT is_test AND store_id IS NOT NULL AND btrim(store_id) <> ''
      GROUP BY store_id
      ORDER BY cnt DESC
    ) s
  ),
  daily AS (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'day', to_char(d.day, 'YYYY-MM-DD'),
      'real_clicks', COALESCE(c.real_cnt, 0),
      'total_clicks', COALESCE(c.total_cnt, 0)
    ) ORDER BY d.day), '[]'::jsonb) AS daily_arr
    FROM generate_series(current_date - 13, current_date, '1 day'::interval) AS d(day)
    LEFT JOIN (
      SELECT
        created_at::date AS day,
        COUNT(*) FILTER (WHERE NOT is_test)::bigint AS real_cnt,
        COUNT(*)::bigint AS total_cnt
      FROM classified
      WHERE created_at >= current_date - 13
      GROUP BY created_at::date
    ) c ON c.day = d.day::date
  )
  SELECT jsonb_build_object(
    'total_clicks', t.total_clicks,
    'real_clicks_total', t.real_clicks_total,
    'real_clicks_7d', t.real_clicks_7d,
    'real_clicks_24h', t.real_clicks_24h,
    'test_clicks_total', t.test_clicks_total,
    'by_network', bn.net_map,
    'by_store', bs.store_map,
    'daily_clicks_14d', dy.daily_arr
  )
  INTO v_affiliate
  FROM totals t, by_net bn, by_store bs, daily dy;

  -- 5. Daily chat sessions trend (last 14 days)
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'day', to_char(d.day, 'YYYY-MM-DD'),
    'sessions', COALESCE(c.cnt, 0)
  ) ORDER BY d.day), '[]'::jsonb)
  INTO v_daily_chats
  FROM generate_series(current_date - 13, current_date, '1 day'::interval) AS d(day)
  LEFT JOIN (
    SELECT created_at::date AS day, COUNT(*)::bigint AS cnt
    FROM public.chat_sessions
    WHERE created_at >= current_date - 13
    GROUP BY created_at::date
  ) c ON c.day = d.day::date;

  -- 6. pg_cron jobs & latest execution status (safe fallback if cron schema inaccessible)
  BEGIN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'jobid', j.jobid,
      'jobname', j.jobname,
      'schedule', j.schedule,
      'active', j.active,
      'last_status', r.status,
      'last_start_time', r.start_time,
      'last_duration_sec', CASE
        WHEN r.start_time IS NOT NULL AND r.end_time IS NOT NULL
          THEN ROUND(EXTRACT(EPOCH FROM (r.end_time - r.start_time))::numeric, 2)
        ELSE NULL
      END,
      'return_message', r.return_message
    ) ORDER BY j.jobid), '[]'::jsonb)
    INTO v_cron_jobs
    FROM cron.job j
    LEFT JOIN LATERAL (
      SELECT status, start_time, end_time, return_message
      FROM cron.job_run_details d
      WHERE d.jobid = j.jobid
      ORDER BY d.start_time DESC
      LIMIT 1
    ) r ON true;
  EXCEPTION WHEN OTHERS THEN
    v_cron_jobs := '[]'::jsonb;
  END;

  RETURN jsonb_build_object(
    'captured_at', NOW(),
    'database', jsonb_build_object(
      'db_size_mb', v_db_size_mb,
      'limit_mb', 500,
      'top_tables', v_top_tables
    ),
    'catalog', v_catalog,
    'engagement', v_engagement,
    'affiliate', v_affiliate,
    'daily_chats_14d', v_daily_chats,
    'cron_jobs', v_cron_jobs
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_admin_project_snapshot_v1() TO anon, authenticated, service_role;


CREATE OR REPLACE FUNCTION public.admin_get_moderation_feed_v1(
  p_secret text,
  p_limit integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
DECLARE
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 50), 200));
  v_feedbacks jsonb := '[]'::jsonb;
  v_reports jsonb := '[]'::jsonb;
  v_reviews jsonb := '[]'::jsonb;
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb)
  INTO v_feedbacks
  FROM (
    SELECT
      id,
      query,
      feedback_type,
      comment,
      product_evaluations,
      created_at
    FROM public.search_feedback
    ORDER BY created_at DESC
    LIMIT v_limit
  ) t;

  SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb)
  INTO v_reports
  FROM (
    SELECT
      id,
      store_id,
      store_name,
      reason,
      details,
      created_at
    FROM public.store_reports
    ORDER BY created_at DESC
    LIMIT v_limit
  ) t;

  SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb)
  INTO v_reviews
  FROM (
    SELECT
      id,
      store_id,
      author_name,
      rating,
      review_text,
      created_at
    FROM public.store_reviews
    ORDER BY created_at DESC
    LIMIT v_limit
  ) t;

  RETURN jsonb_build_object(
    'feedbacks', v_feedbacks,
    'store_reports', v_reports,
    'store_reviews', v_reviews
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_get_moderation_feed_v1(text, integer) TO anon, authenticated, service_role;


CREATE OR REPLACE FUNCTION public.admin_delete_failed_sessions_v1(
  p_secret text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
DECLARE
  v_deleted integer := 0;
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);

  DELETE FROM public.sync_sessions
  WHERE status = 'failed';

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN v_deleted;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_delete_failed_sessions_v1(text) TO anon, authenticated, service_role;


CREATE OR REPLACE FUNCTION public.admin_refresh_store_health_v1(
  p_secret text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
BEGIN
  PERFORM private.assert_pipeline_secret(p_secret);
  PERFORM public.refresh_store_health_metrics();
  RETURN true;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_refresh_store_health_v1(text) TO anon, authenticated, service_role;
