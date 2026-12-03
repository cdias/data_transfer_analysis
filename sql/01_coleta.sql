-- Rodar 2x em cada instância (primários e réplicas): hoje e ~7 dias depois.
-- Somente leitura. Grave o resultado em coleta_trafego com o instancia_id.
-- MySQL 5.7 ou 8.0. Requer apenas SELECT em performance_schema.
-- A exclusão de contas de replicação/backup é feita na análise (conta_excluida).
SELECT
  UTC_TIMESTAMP()                                                         AS coletado_em,
  (SELECT VARIABLE_VALUE FROM performance_schema.global_status
    WHERE VARIABLE_NAME = 'Uptime')                                       AS uptime_s,
  s.USER                                                                  AS usuario,
  s.HOST                                                                  AS host,
  SUM(IF(s.VARIABLE_NAME = 'Bytes_sent',     s.VARIABLE_VALUE, 0))        AS bytes_sent,
  SUM(IF(s.VARIABLE_NAME = 'Bytes_received', s.VARIABLE_VALUE, 0))        AS bytes_received
FROM performance_schema.status_by_account s
WHERE s.USER IS NOT NULL
  AND s.VARIABLE_NAME IN ('Bytes_sent', 'Bytes_received')
GROUP BY s.USER, s.HOST;
