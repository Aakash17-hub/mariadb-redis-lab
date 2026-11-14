# Failover runbook (manual, GTID-based)

Tested in this lab on MariaDB 11.8.6 + ProxySQL 3.0.12. Hostgroup 10 = writer, 20 = readers.

## 0. Before anything breaks: know your GTIDs

```bash
sudo mariadb -N -e "SELECT @@hostname, @@gtid_binlog_pos, @@gtid_slave_pos"
```
In the drill all three nodes were at `0-1-13`, so either replica was safe to promote.

## 1. Primary is down

What you see:
- Reads keep working (ProxySQL sends SELECTs to the replicas).
- Writes fail after ProxySQL's connect timeout:
  `Max connect timeout reached while reaching hostgroup 10 after 10000ms`

## 2. Pick the new primary

Promote the replica with the **highest** `@@gtid_slave_pos`. If they are equal (normal with no lag), pick either.

## 3. Promote it

On the chosen replica (here db-replica-1, `10.20.8.161`):
```bash
sudo mariadb -e "STOP REPLICA; RESET REPLICA ALL; SET GLOBAL read_only = OFF;"
# persist it, otherwise a restart brings it back read_only
sudo sed -i 's/^read_only.*/read_only               = OFF/' /etc/mysql/mariadb.conf.d/60-replication.cnf
```
ProxySQL sees `read_only=0` and moves this server into hostgroup 10 by itself (`mysql_replication_hostgroups`).
No app change is needed: the app always talks to ProxySQL on `127.0.0.1:6033`.

## 4. Repoint the other replica(s)

```bash
sudo mariadb <<'EOF'
STOP REPLICA;
CHANGE MASTER TO
  MASTER_HOST='10.20.8.161',
  MASTER_USER='repl',
  MASTER_PASSWORD='CHANGE_ME_REPL',
  MASTER_USE_GTID=slave_pos;
START REPLICA;
EOF
```
This works because every node runs `log_bin` + `log_slave_updates`, so the new primary's binlog already holds the GTIDs the other replica needs.

## 5. Bring the old primary back as a replica (avoid split-brain)

**Do not start it as-is.** Its config has no `read_only`, so ProxySQL would see two writers.

1. Put the replica config in place first (`config/mariadb/60-replication.replica.cnf`, keep its own `server_id`), then start MariaDB. Check `@@read_only = 1`.
2. Its `gtid_slave_pos` is empty (it was never a replica). Set it to what it already has, then attach:
```bash
sudo mariadb <<'EOF'
SET GLOBAL gtid_slave_pos = @@gtid_binlog_pos;
CHANGE MASTER TO
  MASTER_HOST='10.20.8.161',
  MASTER_USER='repl',
  MASTER_PASSWORD='CHANGE_ME_REPL',
  MASTER_USE_GTID=slave_pos;
START REPLICA;
EOF
```
Without the `SET GLOBAL gtid_slave_pos`, it would ask the new primary for everything from the start and hit duplicate-key errors.
In the drill it fetched only the one missing transaction (`Gtid_IO_Pos: 0-2-14`).

## 6. Persist the new topology in ProxySQL

```sql
SAVE MYSQL SERVERS FROM RUNTIME; SAVE MYSQL SERVERS TO DISK;
```

## Rebuild a replica from backup

```bash
# on the replica to rebuild, using a backup taken with scripts/backup.sh (--slave-info)
sudo mariadb -e "STOP REPLICA"
sudo systemctl stop mariadb
sudo mv /var/lib/mariadb /var/lib/mariadb.old          # Ubuntu 26.04 datadir
sudo mariadb-backup --copy-back --target-dir=/var/backups/mariadb/full-<timestamp>
sudo chown -R mysql:mysql /var/lib/mariadb
sudo systemctl start mariadb
# GTID from <backup>/mariadb_backup_slave_info, then CHANGE MASTER ... MASTER_USE_GTID=slave_pos; START REPLICA;
```
