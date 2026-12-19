# arise_fiware

The FIWARE stack shared by the ARISE projects (ARISE v2, ARISE Ergo v2): one Orion-LD, one
QuantumLeap, one CrateDB and one Grafana for all of them. Nothing in this repository belongs to a
project: each project keeps its own subscriptions and dashboards and sends them to the stack over
HTTP (see [Adding a project](#adding-a-project)).

| Service | Image | Port (host network) | Container |
|---|---|---|---|
| MongoDB | `mongo:4.4` | 27017 | `fiware_mongodb` |
| Orion-LD | `fiware/orion-ld:1.13.0-PRE-1858` | 1026 | `fiware_orion` |
| CrateDB | `crate:5.6.5` | 4200 (HTTP), 5432 (PostgreSQL) | `fiware_crate` |
| QuantumLeap | `fiware/quantum-leap:1.0.0` + `quantumleap/` | 8668 | `fiware_quantumleap` |
| Grafana | `grafana/grafana:latest` (tested with 13.3.2) | 3000 | `fiware_grafana` |

Data lives in the volumes `arise_fiware_mongodb`, `arise_fiware_crate` and `arise_fiware_grafana`,
so it survives `docker compose down`.

## Start and stop

```bash
docker compose up -d --build   # first time; then: docker compose up -d
docker compose stop
```

Every service uses the host network, so the ports above are fixed: only one FIWARE stack can run on
a machine. Stop any other one first (for example the stack built into `arise_ergo_dckr` v1, whose
containers are named `orion`, `mongodb`, `crate-db`, `quantumleap`, `grafana`).

Grafana: <http://localhost:3000>, `admin` / `admin` the first time. The data source `CrateDB`
(uid `cratedb`) is provisioned; the Infinity plugin is installed at start-up (needs the network).

## Tenants

Each project writes to its own NGSI-LD tenant: the `NGSILD-Tenant: <tenant>` header on every
request to Orion-LD. QuantumLeap stores the entities of tenant `<tenant>` in the CrateDB schema
`mt<tenant>` (entity type `ErgoData` → table `mt<tenant>.etergodata`); the default tenant goes to
the schema `doc`. A tenant only sees its own entities and subscriptions.

| Project | Tenant | CrateDB schema |
|---|---|---|
| ARISE Ergo v2 | `arise_ergo` | `mtarise_ergo` |

## Adding a project

A project needs three things, all over HTTP, from a script of its own run at every start (it must
be idempotent):

1. **Its entities in Orion-LD**, in its tenant (`POST /ngsi-ld/v1/entityOperations/upsert`, header
   `NGSILD-Tenant`).
2. **A subscription to QuantumLeap**, created in the same tenant, so the entities reach CrateDB:

   ```json
   {
     "id": "urn:ngsi-ld:Subscription:<Type>",
     "type": "Subscription",
     "entities": [{"type": "<Type>"}],
     "notification": {
       "endpoint": {
         "uri": "http://127.0.0.1:8668/v2/notify",
         "accept": "application/json",
         "receiverInfo": [{"key": "fiware-service", "value": "<tenant>"}]
       }
     },
     "@context": ["https://uri.etsi.org/ngsi-ld/v1/ngsi-ld-core-context.jsonld"]
   }
   ```

   `POST /ngsi-ld/v1/subscriptions` answers 201 the first time and 409 afterwards (the subscription
   is stored in MongoDB).
3. **Its dashboards in Grafana**, in a folder of its own (`POST /api/folders`, then
   `POST /api/dashboards/db` with `overwrite: true`). Panel queries name the table with its schema
   (`FROM mt<tenant>.et<type>`) and use the data source uid `cratedb`.

ARISE Ergo's script is `fiware/register.py` in the `arise_ergo` repository: copy it as a starting
point.

**Paused subscriptions.** Orion-LD pauses a subscription after three failed notifications (for
example while QuantumLeap is down) and never resumes it on its own. When QuantumLeap starts,
`quantumleap/inject.sh` resumes every paused subscription that points to it, in the default tenant
and in every tenant Orion-LD knows (`GET /ngsi-ld/ex/v1/tenants`). A project's script can also
resume its own (`PATCH /ngsi-ld/v1/subscriptions/<id>` with `{"isActive": true}`).

`subscriptions/` is mounted into QuantumLeap: `*.json` files put there are created at start-up as
well (the tenant comes from `receiverInfo` `fiware-service`). It is meant for quick tests; projects
should register their own subscriptions.

## Checking

```bash
curl -s localhost:1026/ngsi-ld/ex/v1/tenants
curl -s -H 'NGSILD-Tenant: arise_ergo' 'localhost:1026/ngsi-ld/v1/subscriptions'
curl -s -H 'NGSILD-Tenant: arise_ergo' 'localhost:1026/ngsi-ld/v1/entities?type=ErgoData'
curl -s -XPOST localhost:4200/_sql -d '{"stmt":"select count(*) from mtarise_ergo.etergodata"}'
docker logs fiware_quantumleap 2>&1 | grep inject.sh
```

`examples/grafana-alerting/` holds Grafana alerting examples (a rule and a Telegram contact point)
from ARISE v1. They are not provisioned.

## Origin

Taken from the FIWARE block of `arise_ergo_dckr` v1.0.0 (`docker-compose.yml`, `build/quantumleap`,
`conf/grafana`). Changes: generic container and volume names, a CrateDB volume, MongoDB mounted on
`/data/db` (v1 mounted `/data`, so its data went to an anonymous volume), `inject.sh` no longer
tied to one subscription file, project dashboards no longer provisioned from files.
