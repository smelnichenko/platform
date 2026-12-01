# LvmThinPoolCriticallyFull

**Severity:** critical · **For:** 5m

## What fired

ten's thin pool (`data/pool`) has over 85 % of its data or metadata space in use - past LVM's own extension at 80 %,
so the volume group's spare space is used up.

## Impact

At 100 % every volume's writes fail at once: every store on ten (Postgres, ScyllaDB, Kafka, ClickHouse and the rest)
stops writing. Nothing already written is damaged (the pool errors when full instead of queueing writes).

## First steps

```bash
ssh ten 'sudo lvs -a -o lv_name,lv_size,data_percent,metadata_percent,origin,lv_time data; sudo vgs data'
```

## Mitigation

Remove the snapshot now, whatever its unit's state:
`task deploy:volumes:snapshot -- -e action=remove -e name=pre-<unit>`. That frees everything its changes used. A unit
not yet verified then has no merge back: verify it, or undo it by its store's own way back.

With no snapshot listed, the volumes themselves outgrew the pool: plan 132's sizing needs a decision before anything
is resized.

If the pool did fill (writes failing): remove the snapshot, then restart the pods whose writes failed.
