# MasiSearchNotReady

**Severity:** warning · **For:** 30m

## What fired

`min by (job, namespace, index) (masi_search_index_ready) == 0` for one of masi's four search indexes (`jobs`,
`companies`, `people`, `gazetteer`): for 30 minutes at least one masi pod could not ask the index. Every pod looks every
few seconds: 1 the index can be asked; 0 it is missing, of another form than this pod's, or OpenSearch did not answer this
pod. A pod that has not looked yet (its first half minute) or has no search address reads NaN and is passed over. The
smallest across the pods is taken: one pod cut off from OpenSearch is enough. The alert exists only where the search is on
(`masiService.search.enabled`).

Short zeros are inside the 30 minutes: an index being built for the first time, or again after it was deleted (about a
minute), and, in a deploy that raises the indexes' form, the old pods until they are gone.

## Impact

A list asked by address or by distance, and the address suggestions, answer 503 ("the search by address is not available
now") on every pod that reads 0: all of them when OpenSearch is down, one pod's share of the requests when that pod is cut
off. Lists asked without an address answer as always. While no pod can write, changes wait in the outbox, and
[MasiSearchBehind](MasiSearchBehind.md) follows.

## First steps

`<ns>` is the environment's namespace (`schnappy-production`). OpenSearch is one pod, `<ns>-opensearch-0`, and is asked
from inside it: masi's image has no HTTP tool, and the mesh lets nobody else in. Each masi pod's own gauges are read
through its sidecar.

```bash
kubectl -n <ns> get pods -l app.kubernetes.io/component=opensearch
kubectl -n <ns> describe pod <ns>-opensearch-0 | tail -20
kubectl -n <ns> logs <ns>-opensearch-0 -c opensearch --tail=50
for p in $(kubectl -n <ns> get pods -l app.kubernetes.io/component=masi -o name); do echo "$p"; kubectl -n <ns> exec "$p" -c istio-proxy -- curl -s localhost:8080/api/masi/actuator/prometheus | grep '^masi_search_index_ready'; done
kubectl -n <ns> logs -l app.kubernetes.io/component=masi -c masi --prefix --tail=-1 --since=1h | grep 'search index'
kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s 'localhost:9200/_cat/aliases?v'
kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s 'localhost:9200/_cat/indices/jobs-*,companies-*,people-*,gazetteer-*?v&h=index,health,status,docs.count,store.size'
```

An index that stands is behind two names: its own (`jobs`) and its form's (`jobs-f1`); one being built is behind
`jobs-<milliseconds>-build`. masi says each trouble once, when it began, not at every round.

## Common causes

| Symptom | Cause |
|---|---|
| All four indexes on every pod, OpenSearch's pod not Running or not Ready, restarting or OOMKilled | OpenSearch itself: its memory (`opensearch.heap` 2g under a 4Gi limit, schnappy-data), its volume |
| All four on one pod or on all, OpenSearch's pod Ready; that pod's log (WARN): `the search indexes wait: the search index does not answer: …` | that pod cannot reach OpenSearch: masi's egress rule to 9200 (`<ns>-masi-service`, this chart), OpenSearch's own policy (`<ns>-opensearch`, schnappy-data), the pod's sidecar |
| All four on the pods of an older image, pods Ready; log (INFO, once a pod): `the search indexes are a newer masi's: left alone, and a search by address is not answered by this pod` | the image was rolled back over a raise of the indexes' form: the indexes that stand are the newer image's, and an older pod neither asks nor rebuilds them |
| One index, its name missing from `_cat/aliases`; log (ERROR): `the search indexes were not brought up to date, tried again at every round: …` | its build fails at every round: the log says why (with `cluster create-index blocked`: the disk is 90% full, see [MasiSearchBehind](MasiSearchBehind.md)) |
| All four, lists by address still answer; log (WARN): `the search indexes wait: the search index took no write to jobs-f1: …`, with `disk usage exceeded flood-stage watermark` | the disk is 95% full and every index read-only: a write not taken reads as not ready. See [MasiSearchBehind](MasiSearchBehind.md) |

## Fix

- OpenSearch not running: get its pod up (`kubectl -n <ns> rollout restart statefulset/<ns>-opensearch` for one that is
  wedged). Its volume holds nothing that is not built from Postgres again: masi builds a missing index by itself at its
  next round, in about a minute.
- One pod cut off: a policy is fixed in the chart, not by hand; a pod whose sidecar is wedged is restarted.
- A rollback over a raise of the form: delete the newer indexes, and the older pods build their own at their next round.
  `kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s -XDELETE 'localhost:9200/jobs-*,companies-*,people-*,gazetteer-*'`
- An index that is there and answers wrongly: delete it, and masi builds it again at its next round - until then a list
  asked by address answers 503.
  `kubectl -n <ns> exec <ns>-opensearch-0 -c opensearch -- curl -s -XDELETE 'localhost:9200/jobs-*'` (or `companies-*`,
  `people-*`, `gazetteer-*`).

## Verification

`masi_search_index_ready` is 1 for all four indexes on every pod; masi's log says `search index <name> built: <n>
documents in <s> s` for each one it built; a list asked by address answers.
