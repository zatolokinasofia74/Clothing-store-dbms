import os
import random
from datetime import datetime, timedelta, timezone

import psycopg2
from psycopg2.extras import execute_values
from faker import Faker

fake = Faker("en_US")
Faker.seed(42)
random.seed(42)

# ---------------------------------------------------------------------------
# Volume settings (increase these for even more data)
# ---------------------------------------------------------------------------
NUM_USERS = 500
INACTIVE_USER_SHARE = 0.10   # users who never ordered (needed by the "no orders" query)
NUM_ORDERS = 5000
SKUS_PER_PRODUCT = 8         # out of 25 possible size/colour combinations
PAGE_SIZE = 1000

# ---------------------------------------------------------------------------
# Database connection
# ---------------------------------------------------------------------------
DB_HOST = os.getenv("DB_HOST", "localhost")
DB_PORT = os.getenv("DB_PORT", "5433")
DB_NAME = os.getenv("DB_NAME", "clothing_store")
DB_USER = os.getenv("DB_USER", "store_admin")
DB_PASS = os.getenv("DB_PASS", "admin_password")

conn = psycopg2.connect(
    host=DB_HOST, port=DB_PORT, dbname=DB_NAME, user=DB_USER, password=DB_PASS
)
cur = conn.cursor()

NOW = datetime.now(timezone.utc)

try:
    print("Clearing existing data...")
    # product_category and delivery_method are reference data (schema.sql fills
    # them), so they are kept.
    cur.execute("""
        TRUNCATE TABLE
            order_item, shop_order, product_variant, product,
            customer_address, customer
        RESTART IDENTITY CASCADE;
    """)

    # -----------------------------------------------------------------------
    # 1. Categories (schema.sql already has some; add the missing ones)
    # -----------------------------------------------------------------------
    category_names = ["T-shirts", "Tops", "Bottoms", "Jeans", "Dresses",
                      "Jackets", "Activewear", "Accessories"]
    for name in category_names:
        cur.execute(
            "INSERT INTO product_category (name) VALUES (%s) "
            "ON CONFLICT (name) DO NOTHING;",
            (name,),
        )
    cur.execute("SELECT name, id FROM product_category;")
    cat_ids = dict(cur.fetchall())

    # -----------------------------------------------------------------------
    # 2. Users (created_at spread over the last ~14 months)
    # -----------------------------------------------------------------------
    print(f"Generating {NUM_USERS} users...")
    users = []
    user_signup_days = []  # days ago each user registered
    for _ in range(NUM_USERS):
        signup_days = random.randint(5, 420)
        created_at = NOW - timedelta(days=signup_days, hours=random.randint(0, 23))
        users.append((fake.unique.email(), fake.phone_number()[:20],
                      "password_hash_xyz", fake.first_name(), fake.last_name(),
                      created_at))
        user_signup_days.append(signup_days)

    user_ids = [
        r[0] for r in execute_values(
            cur,
            "INSERT INTO customer "
            "(email, phone_number, password_hash, first_name, last_name, created_at) "
            "VALUES %s RETURNING id;",
            users, page_size=PAGE_SIZE, fetch=True,
        )
    ]
    signup_by_user = dict(zip(user_ids, user_signup_days))

    # -----------------------------------------------------------------------
    # 3. Customer addresses (1-3 per user; limited city pool so city-level
    #    stats are meaningful). The first address is the user's main one.
    # -----------------------------------------------------------------------
    cities = [
        "New York", "Los Angeles", "Chicago", "Houston", "Phoenix",
        "Philadelphia", "San Diego", "Dallas", "Seattle", "Denver",
        "Boston", "Miami", "Atlanta", "Portland", "Austin",
    ]
    print("Generating addresses...")
    address_rows = []
    addresses_of_user = {}  # uid -> list of (recipient_name, recipient_phone, city, street, apartment, postal_code)
    for uid, user in zip(user_ids, users):
        addresses_of_user[uid] = []
        for _ in range(random.randint(1, 3)):
            address = (
                f"{user[3]} {user[4]}", fake.phone_number()[:20],
                random.choice(cities),
                f"{fake.building_number()} {fake.street_name()}",
                random.choice([None, str(random.randint(1, 99))]),
                fake.postcode(),
            )
            addresses_of_user[uid].append(address)
            address_rows.append((uid, *address))

    execute_values(
        cur,
        "INSERT INTO customer_address "
        "(customer_id, recipient_name, recipient_phone, city, street_address, "
        "apartment, postal_code) VALUES %s;",
        address_rows, page_size=PAGE_SIZE,
    )

    # -----------------------------------------------------------------------
    # 4. Products: (category, target group, name, SKU code, base price)
    # -----------------------------------------------------------------------
    catalog = [
        ("T-shirts", "Men", "Essential Crewneck Tee", "TSH", 24.99),
        ("Bottoms", "Men", "Slim-Fit Stretch Chinos", "CNS", 59.99),
        ("Tops", "Men", "Oxford Button-Down Shirt", "OXF", 49.99),
        ("T-shirts", "Men", "Classic Polo Shirt", "POL", 34.99),
        ("Tops", "Men", "Heavyweight Fleece Hoodie", "HOD", 69.99),
        ("Jackets", "Men", "Tailored Wool Blazer", "BLZ", 189.99),
        ("Bottoms", "Men", "Relaxed Fit Cargo Pants", "CRG", 54.99),
        ("T-shirts", "Men", "Graphic Streetwear Tee", "GTS", 29.99),

        ("Tops", "Women", "Ribbed Knit Cardigan", "CDG", 44.99),
        ("Jeans", "Women", "High-Waisted Denim Jeans", "JNS", 79.99),
        ("Dresses", "Women", "Floral Chiffon Midi Dress", "DRS", 89.99),
        ("Tops", "Women", "Silk Wrap Blouse", "BLS", 64.99),
        ("Bottoms", "Women", "Pleated A-Line Skirt", "SKT", 39.99),
        ("Bottoms", "Women", "Linen Wide-Leg Trousers", "LNN", 59.99),
        ("Jackets", "Women", "Cropped Denim Jacket", "CDJ", 74.99),
        ("Tops", "Women", "V-Neck Sleeveless Top", "VNK", 22.99),

        ("Jackets", "Unisex", "Vintage Leather Biker Jacket", "LBJ", 249.99),
        ("Jackets", "Unisex", "Waterproof Parka Coat", "PRK", 179.99),
        ("Jackets", "Unisex", "Down-Filled Puffer Jacket", "PFJ", 159.99),
        ("Jackets", "Unisex", "Classic Double-Breasted Trench", "TRN", 199.99),
        ("Jackets", "Unisex", "Wool Blend Overcoat", "OVC", 219.99),
        ("Jackets", "Unisex", "Windproof Softshell Jacket", "SSJ", 99.99),
        ("Jackets", "Unisex", "Denim Sherpa Trucker Jacket", "STJ", 119.99),
        ("Jackets", "Unisex", "Lightweight Bomber Jacket", "BMR", 84.99),

        ("Activewear", "Women", "Seamless Running Leggings", "LGG", 48.99),
        ("Activewear", "Women", "Moisture-Wicking Sports Bra", "SBR", 32.99),
        ("Activewear", "Men", "Performance Tech Shorts", "PTS", 36.99),
        ("Activewear", "Men", "Thermal Compression Shirt", "TCS", 42.99),
        ("Activewear", "Unisex", "Zip-Up Tracksuit Top", "TST", 64.99),
        ("Activewear", "Unisex", "Breathable Jogger Pants", "JGR", 49.99),
        ("Activewear", "Unisex", "Athletic Training Tank", "ATT", 26.99),
        ("Activewear", "Unisex", "Insulated Running Vest", "IRV", 58.99),

        ("Accessories", "Unisex", "Genuine Leather Belt", "BLT", 29.99),
        ("Accessories", "Unisex", "Merino Beanie Hat", "BNI", 19.99),
        ("Accessories", "Unisex", "Canvas Travel Backpack", "BPK", 69.99),
        ("Accessories", "Unisex", "Polarized Sunglasses", "SNG", 45.99),
        ("Accessories", "Unisex", "Woven Wool Scarf", "SCF", 27.99),
        ("Accessories", "Unisex", "Leather Crossbody Bag", "BAG", 89.99),
        ("Accessories", "Unisex", "Minimalist Wrist Watch", "WTC", 129.99),
        ("Accessories", "Unisex", "Cotton Sport Caps", "CAP", 18.99),
    ]

    brands = ["Northline", "Urban Thread", "Atlas Wear", "Pine & Co"]

    product_rows = [
        (cat_ids[cat], random.choice(brands), name, None, group)
        for cat, group, name, _, _ in catalog
    ]
    product_ids = [
        r[0] for r in execute_values(
            cur,
            "INSERT INTO product (category_id, brand, name, description, target_group) "
            "VALUES %s RETURNING id;",
            product_rows, fetch=True,
        )
    ]

    # -----------------------------------------------------------------------
    # 5. Product variants (SKUs: colour + size) with varied stock levels
    # -----------------------------------------------------------------------
    colors = {"BLK": "Black", "WHT": "White", "NVY": "Navy", "RED": "Red", "GRN": "Green"}
    sizes = ["XS", "S", "M", "L", "XL"]

    def random_stock():
        return random.randint(10, 200)     # healthy stock

    all_pairs = [(s, c) for s in sizes for c in colors]

    variant_rows = []
    for pid, (_, _, _, code, base_price) in zip(product_ids, catalog):
        for size, color_code in random.sample(all_pairs, SKUS_PER_PRODUCT):
            sku = f"{code}-{color_code}-{size}"
            price = max(0.0, round(base_price + random.choice([-2.0, 0.0, 3.0]), 2))
            is_active = random.random() > 0.03   # a few discontinued SKUs
            variant_rows.append(
                (pid, colors[color_code], size, sku, price, random_stock(), is_active))

    # Pick 20 active SKUs as low-stock alerts with a clean staircase of values
    # (0,0,1,1,2,2,...,9,9) -> good for the "Warehouse Inventory Alerts" chart
    # and covers all three stock labels in the stock-status query.
    low_idx = random.sample([i for i, r in enumerate(variant_rows)], 20)
    for step, idx in enumerate(low_idx):
        pid, color, size, sku, price, _, _ = variant_rows[idx]
        variant_rows[idx] = (pid, color, size, sku, price, step // 2, True)

    execute_values(
        cur,
        "INSERT INTO product_variant "
        "(product_id, color, size, sku, price, stock_quantity, is_active) VALUES %s;",
        variant_rows, page_size=PAGE_SIZE,
    )

    # -----------------------------------------------------------------------
    # 6. Orders and order items
    # -----------------------------------------------------------------------
    cur.execute("""
        SELECT pv.id, pv.price, p.name
        FROM product_variant pv
        JOIN product p ON pv.product_id = p.id;
    """)
    available_items = cur.fetchall()
    # Heavy-tailed popularity so "top products" has a clear ranking
    item_weights = [random.paretovariate(1.5) for _ in available_items]

    cur.execute("SELECT id, price FROM delivery_method WHERE is_active;")
    delivery_methods = cur.fetchall()

    # Some users never order
    shuffled = user_ids[:]
    random.shuffle(shuffled)
    n_inactive = int(NUM_USERS * INACTIVE_USER_SHARE)
    buyers = shuffled[n_inactive:]
    # Some buyers are far more loyal than others
    buyer_weights = [random.paretovariate(2.0) for _ in buyers]

    def pick_status(age_days):
        if age_days <= 2:
            return random.choices(
                ["Pending", "Processing", "Cancelled"], [45, 45, 10])[0]
        if age_days <= 7:
            return random.choices(
                ["Processing", "Shipped", "Delivered", "Cancelled"],
                [15, 35, 40, 10])[0]
        return random.choices(["Delivered", "Cancelled"], [88, 12])[0]

    def pick_payment_status(order_status):
        if order_status == "Pending":
            return "Pending"
        if order_status == "Cancelled":
            return random.choice(["Failed", "Refunded"])
        return "Paid"

    print(f"Generating {NUM_ORDERS} orders...")
    order_rows = []
    line_rows = []
    for order_id in range(1, NUM_ORDERS + 1):
        uid = random.choices(buyers, buyer_weights)[0]

        # More orders in recent months (business growth), never before signup
        age = 365 * random.random() ** 1.4
        if age > signup_by_user[uid]:
            age = random.uniform(0, signup_by_user[uid])
        order_date = NOW - timedelta(days=age, minutes=random.randint(0, 59))
        status = pick_status(age)

        # The order keeps its own copy of the address and the delivery price
        addresses = addresses_of_user[uid]
        address = addresses[0] if random.random() < 0.7 else random.choice(addresses)
        method_id, method_price = random.choice(delivery_methods)

        # Distinct items for this order, weighted by popularity
        wanted = random.choices([1, 2, 3, 4, 5], [35, 30, 20, 10, 5])[0]
        chosen = {}
        while len(chosen) < wanted:
            item = random.choices(available_items, item_weights)[0]
            chosen[item[0]] = item

        for item_id, item_price, item_name in chosen.values():
            qty = random.choices([1, 2, 3], [65, 25, 10])[0]
            line_rows.append((order_id, item_id, item_name, qty, item_price))

        order_rows.append((order_id, uid, method_id, order_date, method_price,
                           *address, status, pick_payment_status(status)))

    execute_values(
        cur,
        "INSERT INTO shop_order "
        "(id, customer_id, delivery_method_id, order_date, delivery_price, "
        "recipient_name, recipient_phone, delivery_city, delivery_street, "
        "delivery_apartment, delivery_postal_code, order_status, payment_status) "
        "VALUES %s;",
        order_rows, page_size=PAGE_SIZE,
    )
    # Keep the SERIAL sequence in sync after inserting explicit ids
    cur.execute(
        "SELECT setval(pg_get_serial_sequence('shop_order', 'id'), "
        "(SELECT MAX(id) FROM shop_order));"
    )

    execute_values(
        cur,
        "INSERT INTO order_item "
        "(order_id, product_variant_id, product_name, qty, unit_price) VALUES %s;",
        line_rows, page_size=PAGE_SIZE,
    )

    conn.commit()
    print("Database successfully populated!")
    print(
        f"Summary: {len(user_ids)} users ({n_inactive} without orders), "
        f"{len(address_rows)} addresses, {len(product_ids)} products, "
        f"{len(variant_rows)} SKUs, {NUM_ORDERS} orders, {len(line_rows)} order items."
    )

except Exception as err:
    conn.rollback()
    print(f"Database error: {err}")
    raise
finally:
    cur.close()
    conn.close()
