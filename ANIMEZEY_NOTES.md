# Animezey — decisões, validação e operação

Status: `mix precommit` aprovado; migration `up` validada também em banco de teste novo.

## Decisão de arquitetura

Foi criado um novo `provider_type: :animezey` e uma nova boundary `Streamix.Animezey`, em vez de estender
`:gindex`. Os protocolos são diferentes: o GIndex clássico lista pastas e cria links `download.aspx`, enquanto o
Animezey expõe um `mediaCatalog` já associado a TMDB/AniList e emite tickets temporários em `/api/d/ticket`.
Compartilhar o mesmo tipo manteria duas máquinas de estado incompatíveis sob um nome enganoso.

O transporte clássico, os pools `workers.dev`, os scan roots, os matchers TMDB/AniList e os workers GIndex foram
removidos. As rotas `/gindex/*`, os tipos de player `gindex_episode` e as colunas `gindex_*` continuam apenas como
nomes de compatibilidade para o catálogo, favoritos, histórico e watch parties já existentes. Não existe mais um
segundo transporte GIndex ativo.

## Sessão e Turnstile

O caminho principal é **sessão injetada pelo operador**. O Turnstile foi testado com browser automatizado e
rejeitado; `/classic/<token>` também não contorna a proteção. Não foi adicionado um bypass headless, porque seria
frágil e criaria uma falsa expectativa de renovação automática.

Configuração:

```dotenv
ANIMEZEY_ENABLED=true
ANIMEZEY_URL=https://animezey.download
ANIMEZEY_SESSION_COOKIE=nome_do_cookie=valor
# Opcional quando a SPA também emitir um bearer token:
# ANIMEZEY_SESSION_TOKEN=
# Opcional, Unix timestamp:
# ANIMEZEY_SESSION_EXPIRES_AT=
```

O operador resolve o Turnstile em um Chrome real e copia apenas `nome=valor` do cookie httpOnly em
DevTools → Application → Cookies. O segredo fica no secret manager/ambiente, nunca no repositório ou em logs.

`Streamix.Animezey.Session` mantém as credenciais em um GenServer, recarrega a configuração quando ela muda e
envia `Cookie` e/ou `X-Session-Token`. Em `403 {"code":"SESSION_REQUIRED"}`, a credencial é invalidada e não é
reutilizada automaticamente. Sync e playback marcam o provider `degraded`, com motivo `session_required`; a solução
é injetar uma sessão nova, não repetir o job indefinidamente.

Também existe `Streamix.Animezey.verify_turnstile/2`: ele executa o challenge e o POST com `turnstileToken` caso
um operador já tenha obtido esse token manualmente. Isso não é um solver e não altera o caminho principal.

## HTTP, catálogo e playback

Todas as chamadas usam `Req`, sem redirect automático, com pacing sequencial (1 req/s por padrão), budget diário
(8.000, com 1.000 reservadas para playback) e timeout limitado. O cliente cobre:

- `GET /api/health` sem autenticação;
- `GET /api/category/:slug` para o catálogo já enriquecido;
- `GET /api/folders/root` e `/api/folders/:id` para navegação Drive quando necessária;
- `GET /api/media/:mediaKey` e `/api/search`;
- `POST /api/d/ticket` com `{fileId, inline: true}`.

O sync percorre `filmes`, `series`, `animes`, `desenhos` e `novelas`, buscando o detalhe de cada `mediaKey`.
Não há novo matching TMDB/AniList. IDs numéricos de TMDB são reutilizados; AniList usa o ID negativo para evitar
colisão entre namespaces; IDs opacos de arquivos recebem um hash estável de 31 bits compatível com as colunas
PostgreSQL `integer`.

O cursor Oban contém categoria, offset e `started_at`. Uma página parcial repete apenas upserts idempotentes na
retomada. Rate limits e quota reagendam o mesmo cursor; um dispatch inicial cede a uma continuação já agendada.
O worker antigo foi substituído por `SyncAnimezeyProviderWorker`, queue `animezey_sync`, concorrência 1, diário às
03:00 e no boot.

Os tickets são resolvidos somente no play. O cache usa o `expiresAt` real da resposta, com 60 s de margem, e
aceita um ticket persistido que ainda esteja válido antes de chamar o upstream. URLs assinadas não são logadas.

## Migração e reconciliação do catálogo antigo

A migration `20261222164543_replace_gindex_with_animezey.exs`:

- troca providers `:gindex` para `:animezey`, inclusive o id 2, e aponta para `https://animezey.download`;
- deixa o provider migrado `degraded/session_required` até que a sessão e o primeiro ciclo completo sejam válidos;
- substitui o check do banco para o novo enum;
- cancela jobs Oban antigos que ainda estavam pendentes, preservando seu histórico.

Ao ingerir, a linha canônica antiga é reutilizada por TMDB/AniList ID, mantendo `id`, `catalog_item_id`, favoritos
e histórico sempre que esse identificador existe. Depois do primeiro ciclo completo, filmes e episódios legados que
não foram revalidados recebem `dead_since` em vez de serem apagados. Assim, versões antigas não continuam como
duplicatas visíveis e o histórico não é destruído. O provider só volta a `healthy` ao concluir esse ciclo.

Rollback de código/schema é possível com a migration `down`, que restaura o tipo e o endpoint anterior. Jobs antigos
cancelados não são reativados automaticamente. O antigo transporte continua removido do ponto de vista operacional;
o rollback deve ser uma decisão explícita, não uma tentativa de usar `animezey.download` como GIndex clássico.

## Validação

Sem chamadas autenticadas feitas por este agente à API real e sem cookies reais no repositório. Foram confirmados:

- `GET /api/health` respondeu com `driveMode: google-drive` e `mediaCatalogCount: 15784`;
- `GET /api/session/challenge` emitiu o challenge/sitekey;
- endpoints de dados sem sessão responderam `403 SESSION_REQUIRED`;
- o bundle confirmou `turnstileToken`, `X-Session-Token`, `/api/folders/*`, `/api/category/:slug`,
  `/api/media/:mediaKey` e `/api/d/ticket`;
- o `API.md` fornecido pelo solicitante documenta uma sessão real válida, os shapes e o `expiresAt` do ticket.

Testes com HTTP mockado (`Req.Test`), sem bater na API real:

- cookie e bearer, challenge/verify, categorias e tickets;
- invalidação em `SESSION_REQUIRED` e fail-closed na chamada seguinte;
- normalização TMDB/AniList, versões e IDs estáveis;
- sync completo, cursor ao esgotar budget, reconciliação de identidades e quarentena de arquivos antigos;
- cache por `expiresAt`, provider degradado e continuações Oban, incluindo proteção contra dispatch duplicado.

Resultado dos testes focados: **49 verificações aprovadas (46 testes + 3 doctests)**.

OpenAPI: a especificação foi gerada com `mix openapi.spec.json` e passou em `redocly lint`. O Redocly apresentou
três warnings já existentes e não relacionados a este adapter (`/api/v1/openapi.json`, `/api/v1/docs` e `GenreRef`).

Resultado final do `mix precommit`: **2.259 verificações aprovadas (2.250 testes + 9 doctests), 28 excluídas,
cobertura total de 74,51%**. O gate incluiu compile com warnings como erros, `deps.unlock`, formatter, Credo strict
e suíte completa com cobertura. A migration `up` também foi executada do zero em `streamix_migration_test`; o
rollback `down` não foi executado por segurança operacional.

## Riscos e limites conhecidos

- A sessão expira e exige ação manual. Esse é o principal risco operacional; health/admin mostram
  `session_required` sem expor o cookie.
- Um ciclo completo pode levar mais de um dia a 1 req/s e ao budget de 8.000 requisições. As continuações são
  esperadas; aumentar limites sem medir a capacidade do upstream não é recomendado.
- O catálogo pode mudar de shape. O adapter rejeita respostas inválidas e não faz scraping de HTML nem tenta
  contornar Turnstile.
- Filmes usam o primeiro arquivo da versão ativa; episódios deduplicam releases por temporada/episódio, priorizando
  a versão ativa. Uma estratégia futura de variantes deve preservar os `fileId` como identidade.
- Títulos sem arquivos reproduzíveis são ignorados. Registros antigos sem TMDB/AniList ID não podem sempre ser
  reconciliados pela identidade anterior; eles ficam indisponíveis após o ciclo completo, sem exclusão do histórico.
- Mensagens RabbitMQ com tipos `gindex_*` são descartadas pelo validador novo. O caminho normal do Animezey não
  depende do RabbitMQ e permanece sequencial no Oban.
