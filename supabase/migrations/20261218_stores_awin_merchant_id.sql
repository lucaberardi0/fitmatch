-- ============================================================================
-- Add awin_merchant_id column to public.stores and populate joined Awin IT MIDs
-- ============================================================================

ALTER TABLE public.stores ADD COLUMN IF NOT EXISTS awin_merchant_id text;

UPDATE public.stores SET awin_merchant_id = '16259' WHERE id = 'cisalfa';
UPDATE public.stores SET awin_merchant_id = '16337' WHERE id = 'nike';
UPDATE public.stores SET awin_merchant_id = '77014' WHERE id = 'adidas';
UPDATE public.stores SET awin_merchant_id = '104981' WHERE id = 'bstn';
UPDATE public.stores SET awin_merchant_id = '18937' WHERE id = 'footpatrol';
UPDATE public.stores SET awin_merchant_id = '20964' WHERE id = 'solebox';
