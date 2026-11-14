-- Run on EACH REPLICA:  sudo mariadb < 02-replica-connect.sql
-- GTID-based replication (MASTER_USE_GTID=slave_pos): no binlog file/position bookkeeping.
CHANGE MASTER TO
  MASTER_HOST='10.20.9.144',          -- current primary's private IP
  MASTER_USER='repl',
  MASTER_PASSWORD='CHANGE_ME_REPL',
  MASTER_USE_GTID=slave_pos;
START REPLICA;

-- Verify:  sudo mariadb -e "SHOW REPLICA STATUS\G" | grep -E "Slave_IO_Running|Slave_SQL_Running|Seconds_Behind_Master|Using_Gtid"
