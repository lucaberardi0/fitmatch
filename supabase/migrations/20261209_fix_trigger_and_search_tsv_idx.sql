-- Allow search_tsv updates on recently-updated products without changing scraper no-op suppression
CREATE OR REPLACE FUNCTION public.preserve_rich_product_metadata()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    old_gal_len int := 0;
    new_gal_len int := 0;
    old_gal_corrupted boolean := false;
BEGIN
    IF OLD.gallery_images IS NOT NULL AND jsonb_typeof(OLD.gallery_images) = 'array' THEN
        old_gal_len := jsonb_array_length(OLD.gallery_images);
        old_gal_corrupted := (
            OLD.gallery_images::text LIKE '%|%'
            OR OLD.gallery_images::text ILIKE '%productserve.com%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/h/%'
            OR OLD.gallery_images::text LIKE '%tradeinn.com/%\_1/%' ESCAPE '\'
        );
    END IF;
    IF NEW.gallery_images IS NOT NULL AND jsonb_typeof(NEW.gallery_images) = 'array' THEN
        new_gal_len := jsonb_array_length(NEW.gallery_images);
    END IF;

    IF NOT old_gal_corrupted AND new_gal_len <= 1 AND old_gal_len > new_gal_len THEN
        NEW.gallery_images := OLD.gallery_images;
    END IF;

    IF (NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '') AND OLD.image_url IS NOT NULL THEN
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
