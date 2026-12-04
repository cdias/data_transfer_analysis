-- MySQL 8.0+, no banco central. Rodar após a coleta (uma foto, se a instância tem >= 7 dias de uptime;
-- caso contrário, após a Foto 2, ~7 dias depois).
-- Duas fotos sem restart -> (foto2 - foto1) / intervalo.
-- Só uma foto, ou restart entre as fotos -> foto mais recente / uptime.
-- Unidade: GiB (1024^3 bytes) por dia, média.
-- gib_dia_total          = bytes do protocolo MySQL (o que o kit mede; sem cabeçalhos de rede nem ACKs).
-- gib_dia_total_rede_est = gib_dia_total x fator_rede, estimativa conservadora do tráfego real de rede.
-- Para exportar o resultado: rodar este arquivo e salvar a saída em CSV (uma linha por cluster).
USE levantamento_rede;

WITH param AS (
  SELECT 1.10 AS fator_rede   -- +10% (conservador; medido na GCP: +5% a +8% em OLTP com pool e TLS)
),
instancia AS (
  SELECT instancia_id, MIN(coletado_em) AS t1, MAX(coletado_em) AS t2
  FROM coleta_trafego GROUP BY instancia_id
),
modo AS (
  SELECT i.instancia_id, i.t1, i.t2,
         MAX(IF(c.coletado_em = i.t1, c.uptime_s, NULL)) AS up1,
         MAX(IF(c.coletado_em = i.t2, c.uptime_s, NULL)) AS up2
  FROM instancia i JOIN coleta_trafego c USING (instancia_id)
  GROUP BY i.instancia_id, i.t1, i.t2
),
modo2 AS (
  SELECT *, (t1 < t2 AND up2 >= up1) AS duas_fotos FROM modo
),
taxa AS (
  SELECT b.instancia_id, b.usuario, m.up2, m.duas_fotos,
         -- contador menor na Foto 2 sem restart (ex.: TRUNCATE): delta inválido
         (m.duas_fotos AND a.usuario IS NOT NULL
            AND (b.bytes_sent < a.bytes_sent OR b.bytes_received < a.bytes_received)) AS contador_zerado,
         CASE WHEN m.duas_fotos
              THEN GREATEST(CAST(b.bytes_sent AS SIGNED) - COALESCE(a.bytes_sent, 0), 0)
                   / TIMESTAMPDIFF(SECOND, m.t1, m.t2)
              ELSE b.bytes_sent / NULLIF(m.up2, 0) END       AS sent_s,
         CASE WHEN m.duas_fotos
              THEN GREATEST(CAST(b.bytes_received AS SIGNED) - COALESCE(a.bytes_received, 0), 0)
                   / TIMESTAMPDIFF(SECOND, m.t1, m.t2)
              ELSE b.bytes_received / NULLIF(m.up2, 0) END   AS recv_s
  FROM coleta_trafego b
  JOIN modo2 m ON m.instancia_id = b.instancia_id AND b.coletado_em = m.t2
  LEFT JOIN coleta_trafego a
         ON a.instancia_id = b.instancia_id AND a.coletado_em = m.t1
        AND a.usuario = b.usuario AND a.host = b.host AND m.duas_fotos
  LEFT JOIN conta_excluida e ON e.usuario = b.usuario
  WHERE e.usuario IS NULL
),
perdida AS (  -- contas presentes na Foto 1 e ausentes na Foto 2 (tráfego subestimado)
  SELECT a.instancia_id, COUNT(*) AS n
  FROM coleta_trafego a
  JOIN modo2 m ON m.instancia_id = a.instancia_id AND a.coletado_em = m.t1 AND m.duas_fotos
  LEFT JOIN coleta_trafego b
         ON b.instancia_id = a.instancia_id AND b.coletado_em = m.t2
        AND b.usuario = a.usuario AND b.host = a.host
  LEFT JOIN conta_excluida e ON e.usuario = a.usuario
  WHERE b.usuario IS NULL AND e.usuario IS NULL
  GROUP BY a.instancia_id
),
inst AS (
  SELECT t.instancia_id,
         SUM(t.sent_s) AS sent_s, SUM(t.recv_s) AS recv_s,
         MAX(t.duas_fotos) AS duas_fotos, MAX(t.up2) AS up2,
         SUM(t.contador_zerado) AS zerados
  FROM taxa t GROUP BY t.instancia_id
)
SELECT ii.cluster_id,
       MAX(ii.area_negocio)                                          AS area_negocio,
       ROUND(SUM(i.sent_s) * 86400 / POW(1024,3), 1)                AS gib_dia_banco_para_app,
       ROUND(SUM(i.recv_s) * 86400 / POW(1024,3), 1)                AS gib_dia_app_para_banco,
       ROUND(SUM(i.sent_s + i.recv_s) * 86400 / POW(1024,3), 1)     AS gib_dia_total,
       ROUND(SUM(i.sent_s + i.recv_s) * 86400 / POW(1024,3) * MAX(pa.fator_rede), 1)
                                                                     AS gib_dia_total_rede_est,
       IF(MIN(i.duas_fotos OR i.up2 >= 7 * 86400)
          AND SUM(i.zerados) = 0 AND COALESCE(SUM(p.n), 0) = 0,
          'alta', 'baixa')                                           AS confianca,
       CONCAT_WS('; ',
         IF(MIN(i.duas_fotos OR i.up2 >= 7 * 86400) = 0, 'menos de 7 dias de medição', NULL),
         IF(SUM(i.zerados) > 0, CONCAT(SUM(i.zerados), ' conta(s) com contador zerado (TRUNCATE?)'), NULL),
         IF(COALESCE(SUM(p.n), 0) > 0, CONCAT(SUM(p.n), ' conta(s) sumiram na Foto 2'), NULL)
       )                                                             AS alerta
FROM inst i
CROSS JOIN param pa
JOIN inventario_instancia ii USING (instancia_id)
LEFT JOIN perdida p USING (instancia_id)
GROUP BY ii.cluster_id
ORDER BY gib_dia_total DESC;
