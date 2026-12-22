# Embed providers — notas de implementação

**Status: todos os gates exigidos passaram (`mix precommit`, `mix dialyzer`, migration safety, lint/testes frontend e OpenAPI).**

Branch: `feat/embed-kimi`.

## Escopo final e decisões

- BingeAPI e Viduki são fontes iframe para **filmes e episódios**, nessa ordem, resolvidos por TMDB com fallback para IMDb.
- A atualização mais recente do dono substituiu o fallback automático do briefing inicial: **os embeds entram somente como escolha manual no source-picker**. Não há cadeia Xtream/Animezey → BingeAPI → Viduki nem BingeAPI → Viduki.
- O failover automático anterior também foi desativado para fontes de catálogo, inclusive em Watch Party. Erros de mídia, conteúdo morto e probes falhos/lentos não trocam o provider. Um evento legado `request_source_failover` recebe apenas a orientação para escolher manualmente.
- `PLAN.md` foi reescrito para refletir essa decisão final.

## Implementação

- `provider_type: :embed`, migration com constraint ampliado, índice parcial de unicidade e rows de sistema BingeAPI/Viduki. O rollback recusa estreitar o enum enquanto essas rows existirem; não apaga dados silenciosamente.
- `Streamix.Iptv.EmbedProvider`, atrás de `Streamix.Providers`, faz bootstrap/listagem sem credenciais, catálogo ou sync.
- `config/runtime.exs` contém `EMBED_ENABLED` e os templates ordenados. Testes não herdam ativação.
- `StreamixWeb.Catalog.EmbedUrls` valida IDs, temporada/episódio, HTTPS, userinfo ausente, origin e placeholders. Episódios usam o TMDB/IMDb da **série**, nunca o TMDB do episódio.
- Filme e episódio acrescentam `embed:bingeapi`/`embed:viduki` aos pickers existentes. A escolha abre `?source=embed:<slug>`; o mount recalcula as opções ativas e reaplica autorização em vez de confiar no parâmetro.
- Providers embed ficam fora das listagens genéricas de catálogo e do health report padrão, pois não têm catálogo nem probe Xtream. Continuam disponíveis pelo bootstrap/lista específica e pelo admin.
- `PlayerComponents.embed_player/1` renderiza iframe com `EmbedPlayer`, sem `<video>` e sem `sandbox`. O hook valida origin e `contentWindow`, combina tempo+duração, seleciona o episódio correto no Viduki e envia `progress_update` com throttle.
- Erros BingeAPI/Viduki mostram orientação para escolha manual; o hook nunca emite `request_source_failover`.

## StreamToken e CSP

A exceção aprovada está em `docs/embed-iframe-playback.md` e em `AGENTS.md`. Somente URLs públicas HTTPS, sem credenciais, por TMDB/IMDb podem ignorar StreamToken. O gate de assinatura/permissão continua no mount; nenhum upstream privado ou URL de mídia resolvida é exposto.

`frame-src` ficou restrito a `'self'`, `https://bingeapi.st` e `https://www.viduki.net`. O iframe não usa `sandbox` porque isso quebra o player BingeAPI.

## Validação executada

| Gate | Resultado |
| --- | --- |
| `mix precommit` | **2278 testes passaram** (9 doctests + 2269 testes), 28 excluídos; compile warnings-as-errors, format e Credo verdes; cobertura total 74,26%. |
| `mix dialyzer` | **0 erros**, 0 skips; concluído com sucesso. |
| `bash scripts/check-migration-safety.sh` | Exit 0. Neste worktree o script informou `no comparison SHA; skipping changed-file scan`. A migration contém `# migration-safety: reviewed` e foi executada pela suíte. |
| `cd assets && npm run lint && npm test` | Lint verde; **883 testes passaram**. |
| OpenAPI | Spec gerada com sucesso e Redocly retornou `valid`. Três warnings não relacionados à mudança: resposta 4XX nas rotas de documentação e componente `GenreRef` sem uso. |
| Endpoints públicos | HTTP 200 para BingeAPI filme/episódio e Viduki filme/episódio usando os formatos implementados. |
| Testes focados | URLs, bootstrap, CSP, componente, pickers, montagem manual, probes, health e catálogo passaram; a suíte completa confirmou o resultado final. |

## Limites e riscos

- Não foi feito smoke de reprodução real em browser nem captura dos postMessages ao vivo. Os contratos foram validados com testes Node/ExUnit, documentação oficial e respostas HTTP 200; HTTP 200 não prova que a mídia toca.
- O documento de terceiros executa no iframe sem sandbox e Viduki pode exibir anúncios. O provider externo vê IP e o ID público TMDB/IMDb solicitado, mas não recebe credenciais ou tokens Streamix.
- Hosts de embed podem mudar. Templates, CSP e a allowlist JavaScript precisam ser alterados juntos.
- Progresso depende dos eventos do provider e é best-effort; não há QoE de bytes nem autorização StreamToken dentro do documento externo.
- Watch Party não recebe embeds neste MVP: seu estado persiste somente conteúdo de catálogo. O failover automático da sala também está desativado.
