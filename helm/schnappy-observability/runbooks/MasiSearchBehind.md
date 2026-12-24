# MasiSearchBehind

**Severity:** warning · **For:** 10m

## What fired

`max by (job, namespace) (masi_search_outbox_oldest_seconds) > 1800`: the oldest change waiting to reach masi's search
indexes has waited over 30 minutes. Every change to a job, a company or a person leaves its id in `search_outbox`
(Postgres); one masi pod at a time writes those documents to OpenSearch every few seconds and deletes the entries it wrote.
Each pod measures the oldest entry's age every minute (0 when none waits); they read one table, so the largest is taken.
The alert exists only where the search is on (`masiService.search.enabled`): without it nothing works the outbox off.

## Impact

A list asked by address or by distance answers from older data: a new job is not found by its address, a closed one still
is. Nothing is lost: the entries wait, and are written when the indexes take writes again. A list asked without an
address reads Postgres and is right.

## First steps

`<ns>` is the environment's namespace (`schnappy-production`); the database is `masi` on the CNPG primary. OpenSearch is
asked from its own pod: masi's image has no HTTP tool, and the mesh lets nobody else in.

```bash
kubectl -n <ns> logs -l app.kubernetes.io/component=masi -c masi --prefix --tail=-1 --since=2h | grep -E 'search index|search outbox'
kubectl -n <ns> exec <ns>-postgres-1 -c postgres -- psql -d masi -c "select entity_type, count(*), min(changed_at) from search_outbox group by 1"
kubectl -n <ns> get pods -l app.kubernetes.io/component=opensearch
kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s 'localhost:9200/_cat/allocation?v&h=node,shards,disk.percent,disk.used,disk.avail'
```

## Common causes

| Symptom | Cause |
|---|---|
| Log: `the search indexes wait: the search index does not answer` | OpenSearch is down or masi cannot reach it: [MasiSearchNotReady](MasiSearchNotReady.md) fires too, go on there |
| Log: `the search indexes wait: the search index took no write to ...`, with `disk usage exceeded flood-stage watermark` | the disk under OpenSearch's data is 95% full (`disk.percent` above; production's volume is a directory of the node's own disk): every index is read-only |
| Log: `the search indexes were not brought up to date: the search index refused PUT ...`, with `cluster create-index blocked` | the same disk is 90% full: OpenSearch makes no new index, so an index that must be built again is not, and the outbox waits behind its build; the indexes there still answer |
| Log: `the search indexes were not brought up to date: the search index refused ...`, with `RBAC: access denied` | the mesh refuses masi: the AuthorizationPolicy `<ns>-opensearch` (schnappy-mesh) no longer names masi's service account |
| Log: `search index <name>: document <id> refused: ...`, the same ids at every round; the outbox holds a few old rows | rows the index cannot take - the log says which and why. Every other change still goes through |
| A large count in the outbox, falling | a backlog being worked off (the search just switched on, a register's run over every company): wait |

## Fix

- OpenSearch down or out of reach: as [MasiSearchNotReady](MasiSearchNotReady.md).
- The disk: free space on it. Under 90% OpenSearch lifts both blocks by itself within minutes, and masi goes on.
- A refused row: mend the row. Its entry is still in the outbox, so the next round writes it. To have any row written
  again by hand: `insert into search_outbox (entity_type, entity_id) values ('JOB', <id>)` (`JOB`, `COMPANY` or `PERSON`).
- The mesh: fix the policy in the chart, not by hand.

## Verification

`masi_search_outbox_oldest_seconds` back at 0, or at seconds, on every pod; the outbox's count near none.
