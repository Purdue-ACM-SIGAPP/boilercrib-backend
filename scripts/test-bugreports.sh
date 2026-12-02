#!/usr/bin/env bash
# Smoke test for api/bugreports against a running local API.
#   docker compose up -d && dotnet run     (in another terminal)
#   bash scripts/test-bugreports.sh
# Sends 5 submissions, which is the per-IP limit for 10 minutes: wait 10 minutes
# (or restart `dotnet run`) before running it again.
set -u
API="${API:-http://127.0.0.1:5128/api}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

check() { # name expected actual
  if [ "$2" = "$3" ]; then echo "PASS  $1"; PASS=$((PASS+1)); else echo "FAIL  $1 (expected $2, got $3)"; FAIL=$((FAIL+1)); fi
}
json() { python3 -c "import json,sys; d=json.load(open('$1')); print($2)"; }

python3 - "$TMP" <<'PY'
import sys, os
d = sys.argv[1]
open(os.path.join(d, "shot.png"), "wb").write(b"\x89PNG\r\n\x1a\n" + b"\x00" * 64)
open(os.path.join(d, "fake.png"), "wb").write(b"this is not a png")
PY

signup() { # username -> token; prints the server's reply and stops if sign-up fails
  local code
  code=$(curl -s -o "$TMP/auth.json" -w "%{http_code}" -H "Content-Type: application/json" \
    -d "{\"username\":\"$1\",\"password\":\"test-password-123\",\"name\":\"Bug Tester\"}" "$API/User")
  if [ "$code" != "201" ]; then
    echo "Sign-up failed: HTTP $code from $API/User" >&2
    [ "$code" = "000" ] && echo "Nothing answered. Is \`dotnet run\` still running in the other tab?" >&2
    echo "Server said: $(head -c 500 "$TMP/auth.json")" >&2
    return 1
  fi
  json "$TMP/auth.json" "d['token']"
}

U1="bugtest-$RANDOM$RANDOM"; U2="bugtest-$RANDOM$RANDOM"
T1="$(signup "$U1")" || exit 1
T2="$(signup "$U2")" || exit 1

code=$(curl -s -o /dev/null -w "%{http_code}" -F "category=Other" -F "severity=Low" \
  -F "description=x" -F "files=@$TMP/shot.png" "$API/bugreports")
check "submit without a token is rejected" 401 "$code"

code=$(curl -s -o "$TMP/report.json" -w "%{http_code}" -H "Authorization: Bearer $T1" \
  -F "category=Crash / freeze" -F "severity=High" -F "description=App froze on the map" \
  -F "steps=1. Open map 2. Pinch" -F "files=@$TMP/shot.png" -F "screenshots=@$TMP/shot.png" \
  "$API/bugreports")
check "valid submit returns 201" 201 "$code"
ID="$(json "$TMP/report.json" "d['id']")"
REF="$(json "$TMP/report.json" "d['reference']")"
FILE_ID="$(json "$TMP/report.json" "d['attachments'][0]['fileId']")"
case "$REF" in BR-*) check "reference looks like BR-####" ok ok ;; *) check "reference looks like BR-####" BR-#### "$REF" ;; esac
check "status starts as Submitted" Submitted "$(json "$TMP/report.json" "d['status']")"
check "both files are stored" 2 "$(json "$TMP/report.json" "len(d['attachments'])")"

code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T1" \
  -F "category=Other" -F "severity=Low" -F "description=x" -F "files=@$TMP/fake.png" "$API/bugreports")
check "a non-image renamed to .png is rejected" 400 "$code"

code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T1" \
  -F "category=Other" -F "severity=Low" -F "description=x" "$API/bugreports")
check "submit with no attachment is rejected" 400 "$code"

code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T1" \
  -F "category=Nope" -F "severity=Low" -F "description=x" -F "files=@$TMP/shot.png" "$API/bugreports")
check "unknown category is rejected" 400 "$code"

curl -s -o "$TMP/mine.json" -H "Authorization: Bearer $T1" "$API/bugreports/mine"
check "report shows up in /mine" True "$(json "$TMP/mine.json" "any(r['id']=='$ID' for r in d)")"

code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T1" "$API/bugreports/$ID")
check "reporter can read the report" 200 "$code"

code=$(curl -s -o "$TMP/download.png" -w "%{http_code}" -H "Authorization: Bearer $T1" \
  "$API/bugreports/$ID/attachments/$FILE_ID")
check "reporter can download the attachment" 200 "$code"
cmp -s "$TMP/download.png" "$TMP/shot.png" && check "downloaded file matches upload" ok ok \
  || check "downloaded file matches upload" same different

code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T2" "$API/bugreports/$ID")
check "another user can't see the report" 404 "$code"

code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T1" "$API/bugreports")
check "students can't list all reports" 403 "$code"

# Admin checks: promote user 2 in the Docker MongoDB, then log in again for a token with the Admin role
if docker exec boilerrooms-mongo mongosh test --quiet \
    --eval "db.user.updateOne({ username: '$U2' }, { \$set: { accountType: 4 } })" >/dev/null 2>&1; then
  curl -s -o "$TMP/auth.json" -H "Content-Type: application/json" \
    -d "{\"username\":\"$U2\",\"password\":\"test-password-123\"}" "$API/User/login"
  TA="$(json "$TMP/auth.json" "d['token']")"

  code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $TA" "$API/bugreports?severity=High")
  check "admin can list reports" 200 "$code"

  code=$(curl -s -o "$TMP/updated.json" -w "%{http_code}" -X PATCH -H "Authorization: Bearer $TA" \
    -H "Content-Type: application/json" -d '{"status":"In review","adminNotes":"Reproduced"}' \
    "$API/bugreports/$ID/status")
  check "admin can change status" 200 "$code"
  check "status is now In review" "In review" "$(json "$TMP/updated.json" "d['status']")"

  code=$(curl -s -o /dev/null -w "%{http_code}" -X PATCH -H "Authorization: Bearer $TA" \
    -H "Content-Type: application/json" -d '{"status":"Done"}' "$API/bugreports/$ID/status")
  check "unknown status is rejected" 400 "$code"

  code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "Authorization: Bearer $TA" "$API/bugreports/$ID")
  check "admin can delete the report" 200 "$code"
  code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T1" "$API/bugreports/$ID/attachments/$FILE_ID")
  check "deleted report's files are gone" 404 "$code"
else
  echo "SKIP  admin checks (couldn't reach the boilerrooms-mongo container)"
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
