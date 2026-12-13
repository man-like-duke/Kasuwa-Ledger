# Kasuwa Ledger runbook

Operational procedures for the single-instance deployment. This is the section map; the
detailed content is filled in as each platform layer lands.

## Backups and restore

### Scope and retention
TODO: what is dumped, where it lives, how long it is kept.

### Schedule
TODO: systemd timer, 02:00 UTC, `Persistent=true`, `RandomizedDelaySec=300`.

### Run a backup manually
TODO: `systemctl start kasuwa-backup.service`, `journalctl -u`, success metric.

### Restore
TODO: stop the API, restore the latest dump, start the API, verify.

### Restore verification
TODO: `restore-test.sh`, PASS/FAIL table, expected row counts.

### Alerts
TODO: `BackupStale` meaning and first response.

### Troubleshooting
TODO: S3 permissions/SSE, textfile directory permissions, disk space, Docker socket.

### Local verification without AWS
See `docs/backup-restore.md` for the tested procedure.

## Deployment
TODO

## Incident response
TODO
