-- R1 expand (drill 4): new column next to the old one. Nullable: R0 does not write it.
ALTER TABLE orders ADD COLUMN email text;
UPDATE orders SET email = customer_email WHERE email IS NULL;
