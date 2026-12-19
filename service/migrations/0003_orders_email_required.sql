-- R2 switch (drill 4): rows written by R0 pods during R1's canary have no email yet.
UPDATE orders SET email = customer_email WHERE email IS NULL;
ALTER TABLE orders ALTER COLUMN email SET NOT NULL;
-- R2 stops writing customer_email; it must accept NULL now.
ALTER TABLE orders ALTER COLUMN customer_email DROP NOT NULL;
