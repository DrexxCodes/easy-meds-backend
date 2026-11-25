-- Product images live in a public Supabase Storage bucket. The API hands out short-lived signed upload URLs
-- for keys it chose, so no storage policies are needed: the browser never holds a token that can write elsewhere.
-- The bucket itself enforces the size limit and the allowed types, whatever the browser sends.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('product-images', 'product-images', true, 2097152, ARRAY['image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO UPDATE
  SET public = EXCLUDED.public, file_size_limit = EXCLUDED.file_size_limit, allowed_mime_types = EXCLUDED.allowed_mime_types;
