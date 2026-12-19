-- R3 contract (drill 4): no running version and no allowed rollback target (R2)
-- uses customer_email any more.
ALTER TABLE orders DROP COLUMN customer_email;
