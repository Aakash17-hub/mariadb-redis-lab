-- ProxySQL 3.0 admin interface (on app-node):
--   mariadb -u admin -p -h 127.0.0.1 -P 6032 --skip-ssl < proxysql-setup.sql
-- Hostgroup 10 = writer, hostgroup 20 = readers. Replace CHANGE_ME passwords.

-- Backends
INSERT INTO mysql_servers (hostgroup_id, hostname, port, comment) VALUES
 (10,'10.20.9.144',3306,'db-primary'),
 (20,'10.20.8.161',3306,'db-replica-1'),
 (20,'10.20.8.128',3306,'db-replica-2');

-- ProxySQL watches @@read_only on every backend: read_only=0 -> writer HG, read_only=1 -> reader HG.
-- This is what moves a promoted replica into the writer hostgroup automatically during failover.
INSERT INTO mysql_replication_hostgroups (writer_hostgroup, reader_hostgroup, check_type, comment)
VALUES (10, 20, 'read_only', 'mariadb-gtid');

UPDATE global_variables SET variable_value='monitor'        WHERE variable_name='mysql-monitor_username';
UPDATE global_variables SET variable_value='CHANGE_ME_MON'  WHERE variable_name='mysql-monitor_password';
-- Keep the writer out of the reader pool so read/write routing is easy to see
UPDATE global_variables SET variable_value='false'          WHERE variable_name='mysql-monitor_writer_is_also_reader';
UPDATE global_variables SET variable_value='11.8.6-MariaDB' WHERE variable_name='mysql-server_version';

-- Frontend user = backend user. Default HG is the writer; transaction_persistent keeps a transaction on one server.
INSERT INTO mysql_users (username, password, default_hostgroup, transaction_persistent)
VALUES ('app','CHANGE_ME_APP',10,1);

-- Routing: SELECT ... FOR UPDATE -> writer, all other SELECTs -> readers, everything else -> default HG (writer)
INSERT INTO mysql_query_rules (rule_id, active, match_digest, destination_hostgroup, apply) VALUES
 (1,1,'^SELECT.*FOR UPDATE$',10,1),
 (2,1,'^SELECT',20,1);

LOAD MYSQL SERVERS TO RUNTIME;     SAVE MYSQL SERVERS TO DISK;
LOAD MYSQL USERS TO RUNTIME;       SAVE MYSQL USERS TO DISK;
LOAD MYSQL VARIABLES TO RUNTIME;   SAVE MYSQL VARIABLES TO DISK;
LOAD MYSQL QUERY RULES TO RUNTIME; SAVE MYSQL QUERY RULES TO DISK;

-- Checks:
--   SELECT hostgroup_id, hostname, status, comment FROM runtime_mysql_servers;
--   SELECT hostname, read_only, error FROM monitor.mysql_server_read_only_log ORDER BY time_start_us DESC LIMIT 6;
--   SELECT hostgroup, digest_text, count_star FROM stats_mysql_query_digest ORDER BY count_star DESC LIMIT 10;
-- After a failover, persist the topology ProxySQL switched to:
--   SAVE MYSQL SERVERS FROM RUNTIME; SAVE MYSQL SERVERS TO DISK;
