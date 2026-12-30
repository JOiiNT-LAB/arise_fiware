#!/usr/bin/env bash
# Test of typed-table with the real CrateDB and QuantumLeap, in throwaway containers on a network
# of their own (the running stack is not touched): quantumleap/test.sh
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
docker compose build -q quantumleap
id=typed_table_test_$$
trap 'docker rm -fv "$id-ql" "$id-crate" >/dev/null 2>&1; docker network rm "$id" >/dev/null 2>&1' EXIT
docker network create "$id" >/dev/null
docker run -d --name "$id-crate" --network "$id" --network-alias crate -e CRATE_HEAP_SIZE=512m \
    crate:5.6.5 crate -Cdiscovery.type=single-node >/dev/null
docker run -d --name "$id-ql" --network "$id" -e CRATE_HOST=crate -e AUTOMATIC_SUBSCRIPTION=false \
    arise_fiware-quantumleap:1.0.0 >/dev/null
docker exec -i "$id-ql" python - <<'T'
import subprocess, sys, time
import requests

def sql(stmt):
    r = requests.post("http://crate:4200/_sql", json={"stmt": stmt}, timeout=30).json()
    return r.get("rows", r)

def up(url):
    for _ in range(60):
        try:
            if requests.get(url, timeout=2).ok:
                return
        except requests.RequestException:
            pass
        time.sleep(1)
    sys.exit(f"{url} did not start")

def typed_table(text):
    r = subprocess.run(["typed-table"], input=text, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, universal_newlines=True)
    return r.returncode, r.stdout.strip(), r.stderr.strip()

def notify(kind, **attrs):
    entity = {"id": f"urn:{kind}", "type": kind, **attrs}
    r = requests.post("http://localhost:8668/v2/notify", json={"data": [entity]},
                      headers={"fiware-service": "t"}, timeout=30)
    assert r.ok, r.text

failed = False
def check(what, got, expected):
    global failed
    ok = got == expected
    failed |= not ok
    print(f"ok {what}" if ok else f"FAILED {what}: {got!r} instead of {expected!r}")

up("http://crate:4200"); up("http://localhost:8668/version")
OLD = '{"tenant": "t", "type": "Pose", "attributes": {"heat": "DOUBLE PRECISION", "poseData": {"arm": {"angle": "DOUBLE PRECISION"}}}}'
NEW = OLD.replace('{"angle"', '{"side": "TEXT", "angle"')
def pose(v):
    return {"heat": {"type": "Number", "value": v},
            "poseData": {"type": "StructuredValue", "value": {"arm": {"angle": v}}}}

check("created", typed_table(OLD), (0, 'table "mtt"."etpose": created', ""))
notify("Pose", **pose(0)); notify("Pose", **pose(63.43), extra={"type": "Text", "value": "x"})
sql("REFRESH TABLE mtt.etpose")
check("decimals kept after a first 0, unseen attribute added by QuantumLeap",
      sql("SELECT heat, posedata['arm']['angle'], extra FROM mtt.etpose ORDER BY heat"),
      [[0.0, 0.0, None], [63.43, 63.43, "x"]])
check("again", typed_table(OLD), (0, 'table "mtt"."etpose": exists', ""))
check("new field added", typed_table(NEW),
      (0, "table \"mtt\".\"etpose\": exists, added posedata['arm']['side']", ""))
check("history kept", sql("SELECT count(*) FROM mtt.etpose"), [[2]])

notify("Bare", **pose(0))
code, _, err = typed_table(OLD.replace("Pose", "Bare", 1))
check("table made by QuantumLeap reported as not decimal", (code, "not decimal" in err), (0, True))

for what, bad in [("not JSON", "{"), ("no tenant", '{"type": "A", "attributes": {}}'),
                  ("unknown type", OLD.replace("DOUBLE PRECISION", "FLOATY")),
                  ("SQL in a name", OLD.replace("angle", "a' ; DROP"))]:
    check("refused: " + what, typed_table(bad)[0], 1)
sys.exit(failed)
T
