#!/bin/bash
# tools/run-e2e-boot.sh
# Boots Liferay from the .ldmp the way `ldm run --samples` does, then checks
# that LDM deployed the site initializers and both sites came up themed.
# run-e2e.sh stops before the boot; this covers what happens after it.
#
# Needs Docker and a DXP activation key in LIFERAY_ACTIVATION_KEY_XML. The
# key goes into this throwaway project's deploy/ only; it is never packaged.
# Uses the LDM release pinned in tools/lib/ldm.sh.
#
# By default it builds the package (tools/build-ldmp.sh, which expects
# ./gradlew clean build to have run). Set LDMP=/path/to/ldm-cx-samples.ldmp to
# boot an existing package instead, e.g. a published release.
#
# The host name (LDM_HOST_NAME, default sample.local) must resolve to this
# machine. Credentials for the API checks: LIFERAY_USER / LIFERAY_PASSWORD
# (default test@liferay.com / test).
#
# LDM_E2E_TMP=<dir> puts the throwaway project under <dir> instead of the
# system temp dir. Docker must be able to mount it: with Colima, which only
# shares $HOME and /Volumes, use e.g. LDM_E2E_TMP="$HOME/.ldm-e2e-tmp".
#
# E2E_BOOT_HOOK=<executable> runs once all checks have run, while Liferay is
# still up, with BASE_URL, PROJECT_ID and PROJECT_DIR in its environment. Use it
# for extra, one-off checks; its exit code does not affect the result.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tools/lib/ldm.sh
source "${REPO_ROOT}/tools/lib/ldm.sh"

PROJECT_ID="e2e-boot"
# `--samples` requires a custom host name; with --no-ssl Liferay is served at
# http://<host>:8080, so the host must resolve here (CI adds it to /etc/hosts).
HOST_NAME="${LDM_HOST_NAME:-sample.local}"
BASE_URL="${LIFERAY_URL:-http://${HOST_NAME}:8080}"
AUTH="${LIFERAY_USER:-test@liferay.com}:${LIFERAY_PASSWORD:-test}"
# LDM_E2E_TMP: a parent Docker can mount (see the header).
if [ -n "${LDM_E2E_TMP:-}" ]; then
    mkdir -p "$LDM_E2E_TMP"
    WORK_DIR="$(mktemp -d "${LDM_E2E_TMP}/ldm-e2e.XXXXXX")"
else
    WORK_DIR="$(mktemp -d)"
fi
# Outside WORK_DIR, which is deleted on exit.
DIAG_DIR="${LDM_DIAG_DIR:-$(dirname "$WORK_DIR")/ldm-boot-diagnostics-$$}"

FAILED=0
fail() {
    echo "❌ $*"
    FAILED=1
}

if [ -z "${LIFERAY_ACTIVATION_KEY_XML:-}" ]; then
    echo "❌ ERROR: LIFERAY_ACTIVATION_KEY_XML is not set. An unlicensed portal never"
    echo "   deploys the site initializers, so there would be nothing to check."
    exit 1
fi

if ! getent hosts "$HOST_NAME" >/dev/null 2>&1 && ! ping -c1 -t1 "$HOST_NAME" >/dev/null 2>&1; then
    echo "❌ ERROR: ${HOST_NAME} does not resolve; add '127.0.0.1 ${HOST_NAME}' to /etc/hosts."
    exit 1
fi

ensure_ldm "${WORK_DIR}/bin"
echo "🚀 Boot E2E for LDM Samples (LDM ${LDM_VERSION})"

# 1. The package.
if [ -n "${LDMP:-}" ]; then
    PACKAGE="$LDMP"
else
    LDM_BUILD_DIR="${WORK_DIR}/build" "${REPO_ROOT}/tools/build-ldmp.sh"
    PACKAGE="${REPO_ROOT}/ldm-cx-samples.ldmp"
fi
echo "📦 Package: ${PACKAGE} ($(du -h "$PACKAGE" | cut -f1))"

# 2. Point LDM at it as the samples root (see run-e2e.sh: LDM_SAMPLES_PATH
#    beats the cache and never downloads).
INSPECT_DIR="${WORK_DIR}/inspect"
SAMPLES_ROOT="${WORK_DIR}/samples"
mkdir -p "$INSPECT_DIR" "$SAMPLES_ROOT"
tar -xzf "$PACKAGE" -C "$INSPECT_DIR"
tar -xzf "${INSPECT_DIR}/files.tar.gz" -C "$SAMPLES_ROOT"
cp "${INSPECT_DIR}/meta" "${SAMPLES_ROOT}/meta"
export LDM_SAMPLES_PATH="$SAMPLES_ROOT"

PROJECT_DIR="${WORK_DIR}/${PROJECT_ID}"
cleanup() {
    local status=$?
    # Diagnostics are collected on every run, so a passing boot's timeline can
    # be compared with a failing one; the log tail is printed only on failure.
    echo "ℹ️ Collecting diagnostics in ${DIAG_DIR}"
    mkdir -p "$DIAG_DIR"
    docker ps -a > "${DIAG_DIR}/containers.txt" 2>&1 || true
    docker ps -aq --filter "name=^${PROJECT_ID}-" | xargs -r docker inspect \
        --format '{{.Name}} status={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} oom={{.State.OOMKilled}} restarts={{.RestartCount}} exit={{.State.ExitCode}}' \
        > "${DIAG_DIR}/container-state.txt" 2>&1 || true
    docker logs "$PROJECT_ID" > "${DIAG_DIR}/liferay.log" 2>&1 || true
    ls -laR "${PROJECT_DIR}/deploy" "${PROJECT_DIR}/osgi" "${PROJECT_DIR}/.ldm" \
        > "${DIAG_DIR}/project-dirs.txt" 2>&1 || true
    # The project's logs/ holds what LDM writes there, such as the thread dump
    # it takes when a site initializer never finishes (LDM-#2659).
    if [ -d "${PROJECT_DIR}/logs" ]; then
        cp -R "${PROJECT_DIR}/logs" "${DIAG_DIR}/project-logs" 2>/dev/null || true
    fi
    if [ "$status" -ne 0 ] || [ "$FAILED" -ne 0 ]; then
        tail -n 150 "${DIAG_DIR}/liferay.log" || true
    fi
    ldm down "$PROJECT_ID" --non-interactive || true
    # Never leave the activation key (or the throwaway project) behind.
    rm -f "${PROJECT_DIR}/deploy/activation-key.xml"
    rm -rf "$WORK_DIR" 2>/dev/null || echo "⚠️ Could not fully remove ${WORK_DIR}"
    return "$status"
}
trap cleanup EXIT
# A timeout (CI wraps this script in `timeout`) or Ctrl-C still runs cleanup,
# so a hung boot keeps its diagnostics and never leaves the key behind.
trap 'echo "❌ Boot E2E interrupted (timed out?)."; exit 124' TERM INT

# 3. Seed the project, stage the licence, boot, and wait for every deployable
#    (the site initializers deploy only once Liferay is healthy).
cd "$WORK_DIR"
docker network create liferay-net >/dev/null 2>&1 || true
ldm init "$PROJECT_ID" -y --samples --host-name "$HOST_NAME" --no-ssl
mkdir -p "${PROJECT_DIR}/deploy"
printf '%s' "$LIFERAY_ACTIVATION_KEY_XML" > "${PROJECT_DIR}/deploy/activation-key.xml"
# Under GitHub Actions LDM applies its lean profile, which adds
# -XX:TieredStopAtLevel=1 and so caps the JIT code cache at 48 MB. The cache
# fills while the site initializers run, and the EcoPulse initializer can then
# abort silently (#40). Pass the lean heap and metaspace without that flag.
# The tuning flags such as --jvm-tiered-stop-at-level are ignored once
# `ldm init` has stored the JVM options (LDM-#2670), so give the whole string.
# Drop this once LDM's lean profile stops setting the flag (LDM-#2669).
run_args=(--fast-login)
if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    run_args+=(--jvm-args "-Xms1536m -Xmx2048m -XX:MaxMetaspaceSize=512m -XX:MetaspaceSize=512m")
fi
ldm -y run "$PROJECT_ID" "${run_args[@]}"
ldm wait "$PROJECT_ID" --non-interactive --wait-for-deployables

# 4. Check the sites through the portal itself.
echo "🔍 Checking the sites..."
api() { curl -fsS -u "$AUTH" "${BASE_URL}/api/jsonws/$1"; }

COMPANY_ID="$(api 'company/get-company-by-web-id?webId=liferay.com' |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["companyId"])')"
GROUPS_JSON="${WORK_DIR}/groups.json"
api "group/get-groups?companyId=${COMPANY_ID}&parentGroupId=0&site=true" > "$GROUPS_JSON"
python3 -c 'import json,sys
for g in json.load(open(sys.argv[1])):
    print("  %s  %-16s %-24s %s" % (g["groupId"], g["externalReferenceCode"], g["friendlyURL"], g["groupKey"]))' "$GROUPS_JSON"

# check_site <site ERC> <theme CSS client extension ERC> <favicon client
#            extension ERC> <fragment keys the home page must render...>
check_site() {
    local erc="$1" theme="$2" favicon="$3" row group_id friendly layouts html fragment
    shift 3
    row="$(python3 -c 'import json,sys
for g in json.load(open(sys.argv[1])):
    if g["externalReferenceCode"] == sys.argv[2]:
        print(g["groupId"], g["friendlyURL"])' "$GROUPS_JSON" "$erc")"
    if [ -z "$row" ]; then
        fail "site ${erc}: not found"
        return
    fi
    read -r group_id friendly <<< "$row"

    layouts="$(api "layout/get-layouts-count?groupId=${group_id}&privateLayout=false")"
    echo "  ${erc}: ${layouts} public pages"
    [ "${layouts:-0}" -ge 1 ] || fail "site ${erc}: no public pages; was the initializer applied?"

    if ! html="$(curl -fsS "${BASE_URL}/web${friendly}/home")"; then
        fail "site ${erc}: /web${friendly}/home did not load"
        return
    fi
    # FreeMarker that did not run, or a configuration the fragment never declared.
    if grep -qE '\[configuration\.|\$\{configuration' <<< "$html"; then
        fail "site ${erc}: unresolved fragment configuration on /web${friendly}/home: $(grep -oE '\[configuration\.[A-Za-z]*\]|\$\{configuration[^}]*\}' <<< "$html" | sort -u | tr '\n' ' ')"
    fi
    for fragment in "$@"; do
        grep -q "$fragment" <<< "$html" || fail "site ${erc}: fragment ${fragment} not rendered on /web${friendly}/home"
    done
    grep -q "$favicon" <<< "$html" || fail "site ${erc}: /web${friendly}/home does not use the ${favicon} favicon"
    # The style book (imported for the brand's token definition) writes its
    # values into the page head; Georgia headings come only from it.
    if grep -qE -- '--headings-font-family: *Georgia' <<< "$html"; then
        echo "  ${erc}: style book applied"
    else
        fail "site ${erc}: style book values missing from /web${friendly}/home"
    fi
    # A theme CSS client extension replaces Classic's clay.css, so it must be
    # a full Clay build, not a stub.
    local clay_href clay_size
    clay_href="$(grep -oE "href=\"[^\"]*${theme}[^\"]*/clay\.css[^\"]*\"" <<< "$html" | head -1 | sed -E 's/^href="|"$//g; s/&amp;/\&/g')"
    if [ -n "$clay_href" ]; then
        clay_size="$(curl -fsS "${BASE_URL}${clay_href#"$BASE_URL"}" | wc -c | tr -d ' ')"
        if [ "${clay_size:-0}" -gt 100000 ]; then
            echo "  ${erc}: ${theme} clay.css is ${clay_size} bytes"
        else
            fail "site ${erc}: ${theme} clay.css is only ${clay_size:-0} bytes"
        fi
    else
        fail "site ${erc}: no ${theme} clay.css linked from /web${friendly}/home"
    fi
    if grep -q "$theme" <<< "$html"; then
        echo "  ${erc}: /web${friendly}/home uses ${theme}"
    else
        fail "site ${erc}: /web${friendly}/home does not use the ${theme} theme CSS"
        echo "  Stylesheets on /web${friendly}/home:"
        grep -oE '<link[^>]*stylesheet[^>]*>' <<< "$html" | grep -oE 'href="[^"]*"' | sed 's/^/    /' || true
        echo "  Fragments rendered: $(grep -oE 'eco-hero|initiative-card|grid-monitor|impact-slider' <<< "$html" | sort -u | tr '\n' ' ')"
        echo "  Home page as Liferay sees it (headless-delivery):"
        curl -sS -u "$AUTH" "${BASE_URL}/o/headless-delivery/v1.0/sites/${group_id}/site-pages/home" |
            python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
except Exception as e:
    print("    (unreadable:", e, ")"); sys.exit()
pd=d.get("pageDefinition") or {}
print("    title:", d.get("title"), "| plid/id:", d.get("id"))
print("    settings:", json.dumps(pd.get("settings"), sort_keys=True))
print("    top-level elements:", [e.get("type") for e in (pd.get("pageElement") or {}).get("pageElements", [])])
if "status" in d or "title" not in d: print("    raw:", json.dumps(d)[:400])' || true
        echo "  Master pages in the site:"
        curl -sS -u "$AUTH" "${BASE_URL}/o/headless-admin-site/v1.0/sites/${erc}/master-pages?pageSize=50" |
            python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
except Exception as e:
    print("    (unreadable:", e, ")"); sys.exit()
items=d.get("items")
if items is None: print("    raw:", json.dumps(d)[:400]); sys.exit()
for e in items:
    print("    " + json.dumps({k: e.get(k) for k in ("name", "key", "externalReferenceCode")}))
if not items: print("    (none)")' || true
    fi
}
check_site ecopulse-site ecopulse-brand ecopulse-favicon eco-hero grid-monitor impact-calculator initiative-card impact-slider
check_site L_GUEST veridian-brand veridian-favicon eco-hero initiative-card

# The impact slider on the EcoPulse home page lists the high-impact initiatives
# (the GreenInitiative collection provider, filtered by minimum impact).
slider_state() { python3 -c 'import re,sys
m = re.search(r"<div class=\"impact-slider.*?</div>\s*</div>\s*$|<div class=\"impact-slider.*", sys.stdin.read(), re.S)
if not m: print("missing"); sys.exit()
s = m.group(0)
print("%d cards" % s.count("card-title") if "card-title" in s else ("empty" if "No high-impact" in s else "broken"))'; }
slider="$(curl -fsS "${BASE_URL}/web/ecopulse-smart-city/home" | slider_state)" || slider="unreachable"
if [ "$slider" = "empty" ]; then
    echo "  impact slider as an administrator: $(curl -fsS -u "$AUTH" "${BASE_URL}/web/ecopulse-smart-city/home" | slider_state)"
fi
# Seed data: three initiatives have impact >= 75 (the slider's default minimum).
case "$slider" in
    "3 cards") echo "  ✅ impact slider: ${slider}" ;;
    *) fail "impact slider: ${slider} (expected 3 cards)" ;;
esac

# 5. Check the content the initializers and ecopulse-batch should have added.
#    py <path> <python expression over d, the JSON reply> prints the expression,
#    or the HTTP error, so each check shows what Liferay actually returned.
py() {
    local path="$1" expr="$2" body
    body="$(curl -sS -u "$AUTH" -w '\n%{http_code}' "${BASE_URL}${path}" 2>&1)" || true
    python3 -c 'import json,sys
body, code = sys.argv[1].rsplit("\n", 1)
if code != "200":
    print("HTTP %s: %s" % (code, body[:300].replace("\n", " "))); sys.exit()
d = json.loads(body)
print(eval(sys.argv[2]))' "$body" "$expr"
}
# expect <label> <python condition over d> <path> <python expression shown>
expect() {
    local label="$1" cond="$2" path="$3" show="$4" ok
    ok="$(py "$path" "bool(${cond})")"
    if [ "$ok" = "True" ]; then
        echo "  ✅ ${label}: $(py "$path" "$show")"
    else
        fail "${label}: $(py "$path" "$show")"
    fi
}

echo "🔍 Checking objects..."
for object in ecopulse-energy-sector:energysectors ecopulse-green-initiative:greeninitiatives; do
    erc="${object%%:*}" rest="${object#*:}"
    expect "object ${erc}" 'd.get("status", {}).get("label") == "approved"' \
        "/o/object-admin/v1.0/object-definitions/by-external-reference-code/${erc}" \
        '(d.get("name"), d.get("className"), d.get("status"))'
    expect "entries /o/c/${rest}" 'd.get("totalCount", 0) >= 5' \
        "/o/c/${rest}?pageSize=50&fields=externalReferenceCode" \
        '(d.get("totalCount"), [e.get("externalReferenceCode") for e in d.get("items", [])])'
done
# Visitors see the objects through the custom elements and display pages.
for rest in energysectors greeninitiatives; do
    if guest="$(curl -fsS "${BASE_URL}/o/c/${rest}?pageSize=1")" &&
        [ "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("totalCount", 0))' "$guest")" -ge 1 ]; then
        echo "  ✅ guest can read /o/c/${rest}"
    else
        fail "guest cannot read /o/c/${rest}: ${guest:0:200}"
    fi
done
expect "workflow definition Machine Approver" 'any(e.get("name") == "Machine Approver" for e in d.get("items", []))' \
    "/o/headless-admin-workflow/v1.0/workflow-definitions?pageSize=50" \
    '[e.get("name") for e in d.get("items", [])]'
expect "high-impact initiatives tagged" 'len([e for e in d.get("items", []) if "high-impact" in (e.get("keywords") or [])]) >= 1' \
    "/o/c/greeninitiatives?pageSize=50" \
    '[(e.get("externalReferenceCode"), e.get("impactLevel"), e.get("keywords")) for e in d.get("items", [])]'

# check_content <site ERC> <navigation menu name>
check_content() {
    local erc="$1" menu="$2" group_id
    group_id="$(python3 -c 'import json,sys
for g in json.load(open(sys.argv[1])):
    if g["externalReferenceCode"] == sys.argv[2]: print(g["groupId"])' "$GROUPS_JSON" "$erc")"
    [ -n "$group_id" ] || return 0
    echo "🔍 Checking ${erc} content..."
    expect "${erc} navigation menu '${menu}'" \
        "any(m.get('name') == '${menu}' and m.get('navigationMenuItems') for m in d.get('items', []))" \
        "/o/headless-admin-site/v1.0/sites/${erc}/navigation-menus?pageSize=50" \
        '[(m.get("name"), [i.get("name") for i in m.get("navigationMenuItems") or []]) for m in d.get("items", [])]'
    expect "${erc} display page template" \
        'any("Energy Sector" in (t.get("name") or "") for t in d.get("items", []))' \
        "/o/headless-admin-site/v1.0/sites/${erc}/display-page-templates?pageSize=50" \
        '[(t.get("name"), (t.get("contentTypeReference") or {}).get("className")) for t in d.get("items", [])]'
    # The list exists once the initializer ran; it only returns entries once its
    # scope includes the Global site, which an initializer cannot set.
    expect "${erc} asset list high-impact-initiatives" '"totalCount" in d' \
        "/o/headless-delivery/v1.0/sites/${group_id}/content-sets/by-key/high-impact-initiatives/content-set-elements?pageSize=50" \
        '(d.get("totalCount"), [e.get("title") for e in d.get("items", [])])'
    expect "${erc} news articles" \
        'd.get("totalCount", 0) >= 7 and "[$" not in json.dumps(d)' \
        "/o/headless-delivery/v1.0/sites/${group_id}/structured-contents?pageSize=50&fields=title,contentFields" \
        '(d.get("totalCount"), sorted(set(__import__("re").findall(r"\[\$[A-Z_]+:[^$]*\$\]", json.dumps(d)))))'
}
check_content ecopulse-site "Main Navigation"
check_content L_GUEST "Veridian Main Navigation"

echo "🔍 Checking search blueprints..."
expect "search blueprints" \
    'all(any(b.get("externalReferenceCode") == e for b in d.get("items", [])) for e in ("ecopulse-gi-finder", "veridian-gi-finder"))' \
    "/o/search-experiences-rest/v1.0/sxp-blueprints?pageSize=50" \
    '[(b.get("externalReferenceCode"), b.get("title")) for b in d.get("items", [])]'

# Every initiative is linked to its energy sector.
check_links() {
    expect "initiatives linked to sectors$1" \
        'd.get("totalCount") == 5 and all((e.get("r_targetEnergySector_c_energySectorId") or 0) > 0 for e in d.get("items", []))' \
        "/o/c/greeninitiatives?pageSize=50" \
        '[(e.get("externalReferenceCode"), e.get("r_targetEnergySector_c_energySectorERC")) for e in d.get("items", [])]'
}
check_links ""

# The grid-monitor and impact-calculator fragments carry custom element tags,
# which define nothing unless the page loads the client extension's script
# (#38): the EcoPulse home page (the only page that places them; the Veridian
# home page doesn't) must reference both scripts, and Liferay must serve them.
echo "🔍 Checking the custom element scripts..."
for site in ecopulse-smart-city; do
    home_file="${WORK_DIR}/home-${site}.html"
    curl -sSL -o "$home_file" "${BASE_URL}/web/${site}" || true
    for cx in ecopulse-grid-map ecopulse-impact-calculator; do
        script="/o/${cx}/main.js"
        if ! grep -q "src=\"${script}\"" "$home_file"; then
            fail "${site} home page does not load ${script}"
            continue
        fi
        type="$(curl -s -o /dev/null -w '%{http_code} %{content_type}' "${BASE_URL}${script}" || true)"
        case "$type" in
            "200 "*javascript*) echo "  ✅ ${site} loads ${script} (${type})" ;;
            *) fail "${site} loads ${script}, which returns '${type}'" ;;
        esac
    done
done

# The Energy Sector display page renders a sector for a visitor, on both sites.
echo "🔍 Checking display pages..."
sector_id="$(py "/o/c/energysectors/by-external-reference-code/N-1" 'd.get("id")')"
separator="$(py "/o/object-admin/v1.0/object-definitions/by-external-reference-code/ecopulse-energy-sector" 'd.get("friendlyURLSeparator")')"
for site in ecopulse-smart-city guest; do
    url="${BASE_URL}/web/${site}/${separator}/${sector_id}"
    page_file="${WORK_DIR}/display-page.html"
    code="$(curl -sSL -o "$page_file" -w '%{http_code} %{url_effective}' "$url" || true)"
    final_url="${code#* }"
    code="${code%% *}"
    if [ "$code" = "200" ] && grep -q "energy-sector-details" "$page_file" &&
        grep -q "Veridian North" "$page_file" && grep -qE '>\s*64\s*<' "$page_file"; then
        echo "  ✅ display page /web/${site}/${separator}/${sector_id} shows Veridian North"
    else
        fail "display page ${url} did not render sector N-1 (Veridian North, load 64): HTTP ${code} at ${final_url}"
        echo "    title: $(grep -o '<title>[^<]*' "$page_file" | head -1)"
        echo "    markers: energy-sector-details=$(grep -c energy-sector-details "$page_file") eco-hero=$(grep -c eco-hero "$page_file") 'Veridian North'=$(grep -c 'Veridian North' "$page_file")"
        grep -oE '<[^>]*data-lfr-editable-id="(sector-name|current-load|status)"[^>]*>[^<]*' "$page_file" | head -5 | sed 's/^/    /' || true
    fi
done

# The eco-hero logo is an editable image mapped to the imported document; a
# hard-coded /documents/group/... path is not a URL Liferay serves (#39).
echo "🔍 Checking the eco-hero logo..."
for site in ecopulse-smart-city guest; do
    home_file="${WORK_DIR}/home-${site}.html"
    curl -sSL -o "$home_file" "${BASE_URL}/web/${site}" || true
    logo="$(python3 -c '
import re, sys
html = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.search(r"<img[^>]*data-lfr-editable-id=\"logo\"[^>]*>", html)
src = re.search(r"\bsrc=\"([^\"]+)\"", m.group(0)) if m else None
print(src.group(1).replace("&amp;", "&") if src else "")
' "$home_file")"
    case "$logo" in
        "") code="no logo img" ;;
        http*) code="$(curl -s -o /dev/null -w '%{http_code}' "$logo" || true)" ;;
        *) code="$(curl -s -o /dev/null -w '%{http_code}' "${BASE_URL}${logo}" || true)" ;;
    esac
    if [ "$code" = "200" ]; then
        echo "  ✅ ${site} eco-hero logo ${logo%%\?*} -> 200"
    else
        fail "${site} eco-hero logo '${logo}' -> ${code}"
    fi
done

# The company-wide fragment zips (deploy/ecopulse-supplemental-fragments.zip,
# deploy/responsive-menus.zip) must end up as company-wide fragment
# collections, with their fragments. Liferay imports deploy/ fragment zips
# with groupId 0 (shared by every site), not into the Global site's group.
echo "🔍 Checking the global fragment collections..."
collections="$(api "fragment.fragmentcollection/get-fragment-collections?groupId=0" || echo '[]')"
for want in "EcoPulse Supplemental:utility-status,emergency-alert" "EcoPulse Navigation:responsive-menu"; do
    name="${want%%:*}"
    collection_id="$(python3 -c 'import json,sys
print(next((str(c["fragmentCollectionId"]) for c in json.loads(sys.argv[1]) if c.get("name") == sys.argv[2]), ""))' "$collections" "$name")"
    if [ -z "$collection_id" ]; then
        fail "global fragment collection '${name}' is missing (collections: $(python3 -c 'import json,sys; print([c.get("name") for c in json.loads(sys.argv[1])])' "$collections"))"
        continue
    fi
    entries="$(api "fragment.fragmententry/get-fragment-entries?fragmentCollectionId=${collection_id}" || echo '[]')"
    keys="$(python3 -c 'import json,sys; print(",".join(sorted(e.get("fragmentEntryKey", "") for e in json.loads(sys.argv[1]))))' "$entries")"
    missing=""
    wanted="${want#*:}"
    for key in ${wanted//,/ }; do
        [[ ",${keys}," == *",${key},"* ]] || missing="${missing} ${key}"
    done
    if [ -z "$missing" ]; then
        echo "  ✅ global collection '${name}': ${keys}"
    else
        fail "global collection '${name}' lacks:${missing} (has: ${keys:-nothing})"
    fi
done

# Re-importing ecopulse-batch (a redeploy, or a new release on an existing
# project) updates the object definitions; it must not drop the relationship.
echo "🔍 Redeploying ecopulse-batch..."
batch_zip="$(find "$SAMPLES_ROOT" -name 'ecopulse-batch*.zip' | head -1)"
before="$(docker logs "$PROJECT_ID" 2>&1 | grep -c 'Finished batch engine import task' || true)"
# A byte-identical zip is ignored, so add a zip comment: same contents, new file.
redeploy_zip="${WORK_DIR}/ecopulse-batch.zip"
if [ -n "$batch_zip" ] && cp "$batch_zip" "$redeploy_zip" &&
    python3 -c 'import sys,zipfile
with zipfile.ZipFile(sys.argv[1], "a") as z: z.comment = b"e2e-boot redeploy"' "$redeploy_zip" &&
    installed_zip="$(find "${PROJECT_DIR}/osgi" -name 'ecopulse-batch*.zip' 2>/dev/null | head -1)" &&
    [ -n "$installed_zip" ] &&
    # Replace the installed zip on the host side, as LDM deploys: Liferay's
    # auto-deploy cannot overwrite it inside the container.
    { cp "$redeploy_zip" "$installed_zip" 2>/dev/null || sudo -n cp "$redeploy_zip" "$installed_zip"; }; then
    for _ in $(seq 1 36); do
        sleep 5
        after="$(docker logs "$PROJECT_ID" 2>&1 | grep -c 'Finished batch engine import task' || true)"
        [ "$after" -ge $((before + 3)) ] && break
    done
    if [ "${after:-0}" -ge $((before + 3)) ]; then
        echo "  ecopulse-batch re-imported ($((after - before)) import tasks)"
        check_links " after re-import"
    else
        fail "ecopulse-batch was not re-imported after a redeploy ($((${after:-0} - before)) of 3 import tasks)"
        echo "    Liferay log since the redeploy:"
        docker logs --since 4m "$PROJECT_ID" 2>&1 | grep -iE 'ecopulse|batch|deploy|client.?extension' | tail -25 | cut -c1-260 | sed 's/^/    /' || true
    fi
else
    fail "could not redeploy ecopulse-batch (package zip: ${batch_zip:-none}; installed: ${installed_zip:-none})"
fi

# The CX service containers (the Node services) must end the run healthy,
# with a Docker healthcheck (from their LCP.json probes, #49), never
# OOM-killed (#46) and never restarted. Checked last, so it covers the whole
# run, including the batch redeploy.
echo "🔍 Checking the service containers..."
services="$(docker ps -a --format '{{.Names}}' --filter "name=^${PROJECT_ID}-" | grep -vx "${PROJECT_ID}-db" | sort || true)"
if [ -z "$services" ]; then
    fail "no CX service containers found for ${PROJECT_ID}"
fi
for svc in $services; do
    state=""
    # A container can still be "starting" its healthcheck; give it 2 minutes.
    for _ in $(seq 1 24); do
        state="$(docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{.State.OOMKilled}} {{.RestartCount}}' "$svc" 2>/dev/null || echo "missing")"
        case "$state" in *" starting "*) sleep 5 ;; *) break ;; esac
    done
    read -r status health oom restarts <<< "$state"
    if [ "$status" = "running" ] && [ "$health" = "healthy" ] && [ "$oom" = "false" ] && [ "$restarts" = "0" ]; then
        echo "  ✅ ${svc}: running, healthy, no OOM kill, no restarts"
    else
        fail "${svc}: status=${status} health=${health} oom=${oom} restarts=${restarts:-?}"
        docker logs --tail 20 "$svc" 2>&1 | sed 's/^/    /' || true
    fi
    # Memory: the limit LDM set from LCP.json "memory", the current usage and
    # the cgroup's peak since start (cgroup v2 memory.peak, v1 max_usage), so
    # the LCP.json values can be sized from measurements.
    limit="$(docker inspect --format '{{.HostConfig.Memory}}' "$svc" 2>/dev/null || echo 0)"
    usage="$(docker stats --no-stream --format '{{.MemUsage}}' "$svc" 2>/dev/null || echo '?')"
    peak="$(docker exec "$svc" sh -c 'cat /sys/fs/cgroup/memory.peak 2>/dev/null || cat /sys/fs/cgroup/memory/memory.max_usage_in_bytes 2>/dev/null' 2>/dev/null || true)"
    mem_line="${svc}: limit=$(( ${limit:-0} / 1048576 ))MiB usage=${usage} peak=$(( ${peak:-0} / 1048576 ))MiB"
    echo "    📏 ${mem_line}"
    mkdir -p "$DIAG_DIR"
    echo "$mem_line" >> "${DIAG_DIR}/service-memory.txt"
done

# Optional extra checks while Liferay is still up (see the header).
if [ -n "${E2E_BOOT_HOOK:-}" ]; then
    echo "🔍 Running E2E_BOOT_HOOK ${E2E_BOOT_HOOK}..."
    BASE_URL="$BASE_URL" PROJECT_ID="$PROJECT_ID" PROJECT_DIR="$PROJECT_DIR" "$E2E_BOOT_HOOK" || true
fi

if [ "$FAILED" -ne 0 ]; then
    echo "❌ Boot E2E failed."
    exit 1
fi
echo "🎉 Boot E2E passed."
