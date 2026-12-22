# Plano: embed providers BingeAPI e Viduki como fontes iframe manuais

> **Atualização de design do dono (2026-12-22):** o player não troca de fonte
> automaticamente. BingeAPI e Viduki aparecem somente como opções no
> source-picker. Erros de mídia, probes lentos/falhos e eventos
> `all-servers-failed` não selecionam outra fonte. Esta decisão substitui a
> cadeia automática Xtream/Animezey → BingeAPI → Viduki descrita na versão
> anterior deste plano.

## Modelo

Iframe client-side com `postMessage`, sem extração server-side. O servidor só
monta uma URL pública por TMDB/IMDb. Filmes e episódios estão no escopo; a
ordem das opções embed é BingeAPI, depois Viduki.

## Aterramento do player

- `PlayerLive.mount` faz preflight/autorização e resolve a URL por provider em
  `PlayerHelpers.resolve_stream_url/5`.
- `PlayerComponents.video_player/1` usa `VideoPlayer` para fluxos normais. Um
  provider `:embed` usa o componente `embed_player/1`, com iframe e hook
  `EmbedPlayer`, em vez do elemento `<video>`.
- `progress_update` continua gravando `Library.update_watch_progress`.
- As páginas de detalhes de filme/episódio já têm source-pickers para cópias do
  catálogo. Os embeds entram nesses pickers como escolhas manuais adicionais.

## Decisão sobre failover automático

- `PlayerHelpers.failover_sources/3` permanece exclusivamente para cópias de
  catálogo; **nenhum candidato embed é anexado** a essa lista.
- `PlayerHelpers.embed_sources/2` é uma função separada usada pelos pickers.
- `source_failover_enabled` é `false` no player standalone e no Watch Party.
- Um `request_source_failover` legado recebe `source_failover_unavailable` com
  orientação para escolher manualmente; o servidor não chama
  `PlayerSourceFailover.next/5` nesse fluxo.
- Conteúdo morto não salta para outra cópia no mount. Probe lento espera no
  mesmo provider; probe falho não provoca seleção de outro provider.
- Erros BingeAPI/Viduki abrem a mensagem de erro do iframe e a orientação para
  voltar aos detalhes. Não existe transição automática BingeAPI → Viduki.

## URLs e identificadores

### BingeAPI (`bingeapi.st`)

- Filme: `https://bingeapi.st/embed/movie/{tmdb_or_imdb_id}`
- Episódio: `https://bingeapi.st/embed/tv/{series_id}/{season}/{episode}`
- `allow="autoplay; fullscreen; picture-in-picture; encrypted-media"` e sem
  `sandbox` (o player quebra com sandbox).
- Eventos: `{source: "bingeapi_player", event, info}`. `time` só gera
  `progress_update` depois que `duration` for conhecido.
- Comando de retomada: `{source: "bingeapi_player_command", command: "seek",
  value: seconds}` enviado somente à origem BingeAPI quando `start_at` existir.

### Viduki (`www.viduki.net`)

- Engine `/1`.
- Filme: `https://www.viduki.net/1/movie/{tmdb_or_imdb_id}`
- Episódio: `https://www.viduki.net/1/tv/{series_id}/{season}/{episode}`.
  Confirmado em 2026-12-22: a documentação oficial descreve TMDB/IMDb e os
  eventos; `GET/HEAD /1/tv/1399/1/1` respondeu 200 com a rota dinâmica de
  temporada/episódio.
- Aceita somente `e.origin === "https://www.viduki.net"` e a janela do iframe.
- `MEDIA_DATA` seleciona o filme atual ou `show_progress.s<season>e<episode>`;
  progresso agregado de outra mídia/episódio nunca é gravado.
- `viduki:all-servers-failed` apresenta erro e orientação manual, sem failover.

Para episódios, o ID externo é o `tmdb_id` da **série**, não o `tmdb_id` do
episódio. TMDB tem prioridade; IMDb é fallback quando disponível no contexto.
Temporada/episódio devem ser inteiros positivos. URLs resultantes precisam ser
HTTPS, sem userinfo, e pertencer à origin configurada.

## Provider e configuração

- Uma linha `providers` por serviço: `provider_type: :embed`, `is_system: true`,
  `visibility: :global`, sem catálogo, credenciais ou sync.
- Migration expande o check constraint, cria unicidade parcial por URL e insere
  BingeAPI/Viduki com rollback protegido contra exclusão silenciosa.
- `Streamix.Iptv.EmbedProvider` faz bootstrap/listagem atrás da boundary
  `Streamix.Providers`.
- `config/runtime.exs` mantém `EMBED_ENABLED` e a lista ordenada de templates;
  testes não herdam ativação. `StreamixWeb.Catalog.EmbedUrls` apenas monta e
  valida URLs a partir da definição do provider.
- Não há worker de sync nem contexto `Streamix.Embed` pesado.

## Seleção manual

- Filme: o picker acrescenta `embed:bingeapi` e `embed:viduki` após as cópias
  do catálogo.
- Episódio: o picker concatena `embed_sources/2` às opções de catálogo; a lista
  legada de failover não é alterada.
- Escolher um embed abre `/watch/<type>/<id>?source=embed:<slug>`.
- O mount não confia no parâmetro: `find_embed_source/3` recalcula as opções
  ativas, valida o ID externo e `handle_loaded_content` reaplica o gate de
  assinatura/permissão antes de montar o iframe.
- Um parâmetro desconhecido/desativado mantém a fonte original; `station` nunca
  aceita seleção embed.

## StreamToken e CSP

A exceção aprovada é limitada a iframe público por TMDB/IMDb. Não há
StreamToken porque não há credencial nem upstream privado na URL. Nunca usar
esse caminho para Xtream, Animezey, Embedplay, torrent, URL com userinfo ou
qualquer conteúdo credenciado.

`CSPNonce` restringe `frame-src` a `'self'`, `https://bingeapi.st` e
`https://www.viduki.net`. A exceção fica em
`docs/embed-iframe-playback.md` e na nota de `AGENTS.md`.

## Testes e gates

- `EmbedUrls`: TMDB/IMDb, filme/episódio, IDs inválidos, origins/templates.
- Componente: iframe, allowlist de atributos, ausência de sandbox e de `video`.
- LiveView: opções manuais, escolha por slug, autorização e nenhuma troca após
  `request_source_failover`.
- JS: ambos protocolos, origem/janela, pareamento tempo/duração, seleção do
  episódio, progresso, erros sem failover e teardown.
- Gates: `mix precommit`, `mix dialyzer`,
  `bash scripts/check-migration-safety.sh`, `cd assets && npm run lint && npm
  test`; OpenAPI também será gerado/lintado porque o enum público de provider
  passa a incluir `embed`.

## Riscos e limites

- Hosts de embed podem mudar; templates e CSP precisam ser atualizados juntos.
- O provider terceiro controla o conteúdo do iframe. Não se adiciona `sandbox`
  porque quebra o BingeAPI; a mitigação é allowlist restrita e ausência de
  credenciais/dados sensíveis na URL.
- Não há QoE de bytes nem controle StreamToken dentro do iframe. A cobrança e a
  autorização continuam no mount e `progress_update` usa os eventos públicos.
- Watch Party não ganha embeds neste MVP: seu estado persiste somente conteúdo
  do catálogo, e seu failover automático também fica desativado.
