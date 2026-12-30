# arise_fiware

The FIWARE stack shared by the ARISE projects (ARISE v2, ARISE Ergo v2): one Orion-LD, one
QuantumLeap, one CrateDB and one Grafana for all of them. Nothing in this repository belongs to a
project: each project keeps its own subscriptions and dashboards and sends them to the stack over
HTTP (see [Adding a project](#adding-a-project)).

| Service | Image | Port (127.0.0.1 only) | Container |
|---|---|---|---|
| MongoDB | `mongo:4.4` | 27017 | `fiware_mongodb` |
| Orion-LD | `fiware/orion-ld:1.14.0` | 1026 | `fiware_orion` |
| CrateDB | `crate:5.6.5` | 4200 (HTTP), 5432 (PostgreSQL) | `fiware_crate` |
| QuantumLeap | `fiware/quantum-leap:1.0.0` + `quantumleap/` | 8668 | `fiware_quantumleap` |
| Grafana | `grafana/grafana:13.3.2` | 3000 | `fiware_grafana` |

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

The logs are limited to 3 files of 10 MB per service, at level WARN: QuantumLeap's INFO would
write the data itself to the log.

Grafana: <http://localhost:3000>, `admin` / `admin` the first time. The data source `CrateDB`
(uid `cratedb`) is provisioned; the Infinity plugin is installed at start-up (needs the network).

## Access

The services have no password (Grafana's is the default one) and hold data about people, so they
listen on `127.0.0.1`: only programs on the same PC reach them. To see Grafana from another PC,
open a tunnel there, then <http://localhost:3000>:

```bash
ssh -L 3000:127.0.0.1:3000 <user>@<this PC>
```

This does not separate the users of the PC itself. To change Grafana's password (then give it to
the projects' scripts; ARISE Ergo's `register.py` reads `GRAFANA_AUTH=admin:<password>`):

```bash
docker exec -it fiware_grafana grafana cli admin reset-admin-password <password>
```

DDS is not covered: the DDS Enabler and the nodes that publish on domain 50 use the network
(DDS discovery is multicast), without encryption.

## Tenants

A project that writes to Orion-LD over HTTP does it in its own NGSI-LD tenant: the `NGSILD-Tenant: <tenant>` header on every
request to Orion-LD. QuantumLeap stores the entities of tenant `<tenant>` in the CrateDB schema
`mt<tenant>` (entity type `ErgoData` → table `mt<tenant>.etergodata`); the default tenant goes to
the schema `doc`. A tenant only sees its own entities and subscriptions.

A project that comes in over [DDS](#dds-orion-lds-dds-enabler) has its entities in the default
tenant, and only its CrateDB schema is its own.

| Project | Way in | Orion-LD tenant | CrateDB schema |
|---|---|---|---|
| ARISE Ergo v2 | DDS | default | `mtarise_ergo` |

## Adding a project

A project needs three things, from a script of its own run at every start (it must
be idempotent):

1. **Its entities in Orion-LD**: over [DDS](#dds-orion-lds-dds-enabler), or over HTTP in its
   tenant (`POST /ngsi-ld/v1/entityOperations/upsert`, header
   `NGSILD-Tenant`).
2. **A subscription to QuantumLeap**, created in the same tenant as the entities, so the entities reach CrateDB:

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

**Decimal columns.** QuantumLeap creates a table at the first notification and types each column
from that first value; Orion-LD writes `0.0` as `0`, so a float attribute can become `BIGINT` and
CrateDB then truncates every later value (63.43 → 63) without an error. Create the table first,
with its row in QuantumLeap's `doc.md_ets_metadata` (column → `[attribute, NGSI type]`), as ARISE
Ergo's `fiware/crate_tables.py` does; QuantumLeap still adds the columns it has not seen. That
table is internal to QuantumLeap: check this before moving from version 1.0.0.

## DDS (Orion-LD's DDS Enabler)

Orion-LD runs with `-wip dds` and [dds/config-dds.json](dds/config-dds.json): its DDS Enabler
listens on the **FIWARE domain 50** and maps each topic listed under `ngsild.topics` to one
attribute of one entity (the whole message as the attribute's value). To add a project:

1. add its topics to `ngsild.topics` (entity ids prefixed with the project, e.g.
   `urn:ngsi-ld:ErgoRecord:arise_ergo_operator`: every project shares the default tenant here),
   then `docker compose up -d orion`;
2. publish those topics **directly on domain 50**, e.g. from a second ROS context in the node
   (ARISE Ergo's `record_publisher`), with Vulcanexus' environment
   (`/opt/vulcanexus/jazzy/setup.bash`); the rest of the project stays on its own domain;
3. subscribe QuantumLeap **in the default tenant** (the DDS Enabler has no tenant), with
   `fiware-service: <tenant>` in `receiverInfo`: the rows still go to `mt<tenant>`.

Publish at a steady rate (one message per sample): the Enabler drops the first samples of a topic
while it resolves the type, so a topic that only fires on events may never arrive.

Not through a DDS Router: the router forwards the samples but not the type information, and the
Enabler leaves the attribute `"uninitialized"` (tried with DDS Router 3.5.1, 2026-12-19). Orion-LD
can also load types from `dds.ngsild.typesDirectory` (`<type>.bin`), but the format of those files
is not documented.

## Checking

```bash
curl -s localhost:1026/ngsi-ld/ex/v1/tenants
# ARISE Ergo (default tenant; another one: -H 'NGSILD-Tenant: <tenant>')
curl -s 'localhost:1026/ngsi-ld/v1/subscriptions'
curl -s 'localhost:1026/ngsi-ld/v1/entities/urn:ngsi-ld:ErgoRecord:arise_ergo_operator'
curl -s localhost:4200/_sql -H 'Content-Type: application/json' \
  -d '{"stmt":"select count(*) from mtarise_ergo.etergorecord"}'
docker logs fiware_quantumleap 2>&1 | grep inject.sh
```

`examples/grafana-alerting/` holds Grafana alerting examples (a rule and a Telegram contact point)
from ARISE v1. They are not provisioned.

## Origin

Taken from the FIWARE block of `arise_ergo_dckr` v1.0.0 (`docker-compose.yml`, `build/quantumleap`,
`conf/grafana`). Changes: generic container and volume names, a CrateDB volume, MongoDB mounted on
`/data/db` (v1 mounted `/data`, so its data went to an anonymous volume), `inject.sh` no longer
tied to one subscription file, project dashboards no longer provisioned from files.
