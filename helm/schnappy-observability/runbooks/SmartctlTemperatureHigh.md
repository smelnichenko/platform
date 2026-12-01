# SmartctlTemperatureHigh

**Severity:** warning · **For:** 15m

## What fired

An NVMe drive on ten has read over 70 °C for 15 minutes (`smartctl_device_temperature{temperature_type="current"}`).
ten's Samsung 980 PROs warn at 82 °C and are critical at 85 °C; at 82 °C SmartctlNvmeCriticalWarning pages and the
drive throttles.

## First steps

```bash
ssh ten 'for d in /dev/nvme0 /dev/nvme1; do sudo smartctl -a $d | grep -E "Model|Temperature|Comp. Temp"; done'
ssh ten 'sensors 2>/dev/null; uptime'
```

## Common causes

| Symptom | Cause |
|---|---|
| both drives hot, the case warm | airflow: a fan stopped or the room is hot |
| one drive hot under load | a long write burst (a backup, a migration, a compaction) - it cools when it ends |

## Mitigation

Fix the cooling. Sustained heat shortens the drive's life, and over 82 °C it throttles.
