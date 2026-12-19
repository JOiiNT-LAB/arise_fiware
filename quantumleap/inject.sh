#!/bin/sh
# Runs in the background while QuantumLeap starts (custom-init.sh).
#
# 1. Creates the subscriptions found in $SUBSCRIPTION_DIR (optional: projects
#    normally send their own over HTTP, see README.md).
# 2. Resumes every paused subscription that notifies this QuantumLeap, in the
#    default tenant and in every tenant Orion-LD knows (/ngsi-ld/ex/v1/tenants). Orion-LD
#    pauses a subscription after 3 failed notifications, e.g. while QuantumLeap was
#    down, and never resumes it on its own: data would silently stop reaching CrateDB.

if [ "$AUTOMATIC_SUBSCRIPTION" != "true" ]; then
    echo 'inject.sh: automatic subscription disabled'
    exit 0
fi

# With network_mode: host the service names do not resolve: the compose file sets
# CRATE_HOST and ORION_HOST to 127.0.0.1.
CRATE_HOST="${CRATE_HOST:-crate-db}"
ORION_HOST="${ORION_HOST:-orion}"
ORION="http://$ORION_HOST:1026/ngsi-ld/v1"
QL_PORT=8668
SUBSCRIPTION_DIR="${SUBSCRIPTION_DIR:-/src/ngsi-timeseries-api/src/subscriptions}"
CONTEXT='"@context": ["https://uri.etsi.org/ngsi-ld/v1/ngsi-ld-core-context.jsonld"]'

wait_for() {  # name url
    loops=30
    until [ "$(curl -s -o /dev/null -w '%{http_code}' "$2")" = "200" ]; do
        loops=$((loops - 1))
        if [ $loops -eq 0 ]; then
            echo "inject.sh: $1 did not start"
            exit 1
        fi
        sleep 5
    done
    echo "inject.sh: $1 is up"
}

wait_for CrateDB "http://$CRATE_HOST:4200"
wait_for Orion-LD "http://$ORION_HOST:1026/version"
# The subscriptions must not be created or resumed before QuantumLeap answers:
# three failed notifications pause them again.
wait_for QuantumLeap "http://127.0.0.1:$QL_PORT/version"

tenant_header() {  # tenant -> curl header (a harmless one for the default tenant)
    if [ -n "$1" ]; then echo "NGSILD-Tenant: $1"; else echo "X-Default-Tenant: 1"; fi
}

for file in "$SUBSCRIPTION_DIR"/*.json; do
    [ -e "$file" ] || continue
    tenant=$(jq -r '(.notification.endpoint.receiverInfo // [])[] | select(.key == "fiware-service") | .value' "$file")
    status=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$ORION/subscriptions/" \
        -H 'Content-Type: application/ld+json' -H "$(tenant_header "$tenant")" -d @"$file")
    case "$status" in
        201) echo "inject.sh: created $(jq -r .id "$file")" ;;
        409) echo "inject.sh: $(jq -r .id "$file") already exists" ;;
        *)   echo "inject.sh: $file not accepted (HTTP $status)" ;;
    esac
done

failed=0
tenants=$(curl -s -H 'Accept: application/json' "http://$ORION_HOST:1026/ngsi-ld/ex/v1/tenants" | jq -r '.[]?')
for tenant in "" $tenants; do
    header=$(tenant_header "$tenant")
    paused=$(curl -s -H "$header" -H 'Accept: application/json' "$ORION/subscriptions?limit=1000" |
        jq -r ".[]? | select(.isActive == false and (.notification.endpoint.uri | test(\":$QL_PORT/\"))) | .id")
    for id in $paused; do
        status=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH "$ORION/subscriptions/$id" \
            -H 'Content-Type: application/ld+json' -H "$header" -d "{\"isActive\": true, $CONTEXT}")
        if [ "$status" = "204" ]; then
            echo "inject.sh: resumed $id (tenant '${tenant:-default}')"
        else
            echo "inject.sh: could not resume $id (HTTP $status)"
            failed=1
        fi
    done
done
echo "inject.sh: done"
exit $failed
