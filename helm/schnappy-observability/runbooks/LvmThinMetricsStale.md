# LvmThinMetricsStale

**Severity:** warning · **For:** 10m

## What fired

`lvm_thin.prom` in node_exporter's textfile directory on ten was last written over 10 minutes ago
(`node_textfile_mtime_seconds`). `lvm-thin-metrics.timer` writes it every 60 s.

## Impact

The thin pool alerts read the file's last numbers: a pool filling since then would never fire
LvmThinPoolAlmostFull or LvmThinPoolCriticallyFull.

## First steps

```bash
ssh ten 'systemctl status lvm-thin-metrics.timer lvm-thin-metrics.service; journalctl -u lvm-thin-metrics.service -n 20'
ssh ten 'sudo lvs -o lv_name,data_percent,metadata_percent data'   # the pool, read by hand meanwhile
```

## Common causes

| Symptom | Cause |
|---|---|
| the timer inactive | stopped or disabled - start it again: ops setup-volumes.yml sets it up |
| the service failing | `lvs` or the script failed - its journal says why |
