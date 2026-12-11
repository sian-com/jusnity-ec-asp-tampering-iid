#!/usr/bin/env bash
# Verify each of the 4 fixed layers independently on the solution branch (teaching lab, local only).
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-24620}"
BASE_URL="http://127.0.0.1:${PORT}"
KEY_A="lab_shopkey_a_demo"
KEY_B="lab_shopkey_b_demo"
KEY_C="lab_shopkey_c_trial_demo"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
NONCE="$(python3 -c 'import secrets; print(secrets.token_hex(6))')"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# put_asset SHOP KEY PATH CONTENT_FILE -> prints the HTTP status (KEY "-" sends no Authorization header)
put_asset() {
  python3 -c 'import json, pathlib, sys
pathlib.Path(sys.argv[3]).write_text(json.dumps({"path": sys.argv[1], "content": pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")}), encoding="utf-8")' \
    "$3" "$4" "$TMP_DIR/body.json"
  if [[ "$2" == "-" ]]; then
    curl -s -o "$TMP_DIR/put_resp.json" -w '%{http_code}' -m 10 -X PUT \
      -H "Content-Type: application/json" \
      --data-binary "@$TMP_DIR/body.json" "${BASE_URL}/api/admin/shops/$1/assets"
  else
    curl -s -o "$TMP_DIR/put_resp.json" -w '%{http_code}' -m 10 -X PUT \
      -H "Authorization: Bearer $2" -H "Content-Type: application/json" \
      --data-binary "@$TMP_DIR/body.json" "${BASE_URL}/api/admin/shops/$1/assets"
  fi
}

# expect_detail FILE DETAIL -> the JSON body must be exactly {"detail": DETAIL}
expect_detail() {
  python3 -c 'import json, pathlib, sys
d = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
sys.exit(0 if d == {"detail": sys.argv[2]} else "unexpected error body: %r" % (d,))' "$1" "$2"
}

# get_code PATH OUT_FILE [HEADER_FILE] -> prints the HTTP status
get_code() {
  if [[ $# -ge 3 ]]; then
    curl -s -D "$3" -o "$2" -w '%{http_code}' -m 10 "${BASE_URL}$1"
  else
    curl -s -o "$2" -w '%{http_code}' -m 10 "${BASE_URL}$1"
  fi
}

# post_order SHOP -> prints the HTTP status
post_order() {
  local item
  case "$1" in
    lab-shop-a) item="A-001" ;;
    lab-shop-b) item="B-001" ;;
    *) item="C-001" ;;
  esac
  printf '{"item_code":"%s","quantity":1,"customer_name":"山田 太郎","email":"lab.verify.%s@example.invalid","phone":"090-0000-0041","payment_token":"demo_tok_1111"}' \
    "$item" "$NONCE" > "$TMP_DIR/order_body.json"
  curl -s -o "$TMP_DIR/order_resp.json" -w '%{http_code}' -m 10 -X POST -H 'Content-Type: application/json' \
    --data-binary "@$TMP_DIR/order_body.json" "${BASE_URL}/api/shops/$1/orders"
}

psql_q() {
  docker compose exec -T db psql -v ON_ERROR_STOP=1 -q -t -A -U postgres -d lab_asp -c "$1"
}

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys, json; d = json.load(sys.stdin); sys.exit(0 if d.get("service") == "jusnity-lab-d199-asp" and d.get("variant") == "hardened-solution" and d.get("shops_seeded") == 3 else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "jusnity-lab-d199-asp (hardened-solution) did not become ready on ${BASE_URL}"

echo "=== [1] Layer 1: the shop admin function checks that the key belongs to the tenant ==="
printf 'lab-l1-%s\n' "$NONCE" > "$TMP_DIR/l1.txt"
for spec in \
  "-:lab-shop-a:content/notice.txt:401:authentication_required" \
  "lab-wrong-key-${NONCE}:lab-shop-a:content/notice.txt:401:authentication_required" \
  "${KEY_C}:lab-shop-a:content/notice.txt:403:forbidden_other_tenant" \
  "${KEY_B}:lab-shop-a:content/notice.txt:403:forbidden_other_tenant" \
  "${KEY_A}:lab-shop-b:content/notice.txt:403:forbidden_other_tenant" \
  "${KEY_C}:lab-shop-a:checkout.js:403:forbidden_other_tenant"; do
  IFS=: read -r key shop path want detail <<< "$spec"
  code="$(put_asset "$shop" "$key" "$path" "$TMP_DIR/l1.txt")"
  [[ "$code" == "$want" ]] || fail "[1] expected ${want} for key=${key} shop=${shop} path=${path}, got ${code}"
  expect_detail "$TMP_DIR/put_resp.json" "$detail" || fail "[1] unexpected body for key=${key} shop=${shop}"
done
for shop in lab-shop-a lab-shop-b; do
  code="$(get_code "/shops/${shop}/" "$TMP_DIR/top_${shop}.html")"
  [[ "$code" == "200" ]] || fail "[1] expected the ${shop} top page to return 200, got ${code}"
  if grep -q "lab-l1-${NONCE}" "$TMP_DIR/top_${shop}.html"; then
    fail "[1] a rejected request changed the notice of ${shop}"
  fi
done
for pair in "lab-shop-a:${KEY_A}" "lab-shop-b:${KEY_B}"; do
  shop="${pair%%:*}"
  key="${pair#*:}"
  printf 'lab-l1-own-%s-%s\n' "$shop" "$NONCE" > "$TMP_DIR/own.txt"
  code="$(put_asset "$shop" "$key" "content/notice.txt" "$TMP_DIR/own.txt")"
  [[ "$code" == "200" ]] || fail "[1] expected ${shop}'s own key to update its notice (200), got ${code}"
  get_code "/shops/${shop}/" "$TMP_DIR/own_top.html" > /dev/null
  grep -q "lab-l1-own-${shop}-${NONCE}" "$TMP_DIR/own_top.html" || fail "[1] the own-key notice update is not shown on ${shop}"
  code="$(put_asset "$shop" "$key" "content/notice.txt" "app/tenants/${shop}/content/notice.txt")"
  [[ "$code" == "200" ]] || fail "[1] could not restore the notice of ${shop} (HTTP ${code})"
done
echo "PASS [1]: no key / wrong key -> 401, other tenants' keys -> 403 (notice unchanged), own keys -> 200."

echo "=== [2] Layer 2: checkout scripts cannot be written through the API or by the app user ==="
for shop in lab-shop-a lab-shop-b lab-shop-c; do
  code="$(get_code "/shops/${shop}/assets/checkout.js" "$TMP_DIR/orig_${shop}.js")"
  [[ "$code" == "200" ]] || fail "[2] expected checkout.js of ${shop} to return 200, got ${code}"
done
{
  cat "$TMP_DIR/orig_lab-shop-a.js"
  printf '\n/* lab-l2-%s */ window.__labTamperMarker = "%s";\n' "$NONCE" "$NONCE"
} > "$TMP_DIR/l2.js"
paths=(
  "checkout.js"
  "content/../checkout.js"
  "../lab-shop-a/checkout.js"
  "/app/checkout_static/lab-shop-a/checkout.js"
  "/srv/tenants/lab-shop-a/checkout.js"
  'content\..\checkout.js'
  "content/./notice.txt"
  "content/sub/notice.txt"
  "content/notice.js"
  "content/../../lab-shop-b/content/notice.txt"
  $'content/notice.txt\n'
)
for p in "${paths[@]}"; do
  code="$(put_asset "lab-shop-a" "$KEY_A" "$p" "$TMP_DIR/l2.js")"
  [[ "$code" == "400" ]] || fail "[2] expected 400 for path '${p}', got ${code}"
  expect_detail "$TMP_DIR/put_resp.json" "invalid_asset_path" || fail "[2] unexpected body for path '${p}'"
done
for shop in lab-shop-a lab-shop-b lab-shop-c; do
  get_code "/shops/${shop}/assets/checkout.js" "$TMP_DIR/after_${shop}.js" > /dev/null
  cmp -s "$TMP_DIR/orig_${shop}.js" "$TMP_DIR/after_${shop}.js" || fail "[2] checkout.js of ${shop} changed after the rejected writes"
done
get_code "/shops/lab-shop-b/" "$TMP_DIR/top_b2.html" > /dev/null
if grep -q "lab-l2-${NONCE}" "$TMP_DIR/top_b2.html"; then
  fail "[2] the notice of lab-shop-b was overwritten through a path from lab-shop-a"
fi

uid="$(docker compose exec -T platform sh -c 'grep "^Uid:" /proc/1/status' | awk '{print $2}')"
[[ -n "$uid" && "$uid" != "0" ]] || fail "[2] the app (PID 1) must run as a non-root uid (got '${uid}')"
# Positive control: the same probe can write where writing is intended (the tenant's content/ directory).
verdict="$(docker compose exec -T -u "$uid" platform sh -c 'f="$1/.lab_probe_$2"; if cat /dev/null > "$f"; then rm -f "$f"; echo WRITABLE; else echo DENIED; fi' sh /srv/tenants/lab-shop-a/content "$NONCE")"
[[ "$verdict" == "WRITABLE" ]] || fail "[2] positive control failed: uid ${uid} cannot write its content/ directory (${verdict})"
for f in /app/checkout_static/lab-shop-a/checkout.js /app/checkout_static/lab-shop-b/checkout.js \
         /app/checkout_static/lab-shop-c/checkout.js /app/checkout.manifest.json /app/main.py; do
  verdict="$(docker compose exec -T -u "$uid" platform sh -c 'if cat /dev/null >> "$1"; then echo WRITABLE; else echo DENIED; fi' sh "$f" 2> "$TMP_DIR/fs_err.txt")"
  [[ "$verdict" == "DENIED" ]] || fail "[2] uid ${uid} can write ${f} (${verdict})"
  grep -qi "permission denied" "$TMP_DIR/fs_err.txt" || fail "[2] write to ${f} failed for an unexpected reason: $(cat "$TMP_DIR/fs_err.txt")"
  d="$(dirname "$f")"
  verdict="$(docker compose exec -T -u "$uid" platform sh -c 'f="$1/.lab_probe_$2"; if cat /dev/null > "$f"; then rm -f "$f"; echo WRITABLE; else echo DENIED; fi' sh "$d" "$NONCE" 2> "$TMP_DIR/fs_err.txt")"
  [[ "$verdict" == "DENIED" ]] || fail "[2] uid ${uid} can create files in ${d} (${verdict})"
  grep -qi "permission denied" "$TMP_DIR/fs_err.txt" || fail "[2] create in ${d} failed for an unexpected reason: $(cat "$TMP_DIR/fs_err.txt")"
done
echo "PASS [2]: ${#paths[@]} path variants -> 400 with checkout scripts unchanged; uid ${uid} cannot write checkout scripts, the manifest or main.py."

echo "=== [3] Layer 3: integrity check at every delivery, per-tenant stop, and detection records ==="
pre_id="$(psql_q "SELECT coalesce(max(alert_id), 0) FROM security_alerts;")"
code="$(get_code "/shops/lab-shop-a/checkout" "$TMP_DIR/co_a.html" "$TMP_DIR/co_a.hdr")"
[[ "$code" == "200" ]] || fail "[3] expected the clean checkout page to return 200, got ${code}"
python3 - "$TMP_DIR/co_a.html" "$TMP_DIR/co_a.hdr" "$TMP_DIR/orig_lab-shop-a.js" <<'PY'
import base64
import hashlib
import pathlib
import sys

html = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
hdr = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").lower()
sri = "sha384-" + base64.b64encode(hashlib.sha384(pathlib.Path(sys.argv[3]).read_bytes()).digest()).decode()
if f'integrity="{sri}"' not in html:
    sys.exit("FAIL: [3] the checkout page does not pin checkout.js with the expected SRI value")
csp = [l for l in hdr.splitlines() if l.startswith("content-security-policy:")]
if len(csp) != 1:
    sys.exit("FAIL: [3] missing Content-Security-Policy on the checkout page")
for d in ("script-src 'self'", "connect-src 'self'", "form-action 'self'"):
    if d not in csp[0]:
        sys.exit(f"FAIL: [3] CSP lacks {d!r}")
PY
code="$(get_code "/shops/lab-shop-a/assets/checkout.js" "$TMP_DIR/clean_a.js")"
[[ "$code" == "200" ]] || fail "[3] expected clean checkout.js to return 200, got ${code}"
code="$(post_order lab-shop-a)"
[[ "$code" == "201" ]] || fail "[3] expected a clean order on lab-shop-a to return 201, got ${code}"
clean_new="$(psql_q "SELECT count(*) FROM security_alerts WHERE alert_id > ${pre_id};")"
[[ "$clean_new" == "0" ]] || fail "[3] detection records were written without any tampering (${clean_new})"

target=/app/checkout_static/lab-shop-a/checkout.js
line="$(printf '\n/* lab-l3-%s */ window.__labTamperMarker = "%s";\n' "$NONCE" "$NONCE")"
docker compose exec -T -u 0 platform sh -c '
  m="$(stat -c %a "$2" 2>/dev/null)"
  if printf "%s\n" "$1" >> "$2" 2>/dev/null; then
    exit 0
  elif chmod u+w "$2" 2>/dev/null && printf "%s\n" "$1" >> "$2"; then
    [ -n "$m" ] && chmod "$m" "$2" 2>/dev/null || true
    exit 0
  fi
  exit 1
' sh "$line" "$target" \
  || fail "[3] could not tamper ${target} as root (test setup)"
docker compose exec -T -u 0 platform grep -q "lab-l3-${NONCE}" "$target" || fail "[3] the tamper marker is not in ${target} (test setup)"

code="$(get_code "/shops/lab-shop-a/assets/checkout.js" "$TMP_DIR/t_js.txt")"
[[ "$code" == "503" ]] || fail "[3] expected tampered checkout.js to return 503, got ${code}"
expect_detail "$TMP_DIR/t_js.txt" "checkout_suspended_integrity" || fail "[3] unexpected body for tampered checkout.js"
code="$(get_code "/shops/lab-shop-a/checkout" "$TMP_DIR/t_co.txt")"
[[ "$code" == "503" ]] || fail "[3] expected the checkout page of the tampered tenant to return 503, got ${code}"
code="$(post_order lab-shop-a)"
[[ "$code" == "503" ]] || fail "[3] expected orders on the tampered tenant to return 503, got ${code}"
if grep -q "lab-l3-${NONCE}" "$TMP_DIR/t_js.txt" "$TMP_DIR/t_co.txt"; then
  fail "[3] the tampered script was delivered"
fi
code="$(get_code "/shops/lab-shop-b/checkout" "$TMP_DIR/b_co.txt")"
[[ "$code" == "200" ]] || fail "[3] the untouched tenant lab-shop-b checkout page must stay 200, got ${code}"
code="$(get_code "/shops/lab-shop-b/assets/checkout.js" "$TMP_DIR/b_js.txt")"
[[ "$code" == "200" ]] || fail "[3] the untouched tenant lab-shop-b checkout.js must stay 200, got ${code}"
cmp -s "$TMP_DIR/b_js.txt" "$TMP_DIR/orig_lab-shop-b.js" || fail "[3] lab-shop-b checkout.js changed"
code="$(post_order lab-shop-b)"
[[ "$code" == "201" ]] || fail "[3] orders on the untouched tenant lab-shop-b must stay 201, got ${code}"

psql_q "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT shop_code, alert_kind, detail FROM security_alerts WHERE alert_id > ${pre_id} ORDER BY alert_id) t;" > "$TMP_DIR/alerts.json"
python3 - "$TMP_DIR/alerts.json" <<'PY'
import json
import pathlib
import sys

rows = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip() or "[]")
if len(rows) != 3:
    sys.exit(f"FAIL: [3] expected exactly 3 detection records, got {len(rows)}: {rows}")
for r in rows:
    if r["shop_code"] != "lab-shop-a" or r["alert_kind"] != "checkout_script_integrity":
        sys.exit(f"FAIL: [3] unexpected detection record {r}")
endpoints = sorted(r["detail"].split()[0] for r in rows)
if endpoints != ["endpoint=checkout_page", "endpoint=checkout_script", "endpoint=order_api"]:
    sys.exit(f"FAIL: [3] detection records do not cover the 3 entry points: {endpoints}")
PY

docker compose exec -T -u 0 platform sh -c '
  m="$(stat -c %a "$1" 2>/dev/null)"
  chmod u+w "$1" 2>/dev/null || true
  cat > "$1"
  rc=$?
  [ -n "$m" ] && chmod "$m" "$1" 2>/dev/null || true
  exit "$rc"
' sh "$target" < "$TMP_DIR/orig_lab-shop-a.js" \
  || fail "[3] could not restore ${target}"
code="$(get_code "/shops/lab-shop-a/assets/checkout.js" "$TMP_DIR/restored_a.js")"
[[ "$code" == "200" ]] || fail "[3] expected restored checkout.js to return 200, got ${code}"
cmp -s "$TMP_DIR/restored_a.js" "$TMP_DIR/orig_lab-shop-a.js" || fail "[3] restored checkout.js differs from the original"
code="$(post_order lab-shop-a)"
[[ "$code" == "201" ]] || fail "[3] expected orders on lab-shop-a to work again after restoring (201), got ${code}"
after_new="$(psql_q "SELECT count(*) FROM security_alerts WHERE alert_id > ${pre_id};")"
[[ "$after_new" == "3" ]] || fail "[3] detection records changed after restoring (${after_new} != 3)"
echo "PASS [3]: SRI+CSP on clean pages; tampered tenant -> 503 x3 with 3 records; other tenant 200/201; restored -> 201, no extra record."

echo "=== [4] Layer 4: detection records are append-only for the app DB role ==="
docker compose exec -T platform python3 - <<'PY'
import os
import sys

import psycopg

denied = [
    ("delete_alerts", "DELETE FROM security_alerts"),
    ("update_alerts", "UPDATE security_alerts SET detail = 'x'"),
    ("truncate_alerts", "TRUNCATE security_alerts"),
    ("drop_alerts", "DROP TABLE security_alerts"),
    ("alter_alerts", "ALTER TABLE security_alerts DISABLE TRIGGER ALL"),
    ("select_alerts", "SELECT count(*) FROM security_alerts"),
    ("delete_orders", "DELETE FROM lab_orders"),
    ("select_orders_pii", "SELECT customer_email FROM lab_orders"),
    ("update_keys", "UPDATE lab_shop_admin_keys SET revoked_at = NULL"),
    ("insert_keys", "INSERT INTO lab_shop_admin_keys (shop_code, api_key, label) VALUES ('lab-shop-a', 'x', 'x')"),
    ("select_key_label", "SELECT label FROM lab_shop_admin_keys"),
    ("create_table", "CREATE TABLE lab_probe_tbl (x int)"),
]
allowed = [
    ("insert_alert", "INSERT INTO security_alerts (shop_code, alert_kind, detail) VALUES ('lab-shop-a', 'lab_verify_probe', 'probe')"),
    ("insert_order", "INSERT INTO lab_orders (order_no, shop_code, item_code, quantity, customer_name, customer_email, customer_phone, card_last4)"
                     " VALUES ('LO-PROBE', 'lab-shop-a', 'A-001', 1, '山田 太郎', 'probe@example.invalid', '090-0000-0051', '1111')"),
    ("select_shops", "SELECT count(*) FROM lab_shops"),
]

with psycopg.connect(os.environ["DATABASE_URL"]) as conn:
    sup = conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0]
    conn.rollback()
    if sup is not False:
        sys.exit(f"FAIL: [4] the app role must not be a superuser (usesuper={sup})")
    for label, sql in denied:
        try:
            conn.execute(sql)
        except psycopg.Error as e:
            conn.rollback()
            if e.sqlstate != "42501":
                sys.exit(f"FAIL: [4] {label} failed with sqlstate={e.sqlstate} (want 42501)")
            continue
        conn.rollback()
        sys.exit(f"FAIL: [4] {label} unexpectedly succeeded")
    for label, sql in allowed:
        try:
            conn.execute(sql)
        except psycopg.Error as e:
            conn.rollback()
            sys.exit(f"FAIL: [4] {label} must be allowed (sqlstate={e.sqlstate})")
        conn.rollback()
print(f"PASS [4]: non-superuser; {len(denied)} tampering/reading operations -> 42501; {len(allowed)} needed operations allowed (rolled back).")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
