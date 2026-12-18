-- Repair truncated CDN image URLs (Adidas w_1080), Alltricks no-image placeholders,
-- and incomplete Nike template URLs across store_offers and products.

-- 1. Restore store_offers.image_url from first valid entry in own gallery_images
WITH first_valid_gallery AS (
  SELECT
    so.id,
    (
      SELECT g.val
      FROM jsonb_array_elements_text(so.gallery_images) WITH ORDINALITY AS g(val, ord)
      WHERE g.val ~* '^https?://'
        AND g.val !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
        AND g.val !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
      ORDER BY g.ord
      LIMIT 1
    ) AS good_url
  FROM store_offers so
  WHERE so.gallery_images IS NOT NULL
    AND jsonb_typeof(so.gallery_images) = 'array'
    AND jsonb_array_length(so.gallery_images) > 0
    AND (
      so.image_url IS NULL
      OR trim(so.image_url) = ''
      OR so.image_url !~* '^https?://'
      OR so.image_url ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
      OR so.image_url ~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
    )
)
UPDATE store_offers so
SET image_url = fvg.good_url
FROM first_valid_gallery fvg
WHERE so.id = fvg.id
  AND fvg.good_url IS NOT NULL;

-- 2. Null out any store_offers.image_url that is still truncated or a placeholder
UPDATE store_offers
SET image_url = NULL
WHERE image_url IS NOT NULL
  AND (
    trim(image_url) = ''
    OR image_url !~* '^https?://'
    OR image_url ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
    OR image_url ~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
  );

-- 3. Backfill products.image_url where NULL/empty/truncated/placeholder from best valid in-stock offer
WITH best_prod_img AS (
  SELECT DISTINCT ON (so.product_id)
    so.product_id,
    so.image_url AS good_url
  FROM store_offers so
  WHERE so.in_stock = true
    AND so.image_url IS NOT NULL
    AND so.image_url ~* '^https?://'
    AND so.image_url !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
    AND so.image_url !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
  ORDER BY so.product_id, so.current_price ASC NULLS LAST
)
UPDATE products p
SET image_url = bpi.good_url, updated_at = now()
FROM best_prod_img bpi
WHERE p.id = bpi.product_id
  AND (
    p.image_url IS NULL
    OR trim(p.image_url) = ''
    OR p.image_url !~* '^https?://'
    OR p.image_url ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
    OR p.image_url ~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
  );

-- 4. Null out remaining invalid products.image_url that have no valid sibling offer yet
UPDATE products
SET image_url = NULL, updated_at = now()
WHERE image_url IS NOT NULL
  AND (
    trim(image_url) = ''
    OR image_url !~* '^https?://'
    OR image_url ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
    OR image_url ~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
  );

-- 5. Update preserve_rich_offer_metadata() trigger so it NEVER preserves truncated/placeholder OLD.image_url or corrupted gallery_images
CREATE OR REPLACE FUNCTION public.preserve_rich_offer_metadata()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    old_sizes_len int := 0;
    new_sizes_len int := 0;
    old_gal_len int := 0;
    new_gal_len int := 0;
    old_gal_corrupted boolean := false;
    old_img_valid boolean := false;
BEGIN
    IF OLD.available_sizes IS NOT NULL AND jsonb_typeof(OLD.available_sizes) = 'array' THEN
        old_sizes_len := jsonb_array_length(OLD.available_sizes);
    END IF;
    IF NEW.available_sizes IS NOT NULL AND jsonb_typeof(NEW.available_sizes) = 'array' THEN
        new_sizes_len := jsonb_array_length(NEW.available_sizes);
    END IF;

    IF NEW.in_stock IS DISTINCT FROM false AND new_sizes_len = 0 AND old_sizes_len > 0 THEN
        NEW.available_sizes := OLD.available_sizes;
    END IF;

    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
        old_gal_corrupted := (
            OLD.gallery_images::text LIKE '%|%'
            OR OLD.gallery_images::text ILIKE '%productserve.com%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/h/%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/%\_1/%' ESCAPE '\'
            OR OLD.gallery_images::text ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/images/w_[0-9]+"|placeholder)'
        );
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    IF NOT old_gal_corrupted AND old_gal_len > 1 AND new_gal_len <= 1 THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    old_img_valid := (
        OLD.image_url IS NOT NULL
        AND BTRIM(OLD.image_url) <> ''
        AND OLD.image_url ~* '^https?://'
        AND OLD.image_url !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
        AND OLD.image_url !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
    );

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND old_img_valid THEN
        NEW.image_url := OLD.image_url;
    END IF;

    RETURN NEW;
END;
$function$;

-- 6. Update preserve_rich_product_metadata() trigger with the same image validity guard
CREATE OR REPLACE FUNCTION public.preserve_rich_product_metadata()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    old_gal_len int := 0;
    new_gal_len int := 0;
    old_gal_corrupted boolean := false;
    old_img_valid boolean := false;
BEGIN
    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
        old_gal_corrupted := (
            OLD.gallery_images::text LIKE '%|%'
            OR OLD.gallery_images::text ILIKE '%productserve.com%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/h/%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/%\_1/%' ESCAPE '\'
            OR OLD.gallery_images::text ~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/images/w_[0-9]+"|placeholder)'
        );
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    IF NOT old_gal_corrupted AND new_gal_len <= 1 AND old_gal_len > new_gal_len THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    old_img_valid := (
        OLD.image_url IS NOT NULL
        AND BTRIM(OLD.image_url) <> ''
        AND OLD.image_url ~* '^https?://'
        AND OLD.image_url !~* '(no[-_]?image|default[-_]?img|missing[-_]?image|/blank\.|/spacer\.|/1x1\.|blank\.gif|pixel\.gif|spacer\.gif|placeholder)'
        AND OLD.image_url !~* '(/images/w_\d+|/image/upload/[^/]+|/cdn-cgi/image/[^/]+)$|/a/images/[^/]+/u_[0-9a-f-]+(\?|$)'
    );

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND old_img_valid THEN
        NEW.image_url := OLD.image_url;
    END IF;

    IF NEW.embedding IS NULL AND OLD.embedding IS NOT NULL THEN
        NEW.embedding := OLD.embedding;
    END IF;

    IF OLD.updated_at IS NOT NULL
       AND OLD.updated_at >= NOW() - INTERVAL '24 hours'
       AND NEW.canonical_name IS NOT DISTINCT FROM OLD.canonical_name
       AND NEW.brand IS NOT DISTINCT FROM OLD.brand
       AND NEW.category IS NOT DISTINCT FROM OLD.category
       AND NEW.gender IS NOT DISTINCT FROM OLD.gender
       AND NEW.image_url IS NOT DISTINCT FROM OLD.image_url
       AND NEW.gallery_images IS NOT DISTINCT FROM OLD.gallery_images
       AND NEW.embedding IS NOT DISTINCT FROM OLD.embedding
       AND NEW.search_tsv IS NOT DISTINCT FROM OLD.search_tsv
    THEN
        RETURN NULL;
    END IF;

    RETURN NEW;
END;
$function$;
