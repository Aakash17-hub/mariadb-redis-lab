# MariaDB GTID Replication + ProxySQL + Redis Cache on AWS

[![ci](https://github.com/Aakash17-hub/mariadb-redis-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/Aakash17-hub/mariadb-redis-lab/actions/workflows/ci.yml)

A hands-on database reliability lab: one MariaDB primary with two GTID replicas, ProxySQL splitting reads and writes,
a Node.js API with Redis cache-aside in front, and real failure drills (replica outage, primary crash and manual failover,
rejoining the old primary, backup and rebuilding a replica from backup).

Built by hand on EC2 (console + SSH) on Ubuntu 26.04 LTS, region `ap-southeast-1`.

## Architecture

```
 My PC ──SSH 22 / HTTP 3000 (my IP only)──► app-node (t3.small, public subnet)
                                             ├─ shop-app (Node.js 22) :3000
                                             ├─ ProxySQL 3.0 :6033  (admin :6032, localhost only)
                                             └─ Redis 8 :6379 (localhost only)
                                                     │ 3306 + SSH only from db-lab-app-sg
                    ┌────────────────────────────────┼────────────────────────────────┐
               db-primary                      db-replica-1                     db-replica-2
               (t3.micro)  ── GTID replication ─►  (t3.micro, read_only)        (t3.micro, read_only)
```

- **Writes** (`INSERT/UPDATE/...`, `SELECT ... FOR UPDATE`) → ProxySQL hostgroup 10 → primary
- **Reads** (`SELECT`) → hostgroup 20 → replicas
- ProxySQL watches `@@read_only` on every node, so a promoted replica becomes the writer without touching the app.
- No NAT gateway: DB nodes have public IPs for package installs, but their security group only allows traffic from the app node.

## Stack

| Component | Version |
|---|---|
| OS | Ubuntu 26.04.1 LTS |
| MariaDB | 11.8.6 (Ubuntu package), GTID replication |
| ProxySQL | 3.0.12 (`repo.proxysql.com`, resolute) |
| Redis | 8.0 (Ubuntu package) |
| Node.js | 22 (Ubuntu package), Express + mysql2 + node-redis |
| Backup | mariadb-backup 11.8.6 |

## Results

| Test | Result |
|---|---|
| Replication | Both replicas `Slave_IO_Running: Yes`, `Slave_SQL_Running: Yes`, lag `0`, `Using_Gtid: Slave_Pos` |
| Write to a replica | Rejected: `ERROR 1290 ... --read-only` |
| Read routing | 6/6 `SELECT @@hostname` through ProxySQL answered by replicas, 0 by the primary |
| API from DB vs cache | 4–8 ms (DB, via a replica) vs 1 ms (Redis) |
| Cache hit ratio | 0.962 and 0.981 in two runs of ~50 requests, TTL 30 s |
| Cache invalidation | New product visible on the very next read (`source: db`) |
| Replica outage | Reads moved to the other replica, writes unaffected, stopped replica caught up on restart |
| Primary crash | Reads kept working; writes failed until manual promotion; ProxySQL moved the new primary into the writer hostgroup on its own |
| Old primary rejoin | Came back `read_only`, pulled only the missing transaction (`Gtid_IO_Pos: 0-2-14`) |
| Backup | 47 MB physical backup from a replica with GTID position (`0-2-14`); later `scripts/backup.sh`: 48 MB at `0-2-15` |
| Restore | Replica rebuilt from the backup (8 rows), then caught up by replication to 9 rows (`0-2-15`) |

Full outputs: [docs/BUILD_LOG.md](docs/BUILD_LOG.md). Failover steps: [docs/FAILOVER-RUNBOOK.md](docs/FAILOVER-RUNBOOK.md).

## Repo layout

```
app/                         Node.js API (cache-aside), systemd unit, env template
config/mariadb/              60-replication.cnf for primary and replicas
config/proxysql/             ProxySQL hostgroups, monitor, users, query rules
sql/                         users + schema (primary), replica CHANGE MASTER
scripts/backup.sh            mariadb-backup from a replica with --slave-info, keeps last 3
docs/                        BUILD_LOG, FAILOVER-RUNBOOK, screenshots
.github/workflows/ci.yml     shellcheck and a Node.js syntax check on every push
```

## Build it

1. **Network:** VPC `10.20.0.0/16`, one public subnet, IGW, no NAT. Security groups as in the architecture above.
2. **Servers:** 4 × Ubuntu 26.04. 1 GiB swap on the t3.micro DB nodes. SSH from the PC through app-node with `ProxyJump`.
3. **MariaDB:** `apt install mariadb-server mariadb-backup` on the DB nodes, copy the matching file from `config/mariadb/` to `/etc/mysql/mariadb.conf.d/60-replication.cnf` (unique `server_id`), restart.
4. **Replication:** run `sql/01-primary-users-schema.sql` on the primary and `sql/02-replica-connect.sql` on each replica.
5. **ProxySQL:** install 3.0.x from `repo.proxysql.com` on app-node, run `config/proxysql/proxysql-setup.sql` in the admin interface.
6. **App:** `apt install redis-server nodejs npm`, copy `app/` to `/opt/shop-app`, `npm install --omit=dev`,
   put the real password in `/etc/shop-app.env` (`chmod 600`), install `shop-app.service`, `systemctl enable --now shop-app`.

### API

| Endpoint | What it does |
|---|---|
| `GET /products` | Cache-aside list (`source`: cache/db, `served_by`: which replica, `ms`) |
| `GET /products/:id` | Cache-aside single product |
| `POST /products` | Insert on the primary, invalidate `products:all` |
| `PUT /products/:id` | Update price, invalidate both keys |
| `GET /stats` | Cache hits, misses, hit ratio |
| `DELETE /cache` | Clear product keys and counters (demos) |
| `GET /health` | DB (via ProxySQL) and Redis check |

## Design notes

- **GTID instead of binlog file/position:** replicas can be repointed to any node with `MASTER_USE_GTID=slave_pos`, which is what makes failover and rejoin simple.
- **`log_slave_updates` on every node:** any replica can become primary and still serve the history the others need.
- **Split-brain guard:** a failed primary only comes back after its config is switched to `read_only = ON`; otherwise ProxySQL would see two writers.
- **Backups from a replica**, never the primary, with `--slave-info` so the backup can seed a new replica.
- **Read-after-write:** right after a write, the next read goes to a replica. Replication lag was 0 here, but under load a user could read stale data. Options: send reads to the primary for a short window after a write, or use ProxySQL GTID causal reads.
- Redis and ProxySQL admin listen on localhost only; port 3306 is reachable only from the app node's security group.

## What I would add next

- `max_replication_lag` per reader in ProxySQL, so a lagging or rebuilding replica is taken out of rotation
- Automated failover (MaxScale / replication-manager / Orchestrator) instead of the manual runbook
- TLS between ProxySQL and MariaDB, and passwords in AWS Secrets Manager instead of env files
- Backups shipped to S3 with an instance role, plus point-in-time recovery from binlogs
- Terraform + Ansible for the whole setup, Prometheus `mysqld_exporter` / `redis_exporter` dashboards

## Teardown

Terminate the 4 instances (root volumes are deleted with them), then delete the `db-lab` VPC (subnet, IGW, route table, security groups go with it).
Check EC2 → Volumes and Elastic IPs are empty.

## Screenshots

| | |
|---|---|
| VPC resource map | ![](docs/screenshots/01-vpc-resource-map.png) |
| Security groups | ![](docs/screenshots/02-app-sg.png) ![](docs/screenshots/03-db-sg.png) |
| EC2 instances | ![](docs/screenshots/04-ec2-instances.png) |
| Replication status (after failover: db-replica-1 is the primary) | ![](docs/screenshots/05-replication-status.png) |
| ProxySQL hostgroups + read_only monitor | ![](docs/screenshots/06-proxysql-hostgroups.png) |
| Read/write routing (after failover db-primary is a read-only replica) | ![](docs/screenshots/07-read-write-routing.png) |
| Cache demo + hit ratio | ![](docs/screenshots/08-cache-demo.png) |
| API in the browser | ![](docs/screenshots/09-browser-products.png) |
| Backup with GTID position | ![](docs/screenshots/10-backup.png) |
| Replica rebuilt from backup | ![](docs/screenshots/11-rebuilt-replica.png) |

## License

MIT
