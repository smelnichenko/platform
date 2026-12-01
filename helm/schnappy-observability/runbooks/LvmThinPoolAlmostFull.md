# LvmThinPoolAlmostFull

**Severity:** warning · **For:** 10m

## What fired

ten's thin pool (`data/pool`, ops setup-volumes.yml) has over 70 % of its data or metadata space in use
(`lvm_thin_pool_data_percent` / `lvm_thin_pool_metadata_percent`, label `space`). Every PVC lives on one thin LV in
this pool.

## Impact

None yet. The volumes themselves never fill the pool (the LV is 60 % of it), but a snapshot's changes do: each block
written to any volume while a snapshot exists costs new pool space. LVM extends the pool by itself at 80 % from the
volume group's spare 10 %. At 100 % every volume's writes fail (errors when full: nothing already written is damaged).

## First steps

```bash
ssh ten 'sudo lvs -a -o lv_name,lv_size,data_percent,metadata_percent,origin,lv_time data'
```

## Common causes

| Symptom | Cause |
|---|---|
| a snapshot listed (`origin volumes`) | a unit's snapshot kept: its changes are what fills the pool |
| no snapshot, data high | the volumes outgrew their share - the LV and pool need resizing (plan 132) |
| metadata high, data low | many small writes under a snapshot - same remedy: remove the snapshot |

## Mitigation

A snapshot whose unit is verified: remove it - `task deploy:volumes:snapshot -- -e action=remove -e name=pre-<unit>`.
It frees everything its changes used. A unit still being verified: finish verifying it first, then remove or merge
back. Never delete an LV by hand.
