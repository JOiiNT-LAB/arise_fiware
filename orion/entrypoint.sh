#!/bin/bash
# Orion-LD entry point. The DDS Enabler reads one configuration file, at start only: build it
# from the stack's own part (config-dds.json) and the topics each project registered
# (dds-topics).
set -euo pipefail
shopt -s nullglob
jq -s '.[0] * {dds: {ngsild: {topics: (.[1:] | add // {})}}}' \
    /dds/config-dds.json /dds-topics/*.json > /tmp/config-dds.json
exec orionld -fg -multiservice -ngsiv1Autocast -configFile /tmp/config-dds.json "$@"
