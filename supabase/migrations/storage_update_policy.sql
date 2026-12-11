-- Permite actualizar archivos existentes en product-images (necesario para upsert de logos)
CREATE POLICY "Allow public updates"
ON storage.objects
FOR UPDATE
USING (bucket_id = 'product-images')
WITH CHECK (bucket_id = 'product-images');
