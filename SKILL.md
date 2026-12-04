---
name: estimativa-trafego-mysql
description: Guia o DBA a estimar o tráfego de rede entre aplicações e bancos MySQL (GiB/dia por cluster, em cada direção), usando contadores do performance_schema. Use quando for preciso preparar, rodar ou interpretar a coleta deste kit, classificar contas de replicação/backup ou exportar o resultado.
---

# Estimativa de tráfego aplicação ↔ MySQL

Este kit **estima** quanto tráfego passaria pela rede entre as aplicações e cada banco MySQL. O resultado é uma estimativa baseada em uma foto do momento e pode variar conforme a demanda aos bancos. Leia o `README.md` deste repositório para o contexto completo; abaixo está o roteiro a seguir.

## Regras de conduta
- Todas as consultas do kit são **somente leitura**. Nunca altere dados, usuários ou configuração das instâncias MySQL.
- Não invente números. Se uma etapa falhar ou faltar dado, diga o que faltou.
- Sempre apresente o resultado como **estimativa** e mencione o fator de rede (+10%).

## Roteiro

1. **Preflight** (`sql/03_preflight.sql`, em cada instância). Esperado: `performance_schema_on = 1` e `accounts_lost = 0`.
   - Se `performance_schema` estiver desligado: avise que ligar exige reinício e peça decisão do DBA. Não prossiga nessa instância.
   - Se `accounts_lost > 0`: o tráfego dessa instância está subestimado; registre isso.
   - A segunda consulta lista contas candidatas a replicação ou backup.

2. **Repositório central** (`sql/00_repositorio_central.sql`, uma vez, num MySQL 8.0+). Depois:
   - preencher `inventario_instancia` (`instancia_id`, `cluster_id`, `area_negocio`); o `cluster_id` agrupa primário e réplicas do mesmo banco;
   - preencher `conta_excluida` com as contas de **replicação** e de **backup**. Não incluir contas de CDC/ETL (Debezium, DM, TiCDC): elas continuam gerando tráfego na rede do cliente. Em caso de dúvida sobre uma conta, pergunte ao DBA o que ela faz.

3. **Coleta** (`sql/01_coleta.sql`, em todos os nós: primário e réplicas). Gravar o resultado em `coleta_trafego` com o `instancia_id` correto.
   - Instância no ar há 7 dias ou mais: uma coleta basta.
   - Instância com menos de 7 dias de uptime (ou reiniciada recentemente): repetir a coleta cerca de 7 dias depois.
   - Réplicas sem aplicação conectada retornam quase zero e podem ser puladas.
   - Se houver muitas conexões ativas, rodar primeiro numa instância e medir o tempo.

   **Automatizar a coleta.** O `01_coleta.sql` não devolve o `instancia_id`; quem grava os dados o acrescenta, e ele deve coincidir com o cadastrado em `inventario_instancia`. Por isso é preciso um script adaptado ao ambiente real do cliente. Ajude o DBA a montá-lo:
   - pergunte como ele acessa as instâncias (cliente `mysql` direto, SSH, API do DBaaS) e como identifica cada uma (hostname, ID do DBaaS); use esse identificador como `instancia_id`;
   - parta do exemplo do `README.md` ("Exemplo: automatizar a coleta"): um CSV `instancia_id,host,porta`, um loop que roda o `01_coleta.sql`, acrescenta o `instancia_id` e insere em `coleta_trafego`;
   - mostre o script ao DBA para revisão antes de qualquer execução, e comece por uma única instância;
   - nunca coloque senhas no script nem peça que sejam coladas na conversa: use login paths, `~/.my.cnf` ou o cofre de segredos do cliente;
   - ao final, confira que todo `instancia_id` gravado existe em `inventario_instancia` (instância sem cadastro fica de fora da análise).

4. **Análise** (`sql/02_analise.sql`, no banco central). Devolve, por cluster: GiB/dia banco→aplicação, aplicação→banco, total medido, total estimado na rede (`gib_dia_total_rede_est`, com fator 1,10), `confianca` e `alerta`.

5. **Exportação.** Salvar o resultado do `02_analise.sql` em CSV (uma linha por cluster) para envio. Não é necessário enviar a tabela `coleta_trafego`, que contém usuários e hosts.

## Como interpretar
- `confianca = alta`: pelo menos 7 dias de medição válida e nenhum alerta.
- `confianca = baixa`: leia a coluna `alerta` (menos de 7 dias, contador zerado por `TRUNCATE`, conta que sumiu entre as fotos). Explique o motivo e, se couber, repita a coleta mais tarde.
- `gib_dia_total` é o que o MySQL conta (protocolo MySQL, sem cabeçalhos IP/TCP, ACKs nem TLS). `gib_dia_total_rede_est` aplica +10% de forma conservadora para aproximar o tráfego real.
- O fator vale para aplicações com **pool de conexões** e consultas de tamanho típico. Se o DBA disser que algum cluster abre uma conexão por consulta ou é dominado por lookups de uma única linha, avise que o fator pode subestimar o tráfego desse cluster.
- Os valores são **médias diárias**. Projeção mensal ou anual e custos não fazem parte deste kit.

## O que este kit não faz
- Não mede QPS de pico, latência nem volume de dados (outros insumos de dimensionamento).
- Não separa tráfego por aplicação (só por conta MySQL).
- Não substitui medição com a carga real durante a migração.
