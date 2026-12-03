-- Rodar 1x no MySQL 8.0+ central (DBaaS, inventário ou instância de apoio).
CREATE DATABASE IF NOT EXISTS levantamento_rede;
USE levantamento_rede;

-- Inventário (DBaaS, CMDB ou planilha). cluster_id = banco lógico (primário + réplicas).
CREATE TABLE IF NOT EXISTS inventario_instancia (
  instancia_id  VARCHAR(128) PRIMARY KEY,
  cluster_id    VARCHAR(128) NOT NULL,
  area_negocio  VARCHAR(64),
  KEY (cluster_id)
);

-- Resultado das duas fotos (1 linha por conta por instância por foto).
CREATE TABLE IF NOT EXISTS coleta_trafego (
  instancia_id    VARCHAR(128) NOT NULL,
  coletado_em     DATETIME     NOT NULL,      -- UTC
  uptime_s        BIGINT UNSIGNED NOT NULL,   -- uptime da instância na foto
  usuario         VARCHAR(64)  NOT NULL,
  host            VARCHAR(255) NOT NULL,
  bytes_sent      BIGINT UNSIGNED NOT NULL,   -- banco -> aplicação
  bytes_received  BIGINT UNSIGNED NOT NULL,   -- aplicação -> banco
  PRIMARY KEY (instancia_id, coletado_em, usuario, host)
);

-- Contas que NÃO atravessariam a rede no TiDB Cloud, informadas à mão:
--   motivo = 'replicacao'  contas de replicação primário<->réplica
--   motivo = 'backup'      contas de backup
-- NÃO listar contas de CDC/ETL (Debezium, DM, TiCDC etc.): elas continuam
-- na rede do cliente e devem entrar na medição. Use 03_preflight.sql (consulta
-- de contas candidatas) para identificar as contas de replicação.
CREATE TABLE IF NOT EXISTS conta_excluida (
  usuario  VARCHAR(64) PRIMARY KEY,
  motivo   VARCHAR(64)
);
