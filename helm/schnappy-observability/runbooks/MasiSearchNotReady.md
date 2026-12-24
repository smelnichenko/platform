# MasiSearchNotReady

**Severity:** warning · **For:** 30m

## What fired

`max by (job, namespace, index) (masi_search_index_ready) == 0` for one of masi's four search indexes (`jobs`,
`companies`, `people`, `gazetteer`): for 30 minutes no masi pod has found the index behind its name, or OpenSearch has not
answered. Every pod asks every few seconds: 1 the index is there, 0 it is not there or OpenSearch did not answer. A pod
that has not asked yet (its first half minute) or has no search address reads NaN and is passed over; the largest across
the pods is taken. The alert exists only where the search is on (`masiService.search.enabled`).

An index being built for the first time, or again after it was deleted, reads 0 for the minutes its build takes: inside
the 30.

## Impact

A list asked by address or by distance, and the address suggestions, answer 503 ("the search by address is not available
now"). Lists asked without an address answer as always. Changes wait in the outbox meanwhile, so
[MasiSearchBehind](MasiSearchBehind.md) follows.

## First steps

`<ns>` is the environment's namespace (`schnappy-production`). OpenSearch is one pod, `<ns>-opensearch-0`, and is asked
from inside it: masi's image has no HTTP tool, and the mesh lets nobody else in.

```bash
kubectl -n <ns> get pods -l app.kubernetes.io/component=opensearch
kubectl -n <ns> describe pod <ns>-opensearch-0 | tail -20
kubectl -n <ns> logs <ns>-opensearch-0 -c opensearch --tail=50
kubectl -n <ns> logs -l app.kubernetes.io/component=masi -c masi --prefix --tail=-1 --since=1h | grep 'search index'
kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s 'localhost:9200/_cat/aliases?v'
kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s 'localhost:9200/_cat/indices/jobs-*,companies-*,people-*,gazetteer-*?v&h=index,health,status,docs.count,store.size'
```

## Common causes

| Symptom | Cause |
|---|---|
| All four indexes at once, OpenSearch's pod not Running or not Ready, restarting or OOMKilled | OpenSearch itself: its memory (`opensearch.heap` 2g under a 4Gi limit, schnappy-data), its volume |
| All four at once, the pod Ready, masi's log `the search indexes wait: the search index does not answer` | masi cannot reach it: masi's egress rule to 9200 (`<ns>-masi-service`, this chart), OpenSearch's own policy (`<ns>-opensearch`, schnappy-data), a sidecar |
| One index, its name missing from `_cat/aliases`, masi's log `the search indexes were not brought up to date: ...` | its build fails at every round: the log says why (with `cluster create-index blocked`: the disk is 90% full, see [MasiSearchBehind](MasiSearchBehind.md)) |

## Fix

- OpenSearch not running: get its pod up (`kubectl -n <ns> rollout restart statefulset/<ns>-opensearch` for one that is
  wedged). Its volume holds nothing that is not built from Postgres again: masi builds a missing index by itself at its
  next round, in minutes.
- An index that is there and answers wrongly: delete it, and masi builds it again at its next round - until then a list
  asked by address answers 503.
  `kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s -XDELETE 'localhost:9200/jobs-*'` (or `companies-*`,
  `people-*`, `gazetteer-*`).
- A policy: fix it in the chart, not by hand.

## Verification

`masi_search_index_ready` is 1 for all four indexes on every pod; masi's log says `search index <name> built: <n>
documents in <s> s` for each one it built; a list asked by address answers.
