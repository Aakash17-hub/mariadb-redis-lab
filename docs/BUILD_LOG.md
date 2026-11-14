# Build log

Built on 14 Nov 2026 in AWS ap-southeast-1 (Singapore), by hand in the console and over SSH.
Outputs below are copied from the real terminal sessions (passwords removed).

## Phase 1: network and servers

- VPC `db-lab` (10.20.0.0/16), one public subnet, internet gateway, **no NAT gateway**.
- `db-lab-app-sg`: SSH 22 and TCP 3000 from my IP only.
- `db-lab-db-sg`: SSH 22 and MySQL 3306 from `db-lab-app-sg`, MySQL 3306 from itself (replication).
- Ubuntu 26.04.1 LTS on all four instances; 1 GiB swap on the t3.micro DB nodes.
- SSH from Windows through app-node with `ProxyJump`.

| Node | Type | Private IP |
|---|---|---|
| app-node | t3.small | 10.20.5.184 |
| db-primary | t3.micro | 10.20.9.144 |
| db-replica-1 | t3.micro | 10.20.8.161 |
| db-replica-2 | t3.micro | 10.20.8.128 |

## Phase 2: MariaDB 11.8 GTID replication

```
              Slave_IO_Running: Yes
             Slave_SQL_Running: Yes
         Seconds_Behind_Master: 0
                    Using_Gtid: Slave_Pos
```
Read-only replica rejects writes from the app user:
```
ERROR 1290 (HY000) at line 1: The MariaDB server is running with the --read-only option so it cannot execute this statement
```

## Phase 3: ProxySQL 3.0.12 read/write split

```
| hostgroup_id | hostname    | status | comment      |
| 10           | 10.20.9.144 | ONLINE | db-primary   |
| 20           | 10.20.8.128 | ONLINE | db-replica-2 |
| 20           | 10.20.8.161 | ONLINE | db-replica-1 |
```
read_only monitor: primary `0`, replicas `1`, no errors. Six `SELECT @@hostname` through port 6033 all landed on db-replica-1/2, never on the primary.

## Phase 4: Redis cache-aside

```
{"source":"db","served_by":"db-replica-2",...,"ms":8}
{"source":"cache","served_by":"db-replica-2",...,"ms":1}
{"id":6,"name":"Webcam","price":3200,"cache":"products:all invalidated"}
{"source":"db","served_by":"db-replica-2",...{"id":6,"name":"Webcam",...}],"ms":4}
{"hits":51,"misses":2,"hit_ratio":0.962,"cache_ttl_s":30}
(integer) 29        # redis-cli TTL products:all
```

## Phase 5: failure drills

**Replica down (db-replica-1 stopped):** reads went only to db-replica-2, a write still succeeded (`id 7`).
After restart it caught up on its own: `Yes / Yes`, `Seconds_Behind_Master: 0`, 7 rows.

**Primary crash (db-primary stopped):** GTIDs before the crash were `0-1-13` on all nodes.
```
{"error":"Max connect timeout reached while reaching hostgroup 10 after 10000ms"}
```
Promoted db-replica-1, repointed db-replica-2 (`Master_Host: 10.20.8.161`, Yes/Yes). ProxySQL moved 10.20.8.161 into hostgroup 10 on its own:
```
| 10 | 10.20.8.161 | ONLINE  |
| 20 | 10.20.8.128 | ONLINE  |
| 20 | 10.20.9.144 | SHUNNED |
```
Next write succeeded: `{"id":8,"name":"SSD","price":4500,...}`.

**Old primary rejoined as replica:** started with `read_only = 1`, `gtid_slave_pos` set from its own `0-1-13`, then attached to the new primary. It pulled only the missing transaction:
```
                   Master_Host: 10.20.8.161
                   Gtid_IO_Pos: 0-2-14
COUNT(*) = 8
```

**Backup (from db-replica-2):**
```
[00] ... completed OK!            (backup and prepare)
47M     /var/backups/mariadb/full-2026-11-14-0651
SET GLOBAL gtid_slave_pos = '0-2-14';     (mariadb_backup_slave_info)
```

Later, the same backup run through `scripts/backup.sh`:
```
Backup ready: /var/backups/mariadb/full-2026-11-14-0714 (48M)
SET GLOBAL gtid_slave_pos = '0-2-15';
```

**Rebuild db-replica-2 from the first backup:** one more write (`Router`, id 9) was made after the backup.
Restored datadir showed 8 rows; after `gtid_slave_pos = '0-2-14'` + `START REPLICA`:
```
                   Gtid_IO_Pos: 0-2-15
COUNT(*) = 9
```

## Issues hit and how they were fixed

| Problem | Cause | Fix |
|---|---|---|
| `no such identity ... db-lab-key.pem` | key not in `~/.ssh` yet | put the key file in `~/.ssh` |
| SSH to DB nodes would have timed out | first SSH config used DB **public** IPs; SG-to-SG rules only match private VPC traffic | use private IPs with `ProxyJump` |
| replica showed `Slave_IO_Running: Connecting` | status checked right after `START REPLICA` | re-checked a moment later: `Yes` |
| `SELECT: command not found` | ProxySQL stats query typed in bash | run it inside the admin console or via `mariadb -P 6032 -e` |
| Temporary restore instance on port 3307 exited | Ubuntu 26.04 ships an enforced AppArmor profile for `mariadbd`: `apparmor="DENIED" operation="mknod" profile="mariadbd" name="/var/lib/mariadb-restore-test/..."` | restored into the real datadir instead (rebuilt db-replica-2 from the backup) |
| Ex-primary could have caused split-brain | its config had no `read_only` | wrote the replica config **before** starting it again |
