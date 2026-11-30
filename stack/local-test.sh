#!/usr/bin/env bash
# Local smoke test of the stack with throwaway secrets (Git Bash or Linux).
# Usage: stack/local-test.sh <backend-image> <frontend-image>
# Uses only the compose project "lactoledger-test"; never touches a real stack.
set -uo pipefail
export MSYS_NO_PATHCONV=1

[ "$#" -eq 2 ] || { echo "usage: $0 <backend-image> <frontend-image>"; exit 2; }
BACKEND_IMAGE=$1
FRONTEND_IMAGE=$2
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
P=lactoledger-test
URL=http://localhost:8088
FAILS=0

dc() { docker compose -p "$P" --env-file test.env -f docker-compose.yml "$@"; }
pass() { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; FAILS=$((FAILS + 1)); }
cleanup() {
  cd "$WORK" 2> /dev/null && dc down -v --remove-orphans > /dev/null 2>&1
  cd "$HERE" && rm -rf "$WORK"
}
trap cleanup EXIT

cp "$HERE/docker-compose.yml" "$HERE/Caddyfile" "$WORK/"
cd "$WORK" || exit 1

# Throwaway secrets, random on every run, never printed.
rb() { openssl rand -base64 32; }
DBPW=$(openssl rand -hex 16)
{
  echo "MYSQL_ROOT_PASSWORD=$(openssl rand -hex 16)"
  echo "MYSQL_DATABASE=lactoledger"
  echo "MYSQL_USER=lactoledger_app"
  echo "MYSQL_PASSWORD=$DBPW"
} > db.env
{
  echo "DB_USERNAME=lactoledger_app"
  echo "DB_PASSWORD=$DBPW"
  echo "JWT_SECRET=$(openssl rand -base64 48 | tr -d '\n')"
  echo "BANK_ACCOUNT_ENCRYPTION_KEY=$(rb)"
  echo "PII_ENCRYPTION_KEY=$(rb)"
  echo "PII_BLIND_INDEX_KEY=$(rb)"
  echo "PROOF_ENCRYPTION_KEY=$(rb)"
  echo "TEXTIT_API_KEY=fake-textit-key-for-local-test"
  echo "PRICING_BASE_RATE_PER_LITER=90.00"
  echo "PRICING_FAT_TIER_0_MIN=0.0"; echo "PRICING_FAT_TIER_0_MULTIPLIER=0.90"
  echo "PRICING_FAT_TIER_1_MIN=3.0"; echo "PRICING_FAT_TIER_1_MULTIPLIER=0.95"
  echo "PRICING_FAT_TIER_2_MIN=3.5"; echo "PRICING_FAT_TIER_2_MULTIPLIER=1.00"
  echo "PRICING_FAT_TIER_3_MIN=4.0"; echo "PRICING_FAT_TIER_3_MULTIPLIER=1.08"
  echo "PRICING_SNF_TIER_0_MIN=0.0"; echo "PRICING_SNF_TIER_0_MULTIPLIER=0.90"
  echo "PRICING_SNF_TIER_1_MIN=8.0"; echo "PRICING_SNF_TIER_1_MULTIPLIER=0.97"
  echo "PRICING_SNF_TIER_2_MIN=8.5"; echo "PRICING_SNF_TIER_2_MULTIPLIER=1.00"
  echo "PRICING_SNF_TIER_3_MIN=9.0"; echo "PRICING_SNF_TIER_3_MULTIPLIER=1.05"
} > backend.env
cat > test.env << EOF
ENV_DIR=.
BACKEND_IMAGE=$BACKEND_IMAGE
FRONTEND_IMAGE=$FRONTEND_IMAGE
SITE_ADDRESS=http://localhost
PUBLIC_ORIGIN=http://localhost:8088
HSTS_MAX_AGE_SECONDS=2592000
MAX_BODY_BYTES=12582912
HTTP_PORT=8088
HTTPS_PORT=8443
PROOFS_SOURCE=proofs-test
EOF

echo "== starting $P"
if ! dc up -d --wait --wait-timeout 600; then fail "stack did not become healthy"; fi

echo "== checks"
for s in mysql backend web; do
  id=$(dc ps -q "$s" 2> /dev/null)
  if [ -z "$id" ]; then fail "$s: no container"; continue; fi
  st=$(docker inspect -f '{{.State.Health.Status}}' "$id" 2> /dev/null)
  [ "$st" = healthy ] && pass "$s healthy" || fail "$s health is '$st'"
  oom=$(docker inspect -f '{{.State.OOMKilled}}' "$id" 2> /dev/null)
  [ "$oom" = false ] && pass "$s not OOMKilled" || fail "$s OOMKilled=$oom"
  if [ "$s" != web ]; then
    [ -z "$(docker port "$id" 2> /dev/null)" ] && pass "$s publishes no ports" || fail "$s publishes ports"
  fi
done

code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

c=$(curl -s -o body.html -w '%{http_code}' "$URL/")
if [ "$c" = 200 ] && grep -qi '<html' body.html; then pass "/ returns HTML 200"; else fail "/ returned $c"; fi

curl -s -D hdr.txt -o /dev/null "$URL/api/v1/health"
c=$(code "$URL/api/v1/health")
n=$(grep -ic '^strict-transport-security:' hdr.txt)
[ "$c" = 200 ] && pass "/api/v1/health 200" || fail "/api/v1/health returned $c"
[ "$n" = 1 ] && pass "exactly one Strict-Transport-Security header" || fail "HSTS header count is $n"

c=$(code -H 'Origin: https://evil.example.test' "$URL/api/v1/health")
[ "$c" = 403 ] && pass "foreign Origin gets 403" || fail "foreign Origin returned $c"
c=$(code -H 'Origin: http://localhost:8088' "$URL/api/v1/health")
[ "$c" = 200 ] && pass "PUBLIC_ORIGIN gets 200" || fail "PUBLIC_ORIGIN returned $c"

c=$(code "$URL/assets/missing.js")
[ "$c" = 404 ] && pass "/assets/missing.js is 404" || fail "/assets/missing.js returned $c"

echo "== docker stats"
docker stats --no-stream $(dc ps -q 2> /dev/null)

if [ "$FAILS" -ne 0 ]; then
  echo "== logs"
  dc logs --tail 80 2>&1 | grep -v -i -E 'password|secret|key'
fi

echo
if [ "$FAILS" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILS checks)"; exit 1; fi
