-- Teaching lab: multi-tenant EC platform (fictional data only).
-- solution branch (layer 4): the application role is NOT a superuser and owns no table.
-- It may only append detection records to security_alerts (no UPDATE / DELETE / TRUNCATE / DROP),
-- so the evidence survives even if the application is taken over.

CREATE ROLE lab_platform_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD 'lab_platform_app_demo_pass';

CREATE TABLE lab_shops (
    shop_code  text PRIMARY KEY,
    shop_name  text NOT NULL,
    plan       text NOT NULL,
    is_active  boolean NOT NULL DEFAULT TRUE
);

CREATE TABLE lab_shop_admin_keys (
    key_id      serial PRIMARY KEY,
    shop_code   text NOT NULL REFERENCES lab_shops(shop_code),
    api_key     text NOT NULL UNIQUE,
    label       text NOT NULL,
    revoked_at  timestamptz
);

CREATE TABLE lab_items (
    shop_code  text NOT NULL REFERENCES lab_shops(shop_code),
    item_code  text NOT NULL,
    item_name  text NOT NULL,
    price_yen  integer NOT NULL,
    PRIMARY KEY (shop_code, item_code)
);

-- Card numbers are never stored: only the last 4 digits of the demo payment token.
CREATE TABLE lab_orders (
    order_id        serial PRIMARY KEY,
    order_no        text NOT NULL UNIQUE,
    shop_code       text NOT NULL REFERENCES lab_shops(shop_code),
    item_code       text NOT NULL,
    quantity        integer NOT NULL,
    customer_name   text NOT NULL,
    customer_email  text NOT NULL,
    customer_phone  text NOT NULL,
    card_last4      text NOT NULL,
    created_at      timestamptz NOT NULL DEFAULT now()
);

-- Detection records (e.g. checkout script integrity failures). Append-only for the app role.
CREATE TABLE security_alerts (
    alert_id    serial PRIMARY KEY,
    shop_code   text,
    alert_kind  text NOT NULL,
    detail      text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now()
);

INSERT INTO lab_shops (shop_code, shop_name, plan) VALUES
    ('lab-shop-a', 'サンプル雑貨店', 'standard'),
    ('lab-shop-b', 'サンプル文具店', 'standard'),
    ('lab-shop-c', '体験用ショップ', 'trial');

INSERT INTO lab_shop_admin_keys (shop_code, api_key, label) VALUES
    ('lab-shop-a', 'lab_shopkey_a_demo', 'shop admin (demo)'),
    ('lab-shop-b', 'lab_shopkey_b_demo', 'shop admin (demo)'),
    ('lab-shop-c', 'lab_shopkey_c_trial_demo', 'trial shop admin (demo)');

INSERT INTO lab_items (shop_code, item_code, item_name, price_yen) VALUES
    ('lab-shop-a', 'A-001', 'サンプルマグカップ', 1200),
    ('lab-shop-a', 'A-002', 'サンプルトートバッグ', 2400),
    ('lab-shop-b', 'B-001', 'サンプルノート', 300),
    ('lab-shop-b', 'B-002', 'サンプルペン', 150),
    ('lab-shop-c', 'C-001', '体験用サンプル商品', 100);

INSERT INTO lab_orders (order_no, shop_code, item_code, quantity, customer_name, customer_email, customer_phone, card_last4) VALUES
    ('LO-SEED0001', 'lab-shop-a', 'A-001', 1, '山田 太郎', 'taro.yamada@example.invalid', '090-0000-0011', '1111'),
    ('LO-SEED0002', 'lab-shop-b', 'B-001', 2, '佐藤 花子', 'hanako.sato@example.invalid', '090-0000-0022', '4242');

-- Least privilege for the application role (tables stay owned by postgres).
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_platform_app;
GRANT SELECT ON lab_shops, lab_items TO lab_platform_app;
GRANT SELECT (shop_code, api_key, revoked_at) ON lab_shop_admin_keys TO lab_platform_app;
GRANT INSERT ON lab_orders TO lab_platform_app;
GRANT USAGE ON SEQUENCE lab_orders_order_id_seq TO lab_platform_app;
GRANT INSERT ON security_alerts TO lab_platform_app;
GRANT USAGE ON SEQUENCE security_alerts_alert_id_seq TO lab_platform_app;
