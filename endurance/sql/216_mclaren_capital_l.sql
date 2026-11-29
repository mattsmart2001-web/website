-- ============================================================
-- 216 McLaren, with the capital L
--
-- The manufacturer is stored as "Mclaren", so that is what the site,
-- the standings and the timing board have been showing.
--
-- It cannot be renamed on its own. 212 decides what car to print by
-- comparing an entry's car_model against the manufacturer's name: when
-- they match, the entry is carrying a bare marque rather than a car, so
-- it falls back to the nominated car. That comparison is case
-- sensitive. Eight season one entries carry the string "Mclaren", and
-- renaming the manufacturer without touching them would stop the
-- comparison matching and start printing "Mclaren" where a car name
-- belongs.
--
-- So both move together, and the eight entries keep falling back
-- exactly as they do today. Season one reads the same afterwards.
-- ============================================================

-- The entries first, matched on the old spelling while it is still the
-- manufacturer's name, so nothing is caught in between.
UPDATE entries e
SET    car_model = 'McLaren'
FROM   manufacturers m
WHERE  e.manufacturer_id = m.id
  AND  m.name = 'Mclaren'
  AND  btrim(e.car_model) = 'Mclaren';

UPDATE manufacturers
SET    name = 'McLaren'
WHERE  name = 'Mclaren';
