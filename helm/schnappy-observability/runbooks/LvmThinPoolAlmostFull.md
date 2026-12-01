# LvmThinPoolAlmostFull

**Severity:** warning · **For:** 10m

## What fired

ten's thin pool (`data/pool`, ops setup-volumes.yml) has over 70 % of its data or metadata space in use
(`lvm_thin_pool_data_percent` / `lvm_thin_pool_metadata_percent`, label `space`). Every PVC lives on one thin LV in
this pool.

## Impact

None yet. The volumes themselves never fill the pool: their LV's size is 60 % of it, and a thin LV maps no more than
its size. A snapshot's changes do fill it: each block written to any volume while a snapshot exists costs new pool
space. LVM extends the pool by itself at 80 % from the volume group's spare. At 100 % every volume's writes fail, and a
filesystem whose writes failed may need repair (lvmthin(7)) - the pool must never get there.

## First steps

```bash
ssh ten 'sudo lvs -a -o lv_name,lv_size,pool_lv,origin,data_percent,metadata_percent,lv_time data'
```

## Common causes

| Symptom | Cause |
|---|---|
| a snapshot listed (`origin volumes`) | a unit's snapshot kept: its changes are what fill the pool |
| another LV in `data/pool` besides `volumes` and the snapshot | made by hand - nothing of setup-volumes.yml's; find out whose before anything else |
| metadata high, data low | many small writes under a snapshot - same remedy: remove the snapshot |

The volumes outgrowing their LV shows as NodeFilesystem* on `/opt/local-path-provisioner`, never here.

## Mitigation

A snapshot whose unit is verified: remove it - `task deploy:volumes:snapshot -- -e action=remove -e name=pre-<unit>`.
It frees everything its changes used. A unit still being verified: finish verifying it first, then remove or merge
back. Never delete an LV by hand.
