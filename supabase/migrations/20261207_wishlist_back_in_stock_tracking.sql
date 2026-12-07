-- ============================================================================
-- FitMatch: Back-in-Stock Size Tracking on Wishlists
-- 1. Adds nullable last_size_in_stock boolean on public.wishlists
-- 2. Updates pipeline_update_wishlist_snapshot to support last_size_in_stock
-- ============================================================================

ALTER TABLE public.wishlists
    ADD COLUMN IF NOT EXISTS last_size_in_stock boolean;

CREATE OR REPLACE FUNCTION public.pipeline_update_wishlist_snapshot(
    p_secret text,
    p_wishlist_id uuid,
    p_patch jsonb
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'private'
AS $$
BEGIN
    PERFORM private.assert_pipeline_secret(p_secret);
    UPDATE public.wishlists
    SET
        current_price = COALESCE((p_patch->>'current_price')::numeric, current_price),
        store_id = COALESCE(NULLIF(p_patch->>'store_id', ''), store_id),
        store_name = COALESCE(NULLIF(p_patch->>'store_name', ''), store_name),
        discount_pct = COALESCE((p_patch->>'discount_pct')::numeric, discount_pct),
        product_url = COALESCE(NULLIF(p_patch->>'product_url', ''), product_url),
        image_url = COALESCE(NULLIF(p_patch->>'image_url', ''), image_url),
        product_id = COALESCE(NULLIF(p_patch->>'product_id', ''), product_id),
        last_size_in_stock = CASE
            WHEN p_patch ? 'last_size_in_stock' THEN (p_patch->>'last_size_in_stock')::boolean
            ELSE last_size_in_stock
        END,
        updated_at = COALESCE((p_patch->>'updated_at')::timestamptz, now())
    WHERE id = p_wishlist_id;
    RETURN FOUND;
END;
$$;

GRANT EXECUTE ON FUNCTION public.pipeline_update_wishlist_snapshot(text, uuid, jsonb) TO anon, authenticated, service_role;
