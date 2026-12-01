# LvmThinSnapshotOld

**Severity:** warning · **For:** 10m

## What fired

A snapshot of ten's volumes (`lvm_thin_snapshot_age_seconds`, labels `lv` and `origin`) has existed for over 24 hours.
Plan 132 removes each one within a day of its unit being verified.

## Impact

None yet. Every block written to the volumes while it exists costs pool space (LvmThinPoolAlmostFull fires at 70 %).
And a merge back to it would discard more than a day of writes.

## First steps

```bash
ssh ten 'sudo lvs -o lv_name,origin,lv_time,data_percent data'
```

## Mitigation

- Its unit verified: remove it - `task deploy:volumes:snapshot -- -e action=remove -e name=<lv>`.
- Its unit failed: merge back as plan 132's procedure says (revert in git, merge, the CNPG clusters' new serverNames,
  finish) - not before reading what was written since it was taken.
