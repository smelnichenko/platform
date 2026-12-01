# LvmThinSnapshotOld

**Severity:** warning · **For:** 10m

## What fired

A snapshot of ten's volumes (`lvm_thin_snapshot_age_seconds`, labels `lv` and `origin`) has existed for over 24 hours.
Each one is removed within a day (ops volumes-snapshot.yml).

## Impact

None yet. Every block written to the volumes while it exists costs pool space (LvmThinPoolAlmostFull fires at 70 %).
And a merge back to it would discard more than a day of writes.

## First steps

```bash
ssh ten 'sudo lvs -o lv_name,origin,lv_time,data_percent data'
```

## Mitigation

- Its unit verified: remove it - `task deploy:volumes:snapshot -- -e action=remove -e name=<lv>`.
- Its unit failed: merge back in the order ops volumes-snapshot.yml's header gives - the unit reverted in git; the pull
  requests naming each CNPG cluster's new serverName opened and green (Woodpecker's own database is fenced from the
  merge until finish); `action=merge`; those pull requests merged; `action=finish`. Read what was written since the
  snapshot first: the merge discards it.
