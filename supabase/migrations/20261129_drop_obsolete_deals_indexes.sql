-- ============================================================================
-- FitMatch: Drop obsolete v1 deals/showcase indexes & harmful MV indexes
-- ============================================================================

DROP INDEX IF EXISTS public.idx_mv_deals_catalog_v2_store_score;
DROP INDEX IF EXISTS public.idx_mv_deals_catalog_v2_sizes_gin;
DROP INDEX IF EXISTS public.idx_store_offers_deals_fast;
DROP INDEX IF EXISTS public.idx_store_offers_home_showcase;
