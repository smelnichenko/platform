# LvmThinPoolCriticallyFull

**Severity:** critical · **For:** 5m

## What fired

ten's thin pool (`data/pool`) has over 85 % of its data or metadata space in use. LVM extends the pool by itself at 80 %
(dmeventd, from the volume group's spare): with that working, 85 % means the spare is spent.

## Impact

At 100 % every volume's writes fail at once: every store on ten (Postgres, ScyllaDB, Kafka, ClickHouse and the rest)
stops writing, and a filesystem whose writes failed may need repair (lvmthin(7): the pool errors when full rather than
queueing). Full metadata can leave the pool's own metadata inconsistent.

## First steps

```bash
ssh ten 'sudo lvs -a -o lv_name,lv_size,pool_lv,origin,data_percent,metadata_percent,seg_monitor data; sudo vgs data'
```

## Mitigation

1. **The spare not spent** (`vgs` VFree well above about 5 GiB) - LVM's extension did not run: extend the pool now and
   decide nothing else yet. `sudo lvextend --use-policies data/pool` (for metadata:
   `sudo lvextend --poolmetadatasize +1G data/pool`). Then check the pool is monitored (`seg_monitor` monitored; if not,
   `sudo lvchange --monitor y data/pool`) - without it nothing extends it again.
2. **The spare spent, a snapshot listed** - remove the snapshot:
   `task deploy:volumes:snapshot -- -e action=remove -e name=pre-<unit>`. That frees everything its changes used. A unit
   not yet verified then has no merge back: verify it, or undo it by its store's own way back.
3. **The spare spent, no snapshot** - something besides `volumes` holds pool space (`lvs` above, column Pool): find out
   whose before removing anything.

## If the pool did fill

- **Data full** (Data% 100, writes failing): free space as above. Then, if the volume went read-only
  (`findmnt -no OPTIONS /opt/local-path-provisioner` shows `ro`), the filesystem needs a check: every container stopped
  as a merge stops them (ops tasks/node-containers-stop.yml), `umount /opt/local-path-provisioner`,
  `e2fsck -f /dev/mapper/data-volumes`, mount, start containerd and kubelet.
- **Metadata full** (Meta% 100): lvmthin(7)'s offline repair - every container stopped and the volume unmounted, the
  pool deactivated (`lvchange -an data/pool`, or a reboot), `lvconvert --repair data/pool`,
  `lvextend --poolmetadatasize +1G data/pool`, then the filesystem checked as above. Read lvmthin(7)'s "Metadata check
  and repair" first: the repair works on a copy, the pmspare LV.
