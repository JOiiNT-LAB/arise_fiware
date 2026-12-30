# arise_fiware

The FIWARE stack shared by the ARISE projects: one Orion-LD, one QuantumLeap, one CrateDB and one
Grafana for all of them. Nothing in this repository belongs to a project: each project keeps its own
DDS topics, subscriptions and dashboards and registers them in the running stack
(see [Adding a project](#adding-a-project)).

| Service | Image | Port (127.0.0.1 only) | Container |
|---|---|---|---|
| MongoDB | `mongo:4.4` | 27017 | `fiware_mongodb` |
| Orion-LD | `fiware/orion-ld:1.14.0` + `orion/` | 1026 | `fiware_orion` |
| CrateDB | `crate:5.6.5` | 4200 (HTTP), 5432 (PostgreSQL) | `fiware_crate` |
| QuantumLeap | `fiware/quantum-leap:1.0.0` + `quantumleap/` | 8668 | `fiware_quantumleap` |
| Grafana | `grafana/grafana:13.3.2` | 3000 | `fiware_grafana` |

Data lives in the volumes `arise_fiware_mongodb`, `arise_fiware_crate`, `arise_fiware_grafana` and
`arise_fiware_dds_topics` (the DDS topics of the projects), so it survives `docker compose down`.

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
the projects' scripts):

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

A complete example is `fiware/register.py` of ARISE Ergo (`arise_ergo` repository).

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
CrateDB then truncates every later value (63.43 → 63) without an error. A project with decimals asks
for its table first, before the subscription:

```bash
docker exec -i fiware_quantumleap typed-table < table.json
```

```json
{
  "tenant": "<tenant>",
  "type": "<Type>",
  "attributes": {
    "<attribute>": "DOUBLE PRECISION",
    "<object attribute>": {"<field>": "DOUBLE PRECISION", "<field>": "TEXT"}
  }
}
```

Types: `DOUBLE PRECISION`, `INTEGER`, `BIGINT`, `TEXT`, `BOOLEAN`, or an object of them, at any depth. The table
is `mt<tenant>.et<type>`, in lower case. It can run at every start: an existing table keeps its data
and gets the fields it lacks; columns already created as integers are only reported. Attributes not
listed are still added by QuantumLeap. How QuantumLeap notes its columns is internal to version 1.0.0:
`quantumleap/test.sh` tells if another version still works.

## DDS (Orion-LD's DDS Enabler)

Orion-LD runs with `-wip dds`: its DDS Enabler listens on the **FIWARE domain 50**
([dds/config-dds.json](dds/config-dds.json)) and maps each registered topic to one attribute of one
entity (the whole message as the attribute's value). To add a project:

1. register its topics, from the project's own file, at every start:

   ```bash
   docker exec -i fiware_orion dds-topics <project> < topics.json   # prints changed or unchanged
   docker restart fiware_orion                                      # only if changed
   ```

   ```json
   {
     "rt/<project>/<topic>": {
       "entityType": "<Type>",
       "entityId": "urn:ngsi-ld:<Type>:<project>_<name>",
       "attribute": "<attribute>"
     }
   }
   ```

   `rt/` is ROS 2's prefix for a topic. The file replaces what the project had registered; `{}` removes
   it. A malformed file, or a topic of another project, is refused. Orion-LD reads the topics at start
   only: the restart costs every project about a second of data. Put the project in the entity ids:
   everybody shares the default tenant here;
2. publish those topics **directly on domain 50**, e.g. from a second ROS context in the node
   with Vulcanexus' environment (`/opt/vulcanexus/jazzy/setup.bash`); the rest of the project stays on its own domain;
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
docker exec fiware_orion sh -c 'tail -n +1 /dds-topics/*.json'       # DDS topics, per project
# default tenant; another one: -H 'NGSILD-Tenant: <tenant>'
curl -s 'localhost:1026/ngsi-ld/v1/subscriptions'
curl -s 'localhost:1026/ngsi-ld/v1/entities/<entity id>'
curl -s localhost:4200/_sql -H 'Content-Type: application/json' \
  -d '{"stmt":"select count(*) from mt<tenant>.et<type>"}'
docker logs fiware_quantumleap 2>&1 | grep inject.sh

# After changing orion/ or quantumleap/, or their versions (in throwaway containers):
orion/test.sh
quantumleap/test.sh
```

`examples/grafana-alerting/` holds Grafana alerting examples (a rule and a Telegram contact point)
from ARISE v1. They are not provisioned.

## Origin

Taken from the FIWARE block of `arise_ergo_dckr` v1.0.0 (`docker-compose.yml`, `build/quantumleap`,
`conf/grafana`). Changes: generic container and volume names, a CrateDB volume, MongoDB mounted on
`/data/db` (v1 mounted `/data`, so its data went to an anonymous volume), `inject.sh` no longer
tied to one subscription file, project dashboards no longer provisioned from files.
