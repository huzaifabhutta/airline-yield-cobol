-- Load both days' fixed-width VK files and ask a product-management question:
-- which selling prices moved overnight, and by how much?

CREATE TABLE raw_1215(line TEXT);
CREATE TABLE raw_1216(line TEXT);
.separator "\t"
.import out/vk_2026-12-15.dat raw_1215
.import out/vk_2026-12-16.dat raw_1216

-- Same record layout as the COBOL FD for VKNEW
CREATE VIEW vk AS
SELECT day,
       substr(line,  1, 3)                    AS carrier,
       CAST(substr(line, 4, 4) AS INTEGER)    AS flight,
       substr(line,  8, 8)                    AS dep_date,
       substr(line, 16, 3) || '-' || substr(line, 19, 3) AS route,
       substr(line, 22, 3)                    AS pax,
       CAST(substr(line, 25, 9) AS INTEGER) / 100.0 AS ek,
       CAST(substr(line, 43, 9) AS INTEGER) / 100.0 AS vk,
       substr(line, 52, 4)                    AS rule
FROM (SELECT '2026-12-15' AS day, line FROM raw_1215
      UNION ALL
      SELECT '2026-12-16', line FROM raw_1216);

.mode column
.headers on
SELECT t.carrier || t.flight AS flight, t.dep_date, t.route, t.pax,
       y.vk AS vk_yesterday, t.vk AS vk_today,
       printf('%+.2f', t.vk - y.vk) AS delta,
       printf('%.1f%%', 100.0 * (t.vk - t.ek) / t.vk) AS margin_today
FROM vk t
JOIN vk y USING (carrier, flight, dep_date, route, pax)
WHERE t.day = '2026-12-16' AND y.day = '2026-12-15' AND t.vk <> y.vk
ORDER BY abs(t.vk - y.vk) DESC;
