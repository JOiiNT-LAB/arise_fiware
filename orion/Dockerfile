FROM fiware/orion-ld:1.14.0

COPY --from=ghcr.io/jqlang/jq:1.7.1 /jq /usr/local/bin/jq
COPY --chmod=755 entrypoint.sh dds-topics /usr/local/bin/

ENTRYPOINT ["entrypoint.sh"]
