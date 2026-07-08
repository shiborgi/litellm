# CLAUDE.md — orientação para o assistente

Stack **LiteLLM** (proxy/gateway LLM + observabilidade) rodando em **Apple
`container`**, não Docker. 6 containers na rede `litellm`. Detalhes completos no
[README.md](README.md); aqui ficam as regras que evitam quebrar o projeto.

## Runtime: Apple `container`, NÃO Docker

- Use o CLI `container` (`container list`, `run`, `exec`, `inspect`, `logs`,
  `stop`, `delete`, `network inspect`). **Nunca** `docker`.
- Não existe `docker compose`. A orquestração é o `start.sh` (Bash, idempotente).
- `container list` lista todos os containers da máquina (vários projetos:
  `litellm-*`, `onecli*`, `yooga-mcp`, `buildkit`). Só mexa nos `litellm-*`.

## Comandos

```bash
cp .env.example .env   # 1ª vez: preencher segredos
./start.sh             # sobe os 6 containers (idempotente: pula os que já existem)
./stop.sh              # para e remove containers (volumes/dados preservados)
./test.sh              # smoke test: valida cada hop da rede + health. RODAR após mudanças.
```

`start.sh` só cria container que ainda não existe. Para aplicar mudança de env/`-p`
de um container já rodando: `container stop <nome> && container delete <nome>` e
rode `start.sh` de novo (ou `./stop.sh && ./start.sh` pra stack toda).

## Regra crítica: rede por gateway, nunca IP de container

Apple `container` dá **IP novo a cada restart** e não tem DNS interno útil. Um IP de
container gravado em config/env quebra quando aquele container reinicia.

**Toda comunicação entre containers vai pelo gateway da rede (`192.168.65.1`) + a
porta publicada no host do destino.** O gateway é fixo. Ao adicionar qualquer
dependência entre containers:

1. Publique a porta do destino no host (`-p`). Cheque colisão antes
   (`lsof -nP -iTCP:<porta> -sTCP:LISTEN`) — o host já tem outros projetos.
2. Aponte a origem para `192.168.65.1:<porta>`, nunca para o IP do container.
3. `start.sh` deriva o gateway e injeta o placeholder `__GW__` nos `.tpl`/envs.

Ver seção "Rede: gateway, não IP de container" no README.

## Configs geradas de template (`.tpl`)

`config/prometheus.yml`, `config/otel-collector.yaml` e
`config/grafana/provisioning/datasources/datasources.yaml` são **gerados** pelo
`start.sh` a partir dos `.tpl` (substituindo `__GW__`, `__LITELLM_MASTER_KEY__`).

- **Edite o `.tpl`, nunca o arquivo gerado** (o gerado é sobrescrito no boot).
- Os gerados estão no `.gitignore` (contêm token/gateway). Não commitar.

## Segredos

- Tudo em `.env` (gitignored). `.env.example` é o template versionado.
- `config/config.yaml` referencia chaves via `os.environ/...`, nunca valor literal.
- Este repo vai para **GitHub público** (`shiborgi/litellm`). Antes de commitar,
  garanta que nenhum segredo entra no tree (`.env`, gerados,
  `.claude/settings.local.json` estão ignorados).

## Modelos

Adicionar modelo: editar `config/config.yaml` (`model_list`), depois recriar o
container `litellm`. Modelos OpenCode Go usam provider `hosted_vllm/` (não
`openai/`) para atender `/v1/chat/completions` e `/v1/messages` — ver README.

## Usuários e chaves (LiteLLM admin API)

Via master key (`$LITELLM_MASTER_KEY` do `.env`), contra `http://localhost:4000`:

```bash
source .env
# criar user
curl -s -X POST http://localhost:4000/user/new \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -d '{"user_id":"NOME","user_role":"internal_user"}'
# gerar key nomeada
curl -s -X POST http://localhost:4000/key/generate \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -d '{"user_id":"NOME","key_alias":"NOME"}'
# deletar key
curl -s -X POST http://localhost:4000/key/delete \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -d '{"keys":["sk-..."]}'
```

`models:[]` numa key = todos liberados. A key só aparece na criação — não é
recuperável, só rotacionável.

## Armadilhas conhecidas (do Apple `container`)

- **Tempo fixado em `2.6.1`** — `latest` tem schema incompatível, não trocar sem testar.
- **`PGDATA` em subdiretório** (`/var/lib/postgresql/data/pgdata`) — volume ext4 traz
  `lost+found`, `initdb` recusa diretório não-vazio.
- **`--memory 4g` no litellm** — com 1 GB dá OOM no boot.
- **Volumes nascem `root`** — Prometheus/Tempo/Grafana rodam com uid próprio;
  `start.sh` faz `chown` antes de subir.

## Depois de qualquer mudança

Rode `./test.sh` e confirme 5/5 verde antes de considerar pronto.
