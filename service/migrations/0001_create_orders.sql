-- 0001: orders and their line items.
CREATE TABLE orders (
    id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_email text        NOT NULL,
    status         text        NOT NULL DEFAULT 'created',
    total_cents    bigint      NOT NULL CHECK (total_cents >= 0),
    currency       text        NOT NULL DEFAULT 'EUR',
    created_at     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE order_items (
    order_id         uuid   NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    line             int    NOT NULL,
    sku              text   NOT NULL,
    quantity         int    NOT NULL CHECK (quantity > 0),
    unit_price_cents bigint NOT NULL CHECK (unit_price_cents >= 0),
    PRIMARY KEY (order_id, line)
);

-- Keyset pagination: newest first.
CREATE INDEX orders_created_at_id_idx ON orders (created_at DESC, id DESC);
