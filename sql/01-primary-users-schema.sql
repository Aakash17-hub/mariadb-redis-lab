-- Run on the PRIMARY:  sudo mariadb < 01-primary-users-schema.sql
-- Everything here replicates to the replicas. Replace the CHANGE_ME passwords at deploy time.

-- Replication user (replicas connect with this)
CREATE USER 'repl'@'10.20.%' IDENTIFIED BY 'CHANGE_ME_REPL';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'10.20.%';

-- Application user (used by the Node app through ProxySQL)
CREATE DATABASE shop;
CREATE USER 'app'@'10.20.%' IDENTIFIED BY 'CHANGE_ME_APP';
GRANT ALL PRIVILEGES ON shop.* TO 'app'@'10.20.%';

-- ProxySQL monitor user (health checks, read_only and replication-lag checks)
CREATE USER 'monitor'@'10.20.%' IDENTIFIED BY 'CHANGE_ME_MON';
GRANT REPLICATION CLIENT, REPLICA MONITOR ON *.* TO 'monitor'@'10.20.%';

USE shop;
CREATE TABLE products (
  id INT AUTO_INCREMENT PRIMARY KEY,
  name VARCHAR(100) NOT NULL,
  price DECIMAL(10,2) NOT NULL,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
);
INSERT INTO products (name, price) VALUES ('Laptop', 55000), ('Keyboard', 1500), ('Monitor', 12000);
