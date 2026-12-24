# MasiSearchBehind

**Severity:** warning · **For:** 10m

## What fired

`max by (job, namespace) (masi_search_outbox_oldest_seconds) > 1800`: the oldest entry of masi's search outbox has waited
over 30 minutes. Every change to a job, a company or a person leaves its id in `search_outbox` (Postgres); one masi pod at
a time writes those documents to OpenSearch every few seconds and deletes the entries it wrote. An entry whose document the
index refused stays, marked (`refused_at`): it is not sent again as it is, and it counts into the age (from its index's
last build, when that was built since). Each pod measures the oldest entry's age every minute; 0 is none waiting, or a pod
without the search address. The pods read one table, so the largest is taken.

The alert exists only where the search is on (`masiService.search.enabled`). A pod without the search address has no use
for the entries: it deletes them every 5 seconds, and its gauge reads 0.

## Impact

A list asked by address or by distance answers from older data: a new job is not found by its address, a closed one still
is; a refused row is found as it was before, or not at all. Nothing else is lost: the entries wait, and are written when
the indexes take writes again. A list asked without an address reads Postgres and is right.

## First steps

`<ns>` is the environment's namespace (`schnappy-production`); the database is `masi`, asked on the CNPG primary, found by
its label. OpenSearch is asked from its own pod: masi's image has no HTTP tool, and the mesh lets nobody else in.

```bash
kubectl -n <ns> logs -l app.kubernetes.io/component=masi -c masi --prefix --tail=-1 --since=2h | grep -E 'search index|search outbox'
pg=$(kubectl -n <ns> get pods -l cnpg.io/instanceRole=primary -o name)
kubectl -n <ns> exec "$pg" -c postgres -- psql -d masi -c "select entity_type, refused_at is not null as refused, count(*), min(changed_at) from search_outbox group by 1, 2 order by 1, 2"
kubectl -n <ns> exec "$pg" -c postgres -- psql -d masi -c "select id, entity_type, entity_id, changed_at, refused_at from search_outbox where refused_at is not null order by id limit 20"
kubectl -n <ns> get pods -l app.kubernetes.io/component=opensearch
kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s 'localhost:9200/_cat/allocation?v&h=node,shards,disk.percent,disk.used,disk.avail'
```

masi says each trouble once, not at every round: a refused document at its entry's `refused_at`, the others when they began.

## Common causes

| Symptom | Cause |
|---|---|
| Log (WARN): `the search indexes wait: the search index does not answer: …` | OpenSearch is down or masi cannot reach it: [MasiSearchNotReady](MasiSearchNotReady.md) fires too, go on there |
| Log (WARN): `the search indexes wait: the search index took no write to jobs-f1: …`, with `disk usage exceeded flood-stage watermark` | the disk under OpenSearch's data is 95% full (`disk.percent` above; production's volume is a directory of the node's own disk): every index is read-only |
| Log (ERROR): `the search indexes were not brought up to date, tried again at every round: the search index refused PUT …`, with `cluster create-index blocked` | the same disk is 90% full: OpenSearch makes no new index, so an index that must be built again is not, and the outbox waits behind its build; the indexes there still answer |
| Log (ERROR): `the search indexes were not brought up to date, tried again at every round: the search index refused …`, with `RBAC: access denied` | the mesh refuses masi: the AuthorizationPolicy `<ns>-opensearch` (schnappy-mesh) no longer names masi's service account |
| Log (ERROR): `search index jobs-f1: document 4711 refused: {"type":"…","reason":"…"}` (during a build the name is `jobs-<milliseconds>-build`); the outbox holds entries with `refused_at` set | rows the index cannot take - the log says which and why. They are not sent again as they are; every other change still goes through |
| A large count of entries not refused, falling | a backlog being worked off (a register's run over every company): wait |

## Fix

- OpenSearch down or out of reach: as [MasiSearchNotReady](MasiSearchNotReady.md).
- The disk: free space on it. Under 90% OpenSearch lifts both blocks by itself within minutes, and masi goes on.
- A refused row: mend the row. Its entry stays marked and is not sent again by itself; after the mending any one of these
  clears it:
  - a new entry of the same entity. A change of its title or name, status, remote countries, ties or address links leaves
    one (mending an `address` row by SQL leaves none); by hand, with `JOB`, `COMPANY` or `PERSON`:
    `insert into search_outbox (entity_type, entity_id) values ('JOB', <entity id>)`;
  - the mark taken off: `update search_outbox set refused_at = null where id = <entry id>`;
  - that index built again: delete it as [MasiSearchNotReady](MasiSearchNotReady.md) says, and masi builds it.

  The insert and the update are run on the primary:

  ```bash
  pg=$(kubectl -n <ns> get pods -l cnpg.io/instanceRole=primary -o name)
  kubectl -n <ns> exec "$pg" -c postgres -- psql -d masi -c "insert into search_outbox (entity_type, entity_id) values ('JOB', <entity id>)"
  kubectl -n <ns> exec "$pg" -c postgres -- psql -d masi -c "update search_outbox set refused_at = null where id = <entry id>"
  ```
- The mesh: fix the policy in the chart, not by hand.

## Verification

`masi_search_outbox_oldest_seconds` back at 0, or at seconds, on every pod; no entry with `refused_at` set is left.
