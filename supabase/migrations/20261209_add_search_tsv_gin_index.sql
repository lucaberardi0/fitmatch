-- Build GIN full-text index after search_tsv backfill + refresh planner stats
CREATE INDEX IF NOT EXISTS idx_products_search_tsv
  ON public.products USING gin (search_tsv)
  WHERE category IS DISTINCT FROM 'non_sport';

ANALYZE public.products;
