
-- 1. ОЧИЩЕННЯ ТАБЛИЦЬ ДЛЯ ПОВТОРНОГО ЗАПУСКУ
DROP TABLE IF EXISTS test_init CASCADE;
DROP TABLE IF EXISTS order_line CASCADE;
DROP TABLE IF EXISTS shop_order CASCADE;
DROP TABLE IF EXISTS user_payment_method CASCADE;
DROP TABLE IF EXISTS product_configuration CASCADE;
DROP TABLE IF EXISTS variation_option CASCADE;
DROP TABLE IF EXISTS variation CASCADE;
DROP TABLE IF EXISTS product_item CASCADE;
DROP TABLE IF EXISTS product CASCADE;
DROP TABLE IF EXISTS product_category CASCADE;
DROP TABLE IF EXISTS user_address CASCADE;
DROP TABLE IF EXISTS address CASCADE;
DROP TABLE IF EXISTS site_user CASCADE;


-- =============================================================================
-- Online Clothing Store - PostgreSQL schema (3NF, 8 tables, no triggers)
-- Works on PostgreSQL 12+.
-- =============================================================================
--
-- TABLES (8)
--   Customers & delivery : customer, customer_address, delivery_method
--   Catalog              : product_category, product, product_variant
--   Sales                : shop_order, order_item
--
-- RELATIONSHIPS (7 foreign keys, all simple single-column)
--   1. customer_address.customer_id     -> customer         N:1  CASCADE
--   2. product.category_id              -> product_category N:1  RESTRICT
--   3. product_variant.product_id       -> product          N:1  CASCADE
--   4. shop_order.customer_id           -> customer         N:1  RESTRICT
--   5. shop_order.delivery_method_id    -> delivery_method  N:1  RESTRICT
--   6. order_item.order_id              -> shop_order       N:1  RESTRICT
--   7. order_item.product_variant_id    -> product_variant  N:1  RESTRICT
--   Many-to-many link: shop_order M:N product_variant, resolved by order_item.
--
-- ON DELETE RULES
--   RESTRICT : reference data and anything sales history points to. Sales
--              history must never disappear; rows are switched off with
--              is_active instead of being deleted.
--   CASCADE  : only child rows that are meaningless without the parent
--              (address book of a customer, variants of a never-sold product).
--   Orders are never deleted: an order that has items cannot be removed
--   (RESTRICT on order_item.order_id). A mistaken or abandoned order is
--   cancelled (order_status = 'Cancelled'), not deleted. In production, also
--   revoke the DELETE privilege on shop_order from the application role.
--
-- NORMAL FORMS
--   1NF : every column holds one atomic value (the delivery address is split
--         into columns, not stored as one text blob); every table has a key.
--   2NF : no column depends on only part of a key. order_item has a composite
--         key (order, variant) and both qty and unit_price depend on both.
--   3NF : no column depends on another non-key column:
--         - order totals are calculated (view v_order_total), not stored;
--         - variant sku / colour / size are NOT copied into order_item (a
--           sold variant keeps its product / colour / size, see product_variant);
--         - colour and size are plain text because nothing depends on them
--           (no hex code, no size chart). If such attributes appear later,
--           they must move into their own lookup tables;
--         - brand is plain text for the same reason.
--
-- DELIBERATE SNAPSHOTS (historical facts, not duplicates)
--   - order_item.unit_price and shop_order.delivery_price: prices change over
--     time, an order keeps the price that was really charged.
--   - order_item.product_name: a product can be renamed after the sale, but
--     the order must keep the name the customer actually bought.
--   - shop_order.recipient_* / delivery_*: the address book can be edited or
--     deleted later, an order keeps where it was really sent. There is no
--     foreign key from the order to customer_address on purpose, so no
--     trigger and no composite key are needed.
-- =============================================================================

DROP VIEW  IF EXISTS v_order_total CASCADE;
DROP TABLE IF EXISTS order_item CASCADE;
DROP TABLE IF EXISTS shop_order CASCADE;
DROP TABLE IF EXISTS product_variant CASCADE;
DROP TABLE IF EXISTS product CASCADE;
DROP TABLE IF EXISTS product_category CASCADE;
DROP TABLE IF EXISTS delivery_method CASCADE;
DROP TABLE IF EXISTS customer_address CASCADE;
DROP TABLE IF EXISTS customer CASCADE;


-- #############################################################################
-- 1. CUSTOMERS & DELIVERY
-- #############################################################################

-- -----------------------------------------------------------------------------
-- customer
-- PURPOSE : registered buyer (login, order history).
-- phone_number is optional: the phone that matters for delivery is stored per
--   address / order (recipient_phone).
-- password_hash holds a salted hash, never the password itself.
-- is_active is a soft delete: a customer with orders cannot be removed because
--   sales history and accounting must be kept.
-- -----------------------------------------------------------------------------
CREATE TABLE customer (
    id            SERIAL PRIMARY KEY,
    email         VARCHAR(255) NOT NULL,
    phone_number  VARCHAR(20),
    password_hash VARCHAR(255) NOT NULL,
    first_name    VARCHAR(100) NOT NULL,
    last_name     VARCHAR(100) NOT NULL,
    is_active     BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- UNIQUE e-mail. "Anna@x.com" and "anna@x.com" are the same mailbox, so the
-- uniqueness is case-insensitive.
CREATE UNIQUE INDEX uq_customer_email ON customer (lower(email));

-- -----------------------------------------------------------------------------
-- customer_address
-- PURPOSE : the customer's address book (1 customer : N addresses).
-- WHY     : a customer has several addresses, so they cannot be columns of
--           customer. The rows are freely editable: orders keep their own copy.
-- recipient_name / recipient_phone: the buyer and the receiver can be different
--   people (gifts), so they belong to the address, not to the customer.
-- No region / country columns: the shop delivers within Ukraine and the
--   carriers need only city + street + postal code. (City is free text, so a
--   city name does NOT determine a region - the same name exists in several
--   regions. Region is simply not needed; if it is ever required, add it as a
--   separate required column or a city lookup table.)
-- RELATION: customer_id -> customer, CASCADE (an address book without its
--   owner is meaningless).
-- -----------------------------------------------------------------------------
CREATE TABLE customer_address (
    id              SERIAL PRIMARY KEY,
    customer_id     INT NOT NULL REFERENCES customer(id) ON DELETE CASCADE,
    recipient_name  VARCHAR(200) NOT NULL,
    recipient_phone VARCHAR(20)  NOT NULL,
    city            VARCHAR(100) NOT NULL,
    street_address  VARCHAR(200) NOT NULL,   -- street and building
    apartment       VARCHAR(20),             -- optional
    postal_code     VARCHAR(20)  NOT NULL
);

CREATE INDEX idx_address_customer ON customer_address (customer_id);

-- -----------------------------------------------------------------------------
-- delivery_method
-- PURPOSE : carriers / delivery options and their current price.
-- WHY     : carriers and tariffs change without code changes; the shop needs a
--           list of active options to choose from. Kept as a table (not a text
--           column of the order) so that a name and a tariff are stored once.
-- SCOPE   : every method here delivers to a street address (street + postal
--           code are required in shop_order). Branch / pickup-point delivery
--           needs a destination branch, which this schema does not model, so
--           such methods must not be added to this table. To support them, add
--           a branch reference to shop_order (and make the street optional).
-- RELATION: delivery_method 1 : N shop_order.
-- -----------------------------------------------------------------------------
CREATE TABLE delivery_method (
    id        SERIAL PRIMARY KEY,
    name      VARCHAR(100)  NOT NULL UNIQUE,
    price     DECIMAL(10,2) NOT NULL DEFAULT 0 CHECK (price >= 0),
    is_active BOOLEAN       NOT NULL DEFAULT TRUE
);


-- #############################################################################
-- 2. CATALOG
-- #############################################################################

-- -----------------------------------------------------------------------------
-- product_category
-- PURPOSE : type of clothing (T-shirts, Jeans, Jackets, Shoes...).
-- WHY     : many products share a category; the name is stored once.
--           Flat on purpose: the "for whom" split (Women / Men / Kids) is the
--           product.gender column, so there is no need for a category tree or
--           for names like "Men - Jeans" that would pack two facts into one text.
-- RELATION: product_category 1 : N product.
-- -----------------------------------------------------------------------------
CREATE TABLE product_category (
    id   SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL UNIQUE
);

-- -----------------------------------------------------------------------------
-- product
-- PURPOSE : the model the customer sees: one page, one description.
-- brand   : plain text. A brand has no attributes besides its name, so a table
--           would only hold (id, name). The price of this is no typo protection
--           ("Nike" / "nike"): the application should offer existing brands.
-- target_group : who the product is made for (Women / Men / Kids / Unisex).
--           A small fixed domain, like a status, validated by CHECK. Note that
--           Kids is an age group and the others are gender groups; for a
--           simple store this single column is enough, a finer split (age
--           group + gender) would need two columns.
-- image_url depends only on the product, so it is stored here.
-- There is no price here: the price is stored per variant.
-- is_active hides the product from the shop but keeps it in past orders.
-- RELATION: category_id -> product_category, RESTRICT.
-- -----------------------------------------------------------------------------
CREATE TABLE product (
    id          SERIAL PRIMARY KEY,
    category_id INT NOT NULL REFERENCES product_category(id) ON DELETE RESTRICT,
    brand       VARCHAR(100) NOT NULL CHECK (btrim(brand) <> ''),
    name        VARCHAR(255) NOT NULL,
    description TEXT,
    target_group VARCHAR(10) NOT NULL CHECK (target_group IN ('Women', 'Men', 'Kids', 'Unisex')),
    image_url   VARCHAR(500),
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX idx_product_category ON product (category_id);

-- -----------------------------------------------------------------------------
-- product_variant  (SKU)
-- PURPOSE : what is physically stocked and sold: one model, one colour, one size.
-- WHY     : a product has many colour/size combinations (1:N). Stock depends on
--           the whole variant, so stock_quantity lives here.
-- price   : stored per variant, because sizes or colours can cost different
--           amounts. It depends on the whole variant. If every variant of a
--           product always costs the same, move price to product instead.
-- color / size: plain text (see 3NF note in the header). Values must not be
--   blank and must not have leading / trailing spaces (CHECK). The unique
--   index below ignores letter case and spaces, so "Black", "black" and
--   " Black " cannot become two variants of the same product.
-- VARIANT IDENTITY POLICY: a (product, colour, size) combination has exactly
--   ONE permanent variant row, active or not. The unique index below counts
--   inactive rows too, on purpose, so a second row for the same combination
--   can never be created.
--   - To stop selling a variant: set is_active = FALSE (never delete it).
--   - To sell it again: set is_active = TRUE and update stock_quantity.
--   - product / colour / size of a variant must never be changed once it has
--     been sold, because old orders point to it. If the item really is a
--     different thing (another colour or size), create a new variant.
--   - sku is only the stock code of the variant, not part of its identity:
--     order_item does not copy it, so a wrongly typed sku may be corrected in
--     place. (Orders keep the product name via order_item.product_name.)
--   These are rules for the application; the database does not enforce them.
-- sku is upper case letters / digits / hyphen only, UNIQUE.
-- RELATION: product_id -> product, CASCADE (a variant cannot exist without its
--   product; the delete is still refused if the variant was ever sold, because
--   order_item references it with RESTRICT).
-- -----------------------------------------------------------------------------
CREATE TABLE product_variant (
    id             SERIAL PRIMARY KEY,
    product_id     INT NOT NULL REFERENCES product(id) ON DELETE CASCADE,
    color          VARCHAR(50)   NOT NULL CHECK (color <> '' AND color = btrim(color)),
    size           VARCHAR(20)   NOT NULL CHECK (size <> ''  AND size  = btrim(size)),
    sku            VARCHAR(50)   NOT NULL UNIQUE CHECK (sku ~ '^[A-Z0-9-]{3,50}$'),
    price          DECIMAL(10,2) NOT NULL CHECK (price >= 0),
    stock_quantity INT           NOT NULL DEFAULT 0 CHECK (stock_quantity >= 0),
    is_active      BOOLEAN       NOT NULL DEFAULT TRUE
);

-- One permanent variant per (product, colour, size) - inactive rows included
-- (see the identity policy above). The leading product_id also serves lookups
-- by product.
CREATE UNIQUE INDEX uq_variant_product_color_size
    ON product_variant (product_id, lower(btrim(color)), lower(btrim(size)));


-- #############################################################################
-- 3. SALES
-- #############################################################################

-- -----------------------------------------------------------------------------
-- shop_order  ("order" is a reserved SQL word)
-- PURPOSE : the fact of a purchase: who bought, how it is delivered, where it
--           was sent and at which stage it is.
-- recipient_* / delivery_*: snapshot of the address used at checkout (see header).
-- delivery_price: historical fact (what was charged), not a copy of
--   delivery_method.price, because the tariff changes later.
-- order_status   : fulfilment lifecycle, including Cancelled. One column, so an
--                  order cannot be "Cancelled" and "Shipped" at once.
-- payment_status : independent lifecycle of the money (two separate processes).
-- Totals are NOT stored: see view v_order_total.
-- RELATION: customer_id -> customer, delivery_method_id -> delivery_method
--   (both RESTRICT: sales history must stay).
-- -----------------------------------------------------------------------------
CREATE TABLE shop_order (
    id                   SERIAL PRIMARY KEY,
    customer_id          INT NOT NULL REFERENCES customer(id)        ON DELETE RESTRICT,
    delivery_method_id   INT NOT NULL REFERENCES delivery_method(id) ON DELETE RESTRICT,
    order_date           TIMESTAMPTZ   NOT NULL DEFAULT CURRENT_TIMESTAMP,
    delivery_price       DECIMAL(10,2) NOT NULL DEFAULT 0 CHECK (delivery_price >= 0),

    recipient_name       VARCHAR(200) NOT NULL,
    recipient_phone      VARCHAR(20)  NOT NULL,
    delivery_city        VARCHAR(100) NOT NULL,
    delivery_street      VARCHAR(200) NOT NULL,
    delivery_apartment   VARCHAR(20),
    delivery_postal_code VARCHAR(20)  NOT NULL,

    order_status         VARCHAR(30) NOT NULL DEFAULT 'Pending'
        CHECK (order_status IN ('Pending', 'Processing', 'Shipped', 'Delivered', 'Cancelled', 'Returned')),
    payment_status       VARCHAR(30) NOT NULL DEFAULT 'Pending'
        CHECK (payment_status IN ('Pending', 'Paid', 'Failed', 'Refunded'))
);

CREATE INDEX idx_order_customer        ON shop_order (customer_id);
CREATE INDEX idx_order_delivery_method ON shop_order (delivery_method_id);
CREATE INDEX idx_order_date            ON shop_order (order_date);
CREATE INDEX idx_order_status          ON shop_order (order_status);

-- -----------------------------------------------------------------------------
-- order_item
-- PURPOSE : which variants were bought and how many (resolves the many-to-many
--           relation shop_order - product_variant).
-- qty and unit_price depend on the whole key (order, variant).
-- unit_price is the price at the moment of purchase, not a copy of
--   product_variant.price, which changes over time.
-- product_name is a snapshot: products get renamed, but an order must keep the
--   name the customer bought. It is not a 3NF violation because it is a
--   historical fact, not a copy of the current name.
-- SKU, colour and size are NOT copied here: they are reachable through
--   product_variant_id, and a sold variant is never deleted and keeps its
--   product / colour / size.
-- RELATION: order_id -> shop_order, RESTRICT (an order with items cannot be
--             deleted, so sales history stays; cancel the order instead);
--           product_variant_id -> product_variant, RESTRICT.
-- -----------------------------------------------------------------------------
CREATE TABLE order_item (
    order_id           INT NOT NULL REFERENCES shop_order(id)      ON DELETE RESTRICT,
    product_variant_id INT NOT NULL REFERENCES product_variant(id) ON DELETE RESTRICT,
    product_name       VARCHAR(255) NOT NULL,
    qty                INT NOT NULL CHECK (qty > 0),
    unit_price         DECIMAL(10,2) NOT NULL CHECK (unit_price >= 0),
    PRIMARY KEY (order_id, product_variant_id)
);

CREATE INDEX idx_order_item_variant ON order_item (product_variant_id);


-- #############################################################################
-- 4. DERIVED DATA (view, not a table)
-- #############################################################################

-- Order total = sum of items + delivery. Calculated, so it can never drift
-- away from the items.
CREATE VIEW v_order_total AS
SELECT o.id AS order_id,
       COALESCE(SUM(i.qty * i.unit_price), 0)                    AS items_total,
       o.delivery_price,
       COALESCE(SUM(i.qty * i.unit_price), 0) + o.delivery_price AS order_total
FROM shop_order o
LEFT JOIN order_item i ON i.order_id = o.id
GROUP BY o.id, o.delivery_price;


-- #############################################################################
-- 5. REFERENCE DATA
-- #############################################################################

INSERT INTO delivery_method (name, price) VALUES
    ('Nova Poshta - courier to address', 120),
    ('Ukrposhta - delivery to address', 50);

INSERT INTO product_category (name) VALUES
    ('T-shirts'), ('Jeans'), ('Jackets'), ('Dresses'), ('Shoes'), ('Accessories');