-- Asigna el peso a los productos que Edwin cargó en articulos_sin_peso_diservenca.xlsx. AN-33358, AN-083 y
-- CAN 208 se quedan sin peso (no traían valor en el Excel). SPRAYNBT y SPRAYNMT también se actualizan de
-- nombre/presentación: Edwin los dejó como "SPRAY NEGRO BRILLANTE/MATE MARCA TITANIUM 400 ML" · X1 (antes
-- tenían "...400 ML CAJA X12" · CAJA X12) — se guarda tal como él los puso en el Excel.
UPDATE products SET weight_kg = 8.5 WHERE sku = 'AN LIG 350';
UPDATE products SET weight_kg = 11.3 WHERE sku = 'RS-10W40';
UPDATE products SET weight_kg = 202 WHERE sku = 'TR208-15';
UPDATE products SET weight_kg = 202 WHERE sku = 'NT208-50';
UPDATE products SET weight_kg = 15.5 WHERE sku = 'RS-15W40 4L';
UPDATE products SET weight_kg = 7 WHERE sku = 'GRAS-7';
UPDATE products SET weight_kg = 16 WHERE sku = 'GRA-16';
UPDATE products SET weight_kg = 11.3 WHERE sku = 'GRA-2.8';
UPDATE products SET weight_kg = 11.3 WHERE sku = 'TITANIUM';
UPDATE products SET weight_kg = 19.1 WHERE sku = 'NP-VAL85';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAYBBT';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAYGMT';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAY GRIS';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAYATP';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAY AT';
UPDATE products SET weight_kg = 4 WHERE sku = 'SPRAY N';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAY ATP';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAY FRE';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAY MANZ';
UPDATE products SET weight_kg = 4.8 WHERE sku = 'SPRAY 5X1';
UPDATE products SET weight_kg = 4.8, name = 'SPRAY NEGRO BRILLANTE MARCA TITANIUM 400 ML', presentation = 'X1' WHERE sku = 'SPRAYNBT';
UPDATE products SET weight_kg = 4.8, name = 'SPRAY NEGRO MATE MARCA TITANIUM 400 ML CAJA', presentation = 'X1' WHERE sku = 'SPRAYNMT';
