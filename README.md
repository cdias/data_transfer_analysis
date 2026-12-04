# Estimativa de tráfego aplicação ↔ MySQL

> **Isto é uma estimativa.** Ela se baseia em uma foto do momento (contadores acumulados do MySQL até o dia da coleta) e pode variar conforme mudanças na demanda aos bancos de dados, como sazonalidade, novas aplicações e picos de uso.

Kit para estimar o volume de dados que hoje trafega entre as aplicações e cada banco MySQL. É o mesmo volume que, com o banco no TiDB Cloud, passaria a atravessar a rede entre o ambiente do cliente e o do cluster TiDB Cloud (Private Service Connect, PrivateLink ou VPC Peering, conforme a nuvem). É o insumo para estimar o custo de conectividade.

## O que entra e o que fica de fora

**Fica de fora**, porque não atravessaria essa rede no TiDB:
- replicação primário ↔ réplica (contas listadas em `conta_excluida` com motivo `replicacao`);
- backup (contas listadas em `conta_excluida` com motivo `backup`).

**Entra:** todo o tráfego das aplicações, inclusive leituras nas réplicas, e de consumidores de CDC/ETL (Debezium, DM, TiCDC etc.), que continuam na rede do cliente.

> Contas de CDC por binlog também têm o privilégio `REPLICATION SLAVE`. Por isso a exclusão **não é automática**: você classifica as contas à mão (o `03_preflight.sql` lista as candidatas).

## Como funciona: uma ou duas fotos, sem agendamento contínuo

Os contadores de tráfego do MySQL são cumulativos desde o último restart, então bastam **uma ou duas execuções por instância**:

1. **Foto 1 (hoje):** divide o acumulado pelo tempo no ar (`Uptime`). **Se a instância está no ar há 7 dias ou mais, essa foto já é suficiente** (`confianca = alta`) e não precisa de Foto 2.
2. **Foto 2 (~7 dias depois), só para instâncias com menos de 7 dias de uptime:** a diferença entre as fotos mede uma semana completa, com dias úteis e fim de semana.

Se uma instância reiniciar entre as fotos, a análise detecta pelo `Uptime` e usa a Foto 2 dividida pelo tempo desde o restart. A coluna `confianca` fica `baixa`, com o motivo em `alerta`, quando:
- há menos de 7 dias de medição válida;
- o contador de alguma conta diminuiu sem restart (ex.: `TRUNCATE` em `status_by_account`), e o tráfego dela foi contado como zero;
- uma conta presente na Foto 1 sumiu na Foto 2, e o tráfego dela está subestimado.

## Como rodar

| Arquivo | Onde | Quando |
|---|---|---|
| `sql/03_preflight.sql` | Todos os nós | 1x, antes da Foto 1 |
| `sql/00_repositorio_central.sql` | Um MySQL 8.0+ central (ex.: banco do DBaaS ou de inventário) | 1x |
| `sql/01_coleta.sql` | Todos os nós de cada banco: primário e réplicas | 1x (uptime >= 7 dias) ou 2x: hoje e ~7 dias depois |
| `sql/02_analise.sql` | Banco central | Após a coleta; exportar o resultado em CSV |

1. Rodar o `03_preflight.sql` em cada instância. Esperado: `performance_schema_on = 1` e `accounts_lost = 0`. A segunda consulta lista as contas candidatas a replicação/backup.
2. Criar o repositório (`00_repositorio_central.sql`) e popular `inventario_instancia` a partir do inventário do cliente (DBaaS, CMDB, planilha). O `cluster_id` agrupa primário e réplicas do mesmo banco.
3. Registrar em `conta_excluida` as contas de replicação e de backup (**não** as de CDC/ETL).
4. Rodar o `01_coleta.sql` em todas as instâncias (via automação do cliente: DBaaS, Ansible, cron, pipeline) e gravar o resultado em `coleta_trafego`, junto com o `instancia_id`. Repetir ~7 dias depois apenas nas instâncias com menos de 7 dias de uptime.
5. Rodar o `02_analise.sql`. Ele devolve, por banco, a **média de GiB por dia em cada direção** (banco → aplicação e aplicação → banco), o total medido, o total estimado na rede (com o fator de +10%), a confiança e os alertas.
6. **Exportar o resultado do `02_analise.sql` em CSV** (uma linha por cluster) e enviar. A tabela bruta `coleta_trafego` (com usuários e hosts) não precisa ser enviada.

Exemplo de saída (dados fictícios):

| cluster_id | gib_dia_banco_para_app | gib_dia_app_para_banco | gib_dia_total | gib_dia_total_rede_est | confianca | alerta |
|---|---|---|---|---|---|---|
| A | 110 | 11 | 121 | 133.1 | alta | |
| D | 10 | 1 | 11 | 12.1 | baixa | 1 conta(s) sumiram na Foto 2 |
| E | 10 | 1 | 11 | 12.1 | baixa | menos de 7 dias de medição |

O resultado é uma **média diária**. `gib_dia_total` é o que o kit mede; `gib_dia_total_rede_est` é esse valor com o fator de rede (veja abaixo). A projeção mensal/anual e o custo ficam na estimativa de conectividade feita a partir desses números.

### Exemplo: automatizar a coleta no seu ambiente

O `01_coleta.sql` não informa o `instancia_id`: quem grava os dados é que o acrescenta, e ele deve ser o mesmo valor cadastrado em `inventario_instancia`. O script abaixo é um **ponto de partida** (testado contra MySQL local): percorre um CSV com as instâncias, roda a coleta em cada uma e grava no repositório central. Ajuste ao seu ambiente (acesso direto, SSH, API do DBaaS). Não coloque senhas no script; use login paths (`mysql_config_editor`) ou `~/.my.cnf`.

```bash
#!/usr/bin/env bash
# Exemplo: roda sql/01_coleta.sql em cada instância de instancias.csv e grava em coleta_trafego,
# acrescentando o instancia_id. Ajuste ao seu ambiente (acesso direto, SSH, API do DBaaS...).
# Credenciais: não coloque senha aqui. Use login paths (mysql_config_editor) ou ~/.my.cnf.
#
# instancias.csv (com cabeçalho):  instancia_id,host,porta
set -euo pipefail

SQL_DIR=${SQL_DIR:-sql}
ORIGEM_OPTS=${ORIGEM_OPTS:---login-path=coleta}                     # usuário de leitura nas instâncias
CENTRAL_OPTS=${CENTRAL_OPTS:---login-path=central}                  # usuário do repositório central
CSV=${1:-instancias.csv}

tail -n +2 "$CSV" | while IFS=, read -r instancia_id host porta; do
  echo "coletando $instancia_id ($host:$porta)" >&2
  mysql $ORIGEM_OPTS -h "$host" -P "$porta" -N < "$SQL_DIR/01_coleta.sql" \
  | awk -F'\t' -v id="$instancia_id" 'BEGIN{q="\047"}
      NF==6 { u=$3; h=$4; gsub(q, "\\" q, u); gsub(q, "\\" q, h)
              printf "INSERT INTO coleta_trafego VALUES (%s%s%s,%s%s%s,%s,%s%s%s,%s%s%s,%s,%s);\n",
                     q,id,q, q,$1,q, $2, q,u,q, q,h,q, $5, $6 }' \
  | mysql $CENTRAL_OPTS levantamento_rede
done
```

**Por que rodar em todos os nós, e não só no primário?** Cada instância conta apenas o tráfego dos clientes conectados a ela. Leituras feitas nas réplicas não aparecem no primário, mas no TiDB passariam pela mesma conexão de rede, então precisam ser somadas. A análise agrupa primário e réplicas pelo `cluster_id`. Réplicas só-standby (sem aplicação conectada) retornam praticamente zero e podem ser puladas.

## Medido x rede real: fator de +10%

A coleta mede os bytes do **protocolo MySQL**. Ela **não considera os cabeçalhos de rede (IP/TCP), os ACKs nem o overhead do TLS**, que existem no tráfego real e entram na cobrança de conectividade. Por isso o kit sempre subestima um pouco a rede real.

Para compensar, o `02_analise.sql` aplica um **fator de +10%** (`fator_rede = 1.10`, editável no início do arquivo) e entrega o resultado em `gib_dia_total_rede_est`. O valor é conservador: em testes na GCP com aplicações que usam pool de conexões e TLS, o excesso medido ficou entre 0,5% e 8% (detalhes em *Limitações*).

O fator vale para aplicações **com pool de conexões** e consultas de tamanho típico. Para cargas dominadas por lookups de uma única linha, ou por aplicações que abrem uma conexão por consulta, o excesso pode ser maior; vale confirmar o perfil dos bancos de maior volume com o time responsável.

## Impacto da coleta

É uma única consulta, somente leitura, sobre tabelas em memória do `performance_schema`. Não acessa disco nem dados das aplicações. O custo cresce com o número de conexões e de contas, não com o tamanho do banco.

**Teste de referência** (MySQL 8.0.46 Community, laboratório): com **1.500 conexões abertas e 100 contas, em 50 execuções: mediana de 12 ms, p95 de 23 ms, máximo de 28 ms**. É próximo do que agentes de monitoramento (Zabbix, Datadog, PMM etc.) já fazem ao coletar status do MySQL, e aqui roda só duas vezes.

Nesse teste as conexões estavam ociosas. Para montar o resultado, o MySQL percorre todas as sessões abertas, então **vale testar antes de rodar em tudo**: execute a consulta numa instância de produção com muitas conexões ativas e meça o tempo.

## Requisitos

- MySQL 5.7 ou 8.0 com `performance_schema = ON` (default desde a 5.6.6, mas não é dinâmico: ligar exige restart, e em serviços gerenciados o default pode ser outro).
- Usuário de coleta com `SELECT` em `performance_schema` (o `03_preflight.sql` também usa `mysql.user`).
- O repositório central e o `02_analise.sql` exigem MySQL 8.0+ (usam CTE).

## Limitações

- **Bytes medidos = protocolo MySQL**, antes do TLS e sem cabeçalhos IP/TCP/ACKs; o tráfego faturado é maior. Medido na GCP (3 VMs e2-small na mesma zona, MySQL 8.0.46), comparando o kit com contadores `iptables` por par de IPs, para aplicações com pool de conexões e TLS ligado:

  | Perfil | Excesso da rede sobre o kit |
  |---|---|
  | resultado grande | +0,5% |
  | leitura na réplica | +6,3% |
  | OLTP misto (read/write) | +7,7% |

  Um teste ponta a ponta com os SQLs deste kit (OLTP no primário e leitura na réplica em paralelo) deu +7,3%. Por isso o kit usa **+10%**. Cargas dominadas por consultas de uma linha, ou sem pool de conexões, ficam fora dessa faixa e o excesso pode ser bem maior. Para um fator específico, compare em 1–2 VMs dedicadas o delta dos contadores do MySQL com o contador da interface de rede no mesmo período (descontando replicação e backup).
- **`status_by_account` zera** em restart ou `TRUNCATE`. O restart é tratado pela análise; o `TRUNCATE` é sinalizado em `alerta`.
- Métricas de VM (Zabbix, Cloud Monitoring) não servem como fonte principal: não separam aplicação de replicação e backup.
- Unidade: GiB (1024³ bytes).

## Validação

`01_coleta.sql`, `02_analise.sql` e `03_preflight.sql` foram testados num MySQL local com cenários sintéticos: duas fotos, restart entre fotos, contador zerado, conta que some, foto única e conta de replicação excluída. Também foram validados na GCP, com tráfego real medido por `iptables`: a coleta com 400 conexões ativas (sem efeito mensurável, equivalente a um `SELECT 1` por segundo, em VMs pequenas, por isso os tempos absolutos não servem de referência) e a exclusão do tráfego de replicação por conta (diferença < 1%). O `03_preflight.sql` e o `01_coleta.sql` também foram testados num MySQL 5.7.44 (retornaram as contas e os contadores esperados). O teste na GCP cobre uma única zona.
