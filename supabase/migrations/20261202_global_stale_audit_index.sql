-- Fast partial index for global (cross-store) stale offer verification in price-sync-cron.yml
CREATE INDEX IF NOT EXISTS idx_store_offers_active_oldest
    ON public.store_offers (last_checked_at ASC NULLS FIRST, id ASC)
    WHERE (in_stock IS DISTINCT FROM false);
