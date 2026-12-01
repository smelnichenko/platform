# LvmThinMetricsMissing

**Severity:** warning · **For:** 10m

## What fired

The volumes LV is mounted at `/opt/local-path-provisioner` on ten (node_exporter sees the filesystem), but there is no
`lvm_thin_pool_data_percent` series at all.

## Impact

Every thin pool alert is silent: a pool filling now would page nobody.

## First steps

```bash
ssh ten 'ls -l /var/lib/node_exporter/textfile/lvm_thin.prom; sudo cat /var/lib/node_exporter/textfile/lvm_thin.prom'
ssh ten 'systemctl status lvm-thin-metrics.timer; sudo journalctl -u lvm-thin-metrics.service -n 20'
ssh ten 'sudo lvs -o lv_name,data_percent,metadata_percent data'
```

## Common causes

| Symptom | Cause |
|---|---|
| no file | never written (the timer not set up, or the textfile directory missing) - ops setup-volumes.yml sets both up |
| the file there, no pool line | the pool unreadable: `lvs` shows no Data% (inactive?) - the script leaves a blank reading out |
| the file there, unparsable | node_exporter drops the whole file: `node_textfile_scrape_error` is 1 - its journal names the line |
