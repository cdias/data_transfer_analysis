-- Rodar 1x em cada instância ANTES da Foto 1.

-- 1) performance_schema precisa estar ON (não é dinâmico: ligar exige restart;
--    em serviços gerenciados o default pode ser OFF). Se performance_schema_accounts_size
--    for pequeno, contas podem ser perdidas (ver accounts_lost abaixo).
SELECT @@performance_schema AS performance_schema_on,
       @@performance_schema_accounts_size AS accounts_size,
       (SELECT VARIABLE_VALUE FROM performance_schema.global_status
         WHERE VARIABLE_NAME = 'Performance_schema_accounts_lost') AS accounts_lost,
       @@version AS versao;
-- Esperado: performance_schema_on = 1 e accounts_lost = 0.

-- 2) Contas candidatas a replicação/backup (têm REPLICATION SLAVE sem SUPER).
--    ATENÇÃO: consumidores de CDC por binlog (Debezium, DM, TiCDC) também
--    têm esse privilégio mas DEVEM entrar na medição. Classifique à mão e
--    registre em conta_excluida só as de replicação e backup.
SELECT User AS usuario, Host AS host
FROM mysql.user
WHERE Repl_slave_priv = 'Y' AND Super_priv = 'N';
