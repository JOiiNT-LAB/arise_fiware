#!/usr/bin/env bash
# Test of dds-topics and of the configuration Orion-LD gets, in a throwaway container (nothing
# of the running stack is touched): orion/test.sh
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
docker compose build -q orion
docker run --rm -i --network none -v "$PWD/dds/config-dds.json:/dds/config-dds.json:ro" \
    --entrypoint bash arise_fiware-orion:1.14.0 <<'T'
set -uo pipefail
mkdir /dds-topics
ln -s "$(type -P true)" /tmp/orionld; PATH=/tmp:$PATH   # the entry point must not start a broker
t() { echo "{\"rt/$1\": {\"entityType\": \"T\", \"entityId\": \"urn:ngsi-ld:T:$1\", \"attribute\": \"a\"}}"; }
n=0
is() { if [ "$2" = "$3" ]; then echo "ok $1"; else echo "FAILED $1: '$2' instead of '$3'"; n=1; fi; }
topics() { entrypoint.sh >/dev/null && jq -c '.dds | [.ddsmodule.dds.domain, (.ngsild.topics | keys)]' /tmp/config-dds.json; }

is "no project"           "$(topics)" '[50,[]]'
is "first project"        "$(t a | dds-topics one)" changed
is "same again"           "$(t a | dds-topics one)" unchanged
is "second project"       "$(t b | dds-topics two)" changed
is "both are there"       "$(topics)" '[50,["rt/a","rt/b"]]'
is "topic of another"     "$(t a | dds-topics two 2>/dev/null; echo $?)" 1
is "not JSON"             "$(echo '{' | dds-topics one 2>/dev/null; echo $?)" 1
is "nothing at all"       "$(: | dds-topics one 2>/dev/null; echo $?)" 1
is "attribute missing"    "$(echo '{"rt/a": {"entityType": "T"}}' | dds-topics one 2>/dev/null; echo $?)" 1
is "path as project"      "$(t c | dds-topics ../x 2>/dev/null; echo $?)" 2
is "refused, so the same" "$(topics)" '[50,["rt/a","rt/b"]]'
is "project removed"      "$(echo '{}' | dds-topics one)" changed
is "the other one stays"  "$(topics)" '[50,["rt/b"]]'
exit $n
T
