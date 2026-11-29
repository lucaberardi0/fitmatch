-- Fix collections and wishlists RLS policies to allow anon/guest and backend operations on unowned records (user_id IS NULL)
-- while maintaining strict user isolation for authenticated users (auth.uid() = user_id).

BEGIN;

DROP POLICY IF EXISTS "User access collections" ON public.collections;
DROP POLICY IF EXISTS "Anon access collections" ON public.collections;

CREATE POLICY "User access collections"
  ON public.collections
  FOR ALL
  TO authenticated
  USING (auth.uid() = user_id OR user_id IS NULL)
  WITH CHECK (auth.uid() = user_id OR user_id IS NULL);

CREATE POLICY "Anon access collections"
  ON public.collections
  FOR ALL
  TO anon
  USING (user_id IS NULL)
  WITH CHECK (user_id IS NULL);

DROP POLICY IF EXISTS "User access wishlists" ON public.wishlists;
DROP POLICY IF EXISTS "Anon access wishlists" ON public.wishlists;

CREATE POLICY "User access wishlists"
  ON public.wishlists
  FOR ALL
  TO authenticated
  USING (auth.uid() = user_id OR user_id IS NULL)
  WITH CHECK (auth.uid() = user_id OR user_id IS NULL);

CREATE POLICY "Anon access wishlists"
  ON public.wishlists
  FOR ALL
  TO anon
  USING (user_id IS NULL)
  WITH CHECK (user_id IS NULL);

COMMIT;
