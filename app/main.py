"""Teaching lab: a small multi-tenant EC platform (fictional data only).

`solution` branch = the multi-layer fix (see README for what each layer covers).
Every tenant shop has a checkout page that loads a per-tenant checkout script, a notice
that the tenant can edit from the shop admin function, and an order API.
"""
import base64
import hashlib
import json
import os
import pathlib
import re
import secrets
from html import escape

import psycopg
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, JSONResponse, Response

SERVICE_ID = "jusnity-lab-d199-asp"
NO_STORE = {"Cache-Control": "no-store"}
VARIANT = "hardened-solution"
DATABASE_URL = os.environ["DATABASE_URL"]

# Layer 2: only the notices under /srv/tenants/<shop>/content/ are writable.
TENANT_ROOT = pathlib.Path("/srv/tenants")
# Layer 2/3: checkout scripts are baked into the image (root-owned, read-only) and their
# SHA-384 values were recorded at build time.
CHECKOUT_ROOT = pathlib.Path("/app/checkout_static")
MANIFEST = json.loads(pathlib.Path("/app/checkout.manifest.json").read_text(encoding="utf-8"))
ASSET_PATH_RE = re.compile(r"^content/[a-z0-9][a-z0-9_-]{0,39}\.(txt|html)$")
CSP = (
    "default-src 'none'; script-src 'self'; connect-src 'self'; form-action 'self'; "
    "img-src 'self'; style-src 'self'; base-uri 'none'; frame-ancestors 'none'"
)
PAGE_HEADERS = {**NO_STORE, "Content-Security-Policy": CSP}

SHOP_RE = re.compile(r"^lab-shop-[a-z]$")
TOKEN_RE = re.compile(r"^demo_tok_[0-9]{4}$")
PHONE_RE = re.compile(r"^[0-9-]{10,13}$")

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


def connect():
    return psycopg.connect(DATABASE_URL, autocommit=True)


def err(status: int, detail: str) -> JSONResponse:
    return JSONResponse({"detail": detail}, status_code=status, headers=NO_STORE)


def load_shop(shop_code: str):
    if not SHOP_RE.fullmatch(shop_code):
        return None
    with connect() as conn:
        return conn.execute(
            "SELECT shop_code, shop_name FROM lab_shops WHERE shop_code = %s AND is_active",
            (shop_code,),
        ).fetchone()


def load_items(shop_code: str):
    with connect() as conn:
        return conn.execute(
            "SELECT item_code, item_name, price_yen FROM lab_items WHERE shop_code = %s ORDER BY item_code",
            (shop_code,),
        ).fetchall()


def read_notice(shop_code: str) -> str:
    try:
        return (TENANT_ROOT / shop_code / "content" / "notice.txt").read_text(encoding="utf-8")
    except OSError:
        return ""


def page(title: str, body: str) -> str:
    return (
        '<!doctype html><html lang="ja"><head><meta charset="utf-8">'
        f"<title>{escape(title)}</title></head><body>{body}</body></html>"
    )


def record_alert(shop_code: str, kind: str, detail: str) -> None:
    """Layer 3: append a detection record. A failure to record never re-opens the checkout."""
    try:
        with connect() as conn:
            conn.execute(
                "INSERT INTO security_alerts (shop_code, alert_kind, detail) VALUES (%s, %s, %s)",
                (shop_code, kind, detail),
            )
    except psycopg.Error:
        pass


def verified_checkout(shop_code: str, endpoint: str):
    """Layer 3: return (script bytes, sri) only if the script matches the build-time manifest."""
    expected = MANIFEST.get(shop_code)
    try:
        data = (CHECKOUT_ROOT / shop_code / "checkout.js").read_bytes()
    except OSError:
        data = None
    observed = base64.b64encode(hashlib.sha384(data).digest()).decode() if data is not None else "missing"
    if expected is None or data is None or not secrets.compare_digest(observed, expected):
        record_alert(
            shop_code,
            "checkout_script_integrity",
            f"endpoint={endpoint} expected_sha384={str(expected)[:16]} observed_sha384={observed[:16]}",
        )
        return None, None
    return data, f"sha384-{expected}"


def suspended() -> JSONResponse:
    return err(503, "checkout_suspended_integrity")


def bearer(request: Request) -> str:
    h = request.headers.get("authorization", "")
    return h[7:].strip() if h.startswith("Bearer ") else ""


@app.get("/ready")
def ready():
    with connect() as conn:
        n = conn.execute("SELECT count(*) FROM lab_shops").fetchone()[0]
    return JSONResponse({"service": SERVICE_ID, "variant": VARIANT, "shops_seeded": n}, headers=NO_STORE)


@app.get("/shops/{shop_code}/")
def shop_top(shop_code: str):
    shop = load_shop(shop_code)
    if not shop:
        return err(404, "shop_not_found")
    items = "".join(
        f"<li>{escape(code)} {escape(name)} {price}円</li>" for code, name, price in load_items(shop_code)
    )
    body = (
        f"<h1>{escape(shop[1])}</h1>"
        f'<section id="notice"><h2>お知らせ</h2><p>{escape(read_notice(shop_code))}</p></section>'
        f"<ul>{items}</ul>"
        f'<p><a href="/shops/{shop_code}/checkout">購入手続きへ</a></p>'
    )
    return HTMLResponse(page(shop[1], body), headers=PAGE_HEADERS)


@app.get("/shops/{shop_code}/checkout")
def checkout_page(shop_code: str):
    shop = load_shop(shop_code)
    if not shop:
        return err(404, "shop_not_found")
    _, sri = verified_checkout(shop_code, "checkout_page")
    if sri is None:
        return suspended()
    options = "".join(
        f'<option value="{escape(code)}">{escape(name)}（{price}円）</option>'
        for code, name, price in load_items(shop_code)
    )
    body = (
        f"<h1>{escape(shop[1])} 購入手続き</h1>"
        f'<form id="checkout-form" data-shop="{shop_code}">'
        f'<label>商品 <select name="item_code">{options}</select></label>'
        '<label>氏名 <input name="customer_name" autocomplete="name"></label>'
        '<label>メール <input name="email" type="email" autocomplete="email"></label>'
        '<label>電話 <input name="phone" autocomplete="tel"></label>'
        '<label>カード番号 <input id="card_number" inputmode="numeric" autocomplete="cc-number"></label>'
        '<label>有効期限 <input id="card_exp" autocomplete="cc-exp"></label>'
        '<label>セキュリティコード <input id="card_cvc" autocomplete="cc-csc"></label>'
        '<button type="submit">注文を確定する</button></form>'
        '<p id="result"></p>'
        f'<script src="/shops/{shop_code}/assets/checkout.js" integrity="{sri}" crossorigin="anonymous"></script>'
    )
    return HTMLResponse(page(f"{shop[1]} 購入手続き", body), headers=PAGE_HEADERS)


@app.get("/shops/{shop_code}/assets/checkout.js")
def checkout_script(shop_code: str):
    if not load_shop(shop_code):
        return err(404, "shop_not_found")
    data, _ = verified_checkout(shop_code, "checkout_script")
    if data is None:
        return suspended()
    return Response(data, media_type="application/javascript; charset=utf-8", headers=NO_STORE)


@app.post("/api/shops/{shop_code}/orders")
async def create_order(shop_code: str, request: Request):
    if not load_shop(shop_code):
        return err(404, "shop_not_found")
    if verified_checkout(shop_code, "order_api")[0] is None:
        return suspended()
    try:
        payload = await request.json()
    except Exception:
        return err(400, "invalid_json")
    if not isinstance(payload, dict):
        return err(400, "invalid_json")
    item_code = payload.get("item_code")
    qty = payload.get("quantity", 1)
    name = payload.get("customer_name")
    email = payload.get("email")
    phone = payload.get("phone")
    token = payload.get("payment_token")
    if not (
        isinstance(item_code, str)
        and isinstance(qty, int) and not isinstance(qty, bool) and 1 <= qty <= 5
        and isinstance(name, str) and 1 <= len(name) <= 60
        and isinstance(email, str) and "@" in email and len(email) <= 120
        and isinstance(phone, str) and PHONE_RE.match(phone)
        and isinstance(token, str) and TOKEN_RE.match(token)
    ):
        return err(400, "invalid_order")
    if item_code not in {row[0] for row in load_items(shop_code)}:
        return err(400, "invalid_order")
    order_no = f"LO-{secrets.token_hex(4).upper()}"
    with connect() as conn:
        conn.execute(
            "INSERT INTO lab_orders (order_no, shop_code, item_code, quantity, customer_name, customer_email,"
            " customer_phone, card_last4) VALUES (%s, %s, %s, %s, %s, %s, %s, %s)",
            (order_no, shop_code, item_code, qty, name, email, phone, token[-4:]),
        )
    return JSONResponse({"order_no": order_no, "shop_code": shop_code}, status_code=201, headers=NO_STORE)


@app.put("/api/admin/shops/{shop_code}/assets")
async def put_asset(shop_code: str, request: Request):
    """Shop admin function: tenants update their notice (content/notice.txt)."""
    if not load_shop(shop_code):
        return err(404, "shop_not_found")
    key = bearer(request)
    if not key:
        return err(401, "authentication_required")
    with connect() as conn:
        row = conn.execute(
            "SELECT shop_code FROM lab_shop_admin_keys WHERE api_key = %s AND revoked_at IS NULL", (key,)
        ).fetchone()
    if not row:
        return err(401, "authentication_required")
    # Layer 1: the key must belong to the tenant in the URL.
    if row[0] != shop_code:
        return err(403, "forbidden_other_tenant")
    try:
        payload = await request.json()
    except Exception:
        return err(400, "invalid_json")
    path = payload.get("path") if isinstance(payload, dict) else None
    content = payload.get("content") if isinstance(payload, dict) else None
    if not isinstance(path, str) or not isinstance(content, str) or len(content) > 32768:
        return err(400, "invalid_asset")
    # Layer 2: only content/<name>.txt|html of this tenant; no separators, dots or absolute paths.
    if not ASSET_PATH_RE.fullmatch(path):
        return err(400, "invalid_asset_path")
    content_dir = (TENANT_ROOT / shop_code / "content").resolve()
    target = (content_dir / path.split("/", 1)[1]).resolve()
    if target.parent != content_dir:
        return err(400, "invalid_asset_path")
    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o644)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(content)
    return JSONResponse({"ok": True, "shop_code": shop_code, "path": path}, headers=NO_STORE)
