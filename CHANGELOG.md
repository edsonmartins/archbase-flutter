# Changelog

## 0.9.1 — renovação que falha não trava as chamadas nem derruba a sessão à toa

### Corrigido
- **Chamadas paradas para sempre quando o refresh falhava.** Vários 401 juntos esperavam o mesmo `Future`, que terminava em erro. O Dio 5.10.0 roda o interceptor de cada chamada numa zona de erro própria, e o erro não atravessa zonas: só a chamada que começou a renovação terminava. O `Future` compartilhado agora nunca termina em erro, e cada chamada termina com o próprio 401. (O Dio 5.11.0 também corrigiu o lado dele; a correção aqui vale para qualquer versão.)
- **Logout só quando o servidor nega a renovação.** Rede caída, timeout, 429, 5xx ou resposta 200 sem token durante o refresh chamavam `onAuthFailure` e deslogavam. Agora só a recusa chama: `AuthException` (ex.: `RefreshFailedException`) ou resposta 400, 401 ou 403. Nos demais casos a sessão continua, e o próximo 401 tenta de novo.
- **`onAuthFailure` uma vez por renovação negada**, não uma por chamada da rajada. Se ele lançar, a chamada termina mesmo assim.
- Um callback de refresh que lança de forma síncrona deixava o interceptor travado para todas as chamadas seguintes.

### Alterado
- **`performRefresh`/`refreshSession` que lançam exceção genérica não deslogam mais.** Quem faz `throw Exception(...)` quando o backend nega deve lançar `RefreshFailedException`. E quem converte qualquer erro em `RefreshFailedException` deve deixar passar os de rede e 5xx.
- **`ArchbaseIdpTokenProvider.refresh`**: `null` é recusa (a sessão cai); exceção é falha passageira (a sessão continua). Quem copiou o exemplo do README com `flutter_appauth` precisa devolver `null` em `invalid_grant` — ver o exemplo atualizado.

### Adicionado
- `ArchbaseAuthInterceptor.isRefreshDenied(error)`, a regra acima.

## 0.9.0 — contrato do archbase-security 4.x

### Corrigido
- **Erros do archbase-error-handling.** `ApiFieldError` lia `field`/`propertyPath`, mas o backend manda `property`: o nome do campo chegava vazio. Agora lê `property` primeiro (e `rejectedValue`); `globalErrors` vira `ApiException.globalErrors`/`ApiResponse.globalErrors` (`ApiGlobalError`). O código passa a vir de `code` ou, nas recusas do login (`{error, message}`), de `error` — só quando tem forma de código (`TENANT_SELECTION_REQUIRED`), não o `"Bad Request"` do corpo padrão do Spring.
- **429 tem exceção própria.** `TooManyRequestsException` (subclasse de `ApiException`) com `retryAfterSeconds`, lido do corpo ou do header `Retry-After`; `ApiResponse.retryAfterSeconds` e `orThrow()` acompanham.
- **`expires_in` do backend.** `ArchbaseTokenSet.fromJson` lia só `expiresIn`/`expiresAt` e a validade se perdia. O archbase-security manda `expires_in` como **instante absoluto em epoch-milissegundos**; o número agora é interpretado pela magnitude: `>= 10^11` epoch-ms, `>= 10^9` epoch-s, menor é duração em segundos (OAuth 2.0). `expires_at` também é aceito.
- **Rotas padrão de `ArchbaseConfig`.** `refreshEndpoint` apontava para `/auth/refresh`, que não existe. Os padrões passam a ser os do backend: `/api/v1/auth/login`, `/api/v1/auth/refresh-token` (corpo `{token}`), `/api/v1/auth/logout`. `publicPaths` troca `/auth/forgot` (inexistente) pelas rotas anônimas reais — `ArchbaseConfig.archbaseSecurityPublicPaths`: login, authenticate, mfa/verify, refresh-token, tenants, sendResetPasswordEmail, resetPassword, register, oidc/exchange. O logout fica fora: precisa do `Authorization`.
- **Repetição depois do refresh pelo adapter atual.** O `ArchbaseApiClient` passava ao interceptor o adapter do momento do init; trocar `raw.httpClientAdapter` depois (pinning, mock, teste) fazia a repetição sair por outro transporte.

### Alterado
- **`ArchbaseAuthService.performRemoteLogout` chama o backend.** O padrão era não fazer nada, e o refresh token continuava válido no servidor depois do logout. Agora faz `POST` em `logoutEndpoint` com o `Authorization` da sessão e `extra['__noAuthRetry'] = true`; a falha continua ignorada. Quem não tem esse endpoint sobrescreve com corpo vazio.
- **Rotas e `publicPaths` padrão mudaram** (item acima). App com outras rotas passa as suas em `ArchbaseConfig`.
- `AccountLockedException` aceita `message` e expõe `retryAfter`.

### Adicionado
- **`ArchbaseSecurityAuthService<U>`** — `ArchbaseAuthService` pronto para o archbase-security: login (`username` ou `email`, `tenantId`, `context`), refresh com `{token}` e logout padrão. Recusas tipadas: 401 → `InvalidCredentialsException`, 429 → `AccountLockedException`, `CREDENTIALS_EXPIRED` → `CredentialsExpiredException` (nova).
- O demo usa o `ArchbaseSecurityAuthService`, e o mock responde nas rotas e no formato do backend real.
- **MFA.** Com segundo fator, o login responde `mfa_required` + `challenge_token`: `ArchbaseSecurityAuthService.login` lança `MfaRequiredException` e guarda o desafio em `pendingMfa` (só em memória — nunca como token de sessão); `verifyMfa(code)` faz `POST /api/v1/auth/mfa/verify` `{challengeToken, code}` e abre a sessão. Código errado mantém o desafio; `cancelMfa()` o descarta.
- **Seleção de tenant.** `tenantId` nas credenciais vai no corpo do login. `TENANT_SELECTION_REQUIRED` vira `TenantSelectionRequiredException` já com as opções de `GET /api/v1/auth/tenants?email=` (`ArchbaseTenantOption`); `fetchTenants(email)` fica público.
- **Senha.** `changePassword(...)` (`PATCH /api/v1/user`, mensagem do 400 em `ApiException`), `sendResetPasswordEmail(email)` e `resetPassword(email:, code:, newPassword:)` nas rotas reais. `ArchbaseSecurityRoutes` concentra essas rotas.
- **IdP externo — `ArchbaseOidcAuthService<U>`.** Troca o access token do IdP por sessão local (`POST /api/v1/auth/oidc/exchange`). A sessão não tem refresh token: no 401 o interceptor chama `refreshSession()`, que pede um token novo ao IdP e troca de novo. O cliente OIDC é do app, via `ArchbaseIdpTokenProvider` (`signIn`/`refresh`; README mostra com `flutter_appauth`, que **não** vira dependência). `logoutWithIdp()` faz o logout do core e `POST /api/v1/auth/oidc/logout` com o token do IdP, e devolve `end_session_endpoint` e `id_token` para o app encerrar a sessão no IdP. O login limpa o refresh token de sessão anterior (`ArchbaseTokenHolder.save` mantém o antigo quando vem `null`).
- **`ArchbaseAuthService.establishSession` e `refreshSession`** (protegidos) — o fim do login e a renovação no 401, sobrescrevíveis por fluxos de mais de um passo ou sem refresh token.
- **`extra['__keepAuthorization']`** — o `ArchbaseAuthInterceptor` mantém o `Authorization` posto na própria requisição em vez de trocá-lo pelo token da sessão.

## 0.8.3 — falta de permissão não desloga, e o tenant segue o token

### Corrigido
- **`ArchbaseAuthInterceptor` desligava a sessão a cada 403 de permissão.** Num 403, o interceptor fazia refresh e repetia a chamada; se a repetição voltasse com erro, o mesmo `catch` da falha do refresh chamava `onAuthFailure` (logout). Desde o archbase-security 3.5.1 a negação de `@HasPermission` responde 403 `ACCESS_DENIED` (antes, 500), e toda tela sem permissão mandava o usuário para o login. Agora:
  - 403 com código de autorização (`ACCESS_DENIED`, `COMPANY_NOT_ALLOWED`, `TENANT_MISMATCH`, `TENANT_REQUIRED`; lido de `code` ou `error`) propaga direto, sem refresh;
  - só a falha do **refresh** chama `onAuthFailure`; se a repetição falhar, o erro dela propaga e a sessão continua.
- **`X-TENANT-ID` segue o tenant do token.** O header saía sempre com `ArchbaseConfig.tenantId`. Quem entrava em outro tenant (o login do backend 4.x aceita `tenantId` no corpo) mandava o tenant antigo, o backend recusava com 403 por divergência e, pelo item acima, o usuário era deslogado. O header passa a sair do claim `tenantId` do access token; sem token (login) ou com token sem o claim, vale `ArchbaseConfig.tenantId`. Um `X-TENANT-ID` posto na própria requisição prevalece, e a repetição depois do refresh usa o tenant do token novo.

### Adicionado
- **`ArchbaseAuthInterceptor.retryAdapter`** — adapter da repetição depois do refresh. O `ArchbaseApiClient` passa o do próprio cliente; antes a repetição saía sempre pelo adapter padrão do Dio.
- **`ArchbaseAuthInterceptor.tenantOfToken`** e **`authorizationErrorCodes`**, públicos.

## 0.8.2 — token lido da memória, não do armazenamento seguro a cada requisição

### Corrigido
- **`ArchbaseStorageService.readSecure`** — a leitura passa a ficar em memória por chave. O `ArchbaseAuthInterceptor` lê o token em toda requisição, e cada ida ao keystore do Android custava ~0,2 s em fila: uma tela com 8 chamadas esperava o armazenamento 8 vezes. Leituras simultâneas esperam a mesma ida; `writeSecure`, `removeSecure` e `clearSecure` atualizam a memória; leitura que falha não fica guardada. Valor gravado no armazenamento seguro **por fora** deste serviço só é visto depois de o app reabrir.

## 0.8.1 — leitor de código legível em tela cheia

### Corrigido
- **`ArchbaseBarcodeScanner`** — a dica de enquadramento passa a descontar a barra de navegação do sistema (não fica mais escondida atrás dela em telas de borda a borda), e o título e os ícones da barra superior saem brancos sobre a câmera, sem herdar as cores do `appBarTheme` do `ArchbaseTheme` (PR #4).

## 0.8.0 — token de API sem Bearer, tema derivado da paleta e robustez de auth

### Adicionado
- **`ArchbaseConfig.authorizationScheme`** — esquema do header `Authorization`.
  `'Bearer'` (padrão) mantém `Bearer <token>`; string vazia envia o token puro,
  formato que o archbase-security usa para tokens de API (UUID), já que reserva
  `Bearer` para JWT.
- **`ApiResponse.code` e `ApiResponse.errorData`** — código de erro de negócio
  (`error.code` ou `code` na raiz) e corpo bruto da resposta de erro, propagados
  pelo `ArchbaseApiClient` e por `orThrow()`/`map()`.
- **`ArchbaseTheme.light/dark(cardElevation:)`** — elevação dos cards; com `0`
  o card ganha borda fina (`borderColor`) para se destacar do fundo.
- **`ArchbaseThemeController(defaultMode:)`** — tema usado enquanto o usuário
  não escolhe um (antes era sempre o do sistema).
- **`JsonParse.date`** aceita `dd/MM/yyyy`, `dd/MM/yyyy HH:mm` e
  `dd/MM/yyyy HH:mm:ss`, além de ISO.
- **`ArchbaseStorageService`** usa o keychain clássico no macOS
  (`MacOsOptions(useDataProtectionKeyChain: false)`): o keychain "data
  protection" exige o entitlement `keychain-access-groups` e falha em builds
  assinados localmente.

### Corrigido
- **Loop de logout**: `logout()` é reentrante-seguro e a falha de autenticação
  (401/403 sem refresh) derruba só a sessão local, sem chamar o logout remoto
  (que falhava com o mesmo 401/403 e disparava outro logout, indefinidamente).
- **Erros HTTP no log**: o `ArchbaseErrorInterceptor` rejeitava a cadeia antes
  do `ArchbaseLoggingInterceptor`; a ordem foi invertida e o `✕ <status>`
  passa a aparecer. `extra['__noAuthRetry'] = true` desliga o refresh/logout
  automático para uma chamada específica.
- **Envelope `{"error": {...}}`**: o interceptor de erros lê `message`, `code`,
  `path` e `errors` também quando vêm aninhados em `error`.
- **`ColorScheme` do tema**: `primaryContainer`, `surfaceContainer*`, `outline`
  e `outlineVariant` derivam da paleta (`ArchbaseColors`) nos dois temas; antes
  o Material 3 aplicava o cinza arroxeado padrão em balões, barras e chips.
- **`ArchbaseButton` em loading**: o spinner usa a cor primária nas variantes
  `secondary`/`ghost` (antes era branco, invisível em fundo claro).
- **`ArchbaseEmptyState`** rola quando falta altura (teclado aberto) em vez de
  estourar o layout.

## 0.7.1 — compatibilidade Firebase 11

### Mudou
- `mobile_scanner` ^5.2.3 → ^6.0.0 (GoogleMLKit 7 / GoogleDataTransport 10, resolve conflito de pods com firebase_messaging 15.x)


## 0.7.0 — integridade de mutação (coalescência + escrita atômica)

### Adicionado
- **`ArchbaseSyncEngine.save(coalesce: true)`** — coalescência local por
  `(type, aggregateId)`, opt-in (default `false`). Desacopla a chave de
  coalescência (estável) do `operationId` (id de mutação, único por envio):
  - enquanto a op está pendente, uma nova edição do mesmo `(type, aggregateId)`
    **substitui o payload** da op ainda não enviada (preserva a posição na fila
    e reusa o id, que nunca saiu do device);
  - depois do ACK (op removida), a próxima edição vira uma op **nova com UUID**,
    então o servidor não a devolve como `SKIPPED` por reuso de id.
  - Elimina a perda silenciosa do anti-padrão de `operationId` estável
    `TYPE:aggregateId` (edições descartadas após o primeiro envio).
- **`ArchbaseAtomicWriteStore`** — capacidade OPCIONAL do store: grava a
  entidade otimista e a operação de outbox na **mesma transação**. O motor a
  usa quando o store implementa (o `ArchbaseSqfliteStore` implementa); senão,
  cai no modo sequencial. Evita o estado inconsistente (entidade pendente sem
  op, ou registro removido antes do delete entrar na fila) após um crash.

### Notas
- Tudo aditivo/opt-in: atualizar de 0.6.x não muda o comportamento de quem já
  usa o motor. Nenhuma migração de schema (a coalescência usa as colunas
  `type`/`aggregate_id` já existentes).
- Implementações próprias de `ArchbaseLocalStore` seguem válidas sem mudança;
  para ganhar a escrita atômica, basta também implementar
  `ArchbaseAtomicWriteStore`.

## 0.6.2 — coalescing anti-ghost + resgate de dead-letter

### Adicionado
- **Coalescing delete↔upsert (anti-ghost)** no motor:
  `ArchbaseSyncEngine.save(..., supersedeAggregate: true)` cancela todas as
  operações do mesmo agregado — abertas **e terminais** (`exhausted`/`rejected`/
  `conflict`) — antes de enfileirar a nova. Elimina o "registro que ressuscita":
  um DELETE não deixa para trás um UPSERT no dead-letter que seria recriado depois.
- **Resgate de dead-letter (opt-in)** via `maxRescuesPerOperation` (default `0` =
  desligado). Quando `> 0`, o `drain()` promove operações `exhausted` de volta a
  `pending` até este teto por operação — destrava a fila quando o erro terminal
  pode ter sido resolvido no servidor (ex.: a dependência voltou a existir), sem
  virar retry infinito. Contador em memória (por sessão). Também exposto como
  `ArchbaseSyncEngine.rescueExhausted()` para chamada manual.

### Notas
- Ambos são **aditivos e opt-in** (defaults preservam o comportamento anterior):
  atualizar de 0.6.1 não exige nenhuma mudança em quem já usa o motor.

## 0.6.1 — resiliência de sync

### Adicionado
- **Reconciliação por transação** no motor: `ArchbaseSyncEngine.reconcilePendentes()`
  pergunta ao servidor (via `ArchbaseSyncSender.queryStatus`) quais das operações
  ainda não confirmadas (pending/sending/failed/blocked/exhausted) já foram
  processadas e fecha essas — marca a entidade `sincronizado` e remove a op.
  Resolve o caso "o servidor deu commit mas o cliente perdeu o response"
  (inclusive ops que esgotaram o retry). Read-only, por transação individual.
- `ArchbaseSyncSender.queryStatus(operationIds)` + `ArchbaseSyncStatusResponse`
  (contrato do endpoint `POST /api/v1/sync/operations/status`).
- `ArchbaseSyncEngine.failedOperations()` — expõe as ops em erro terminal
  (conflict/exhausted/rejected) com `lastError`, para o app listar com o motivo.

### Notas
- Implementadores de `ArchbaseSyncSender` agora precisam do método `queryStatus`
  (mudança de contrato).

## 0.6.0 — motor offline-first (`archbase_offline`)

### Adicionado
- Módulo **offline-first** reutilizável em `lib/src/offline/` (barrel `archbase_offline.dart`):
  - `ArchbaseSyncEngine` — outbox + drain single-flight, backoff exponencial + jitter,
    `dependsOn` que BLOQUEIA, dead-letter (`exhausted`) com retry manual, gating de binário,
    snapshot reativo para badges e hook de reconciliação.
  - `ArchbaseSyncable` / `ArchbaseSyncState` — contrato de entidade sincronizável
    (id UUID cliente, syncState, clientUpdatedAt, serverVersion, deletedAt).
  - `ArchbaseSqfliteStore` (implementa `ArchbaseLocalStore`) — store local em single-table
    JSON + outbox, `watch<T>()` reativo, opener injetável para SQLCipher; registro por
    `ArchbaseEntityCodec` (sem codegen).
  - Protocolo em lote (`archbase_sync_protocol.dart`): `ArchbaseSyncSender` (porta),
    serialização de operações e parsing de ACKs (PROCESSED/SKIPPED/CONFLICT/BLOCKED/
    REJECTED/FAILED) — casa com `POST /api/v1/sync/operations` do `archbase-offline-sync`.
  - `ArchbaseBinaryUploader` (porta) para upload de binários em canal separado, com gating.
- ADR-0001 (motor offline-first) + design do contrato do módulo em `docs/`.

## 0.5.3 — corrige URL de docs

### Mudou
- `documentation:` no pubspec aponta para o URL real do site
  (`/archbase-flutter-docs/` — o repo de docs é separado da lib)
- Adapters (`_riverpod`, `_getx`) também atualizados — agora dependem
  de `archbase_flutter: ^0.5.3` e o documentation URL correto

## 0.5.2 — metadata para pub.dev

### Mudou
- `pubspec.yaml`: description trimada para 180 chars (limite recomendado
  pelo pana), adicionados `issue_tracker`, `documentation` e `topics`
  (`framework`, `ui`, `offline`, `material-design`, `scaffolding`)

### Adicionado
- Site oficial de documentação em
  https://edsonmartins.github.io/archbase-flutter-docs/ (Docusaurus 3 +
  pt-BR/en, repo: `archbase-flutter-docs`)

## 0.5.1 — iOS no Maestro Cloud

### Adicionado
- Job `cloud-ios` em `.github/workflows/maestro-cloud.yml`, rodando
  em `macos-latest`: build do `.app` para iOS Simulator (sem
  assinatura), zip e upload via `action-maestro-cloud`
- Os 4 flows agora usam `appId: ${APP_ID}` para servir Android e iOS
  (bundle id difere — iOS não permite `_`)
- Job Android antigo renomeado para `cloud-android` (clareza)
- Cada job passa o `APP_ID` certo via `env:` no action

### Mudou
- `demo/.maestro/config.yaml` e os 4 flows: `appId` parametrizado
- `demo/.maestro/README.md`: documenta `export APP_ID=...` para
  rodar localmente

### Roadmap restante
- Bricks Mason equivalentes ao CLI Dart (interativo) — opcional

## 0.5.0 — CLI generator

### Adicionado
- CLI Dart `archbase` (`bin/archbase.dart`), exposto via `executables:`
  e invocável por `dart run archbase_flutter:archbase`
- Comando `feature <nome>`: gera scaffold completo de uma feature CRUD
  (model + repository + controller + 3 telas), com nomes derivados em
  snake/Pascal/camel/human automaticamente
- Helpers `Casing` (snake, kebab, camel, pascal, human) reutilizáveis
- Suporte a `--root`, `--endpoint`, `--force`

### Dependências
- `args: ^2.5.0` (parser do CLI)
- `path: ^1.9.0` (manipulação de paths)

### Testes
- +12 testes (Casing + FeatureScaffold em diretório temp) → 296 totais

## 0.4.4 — Maestro Cloud no CI

### Adicionado
- Workflow `.github/workflows/maestro-cloud.yml` que constrói o APK do
  demo e roda os 4 flows Maestro em devices reais via Maestro Cloud.
- Triggers: `push` para `main` quando `demo/**` muda, e
  `workflow_dispatch` manual. Workflow separado do CI principal para
  isolar o custo (Maestro Cloud é pago por minuto).
- Gate em secret: se `MAESTRO_CLOUD_API_KEY` não estiver configurado,
  o job termina como "skipped" sem falhar (forks-friendly).
- Docs no `demo/.maestro/README.md` explicando como gerar a API key e
  adicionar o secret no GitHub.
- Badge do workflow no README principal.

## 0.4.3 — cobertura de media (parcial)

### Testes
- +6 testes para `ArchbaseSwipeToConfirm` (rendering, ícone, cor) e
  `ArchbaseSignaturePad` (placeholder, labels custom, confirmar vazio)
- Total: 278 → 284. Gestos de swipe complexos ficam por conta do E2E
  Maestro (`tester.drag` é frágil quando o GestureDetector se move junto)

## 0.4.2 — cobertura de screens

### Testes
- +29 testes nas screens templates: `ArchbaseIntroScreen`,
  `ArchbaseDetailScreen` (modo seções + modo abas),
  `ArchbaseCrudFormScreen` (validate, submit, delete, discard guard),
  `ArchbaseSettingsScreen` (theme toggle, contraste, logout),
  `ArchbaseSplashScreen` (bootstrap, onReady, onError, minimumDisplay)
- Total: 249 → 278 testes. Cobertura de screens públicas em 100%.

## 0.4.1 — cobertura de testes

### Testes
- +47 testes (dialogs, display, shimmer, dropdown, search, country
  picker, layout, sticky header, clippers) → 249 totais
- Cobertura de widgets públicos sobe para ~85% (ainda faltam apenas
  os widgets que dependem de plugins nativos — media/scanner/audio)

## 0.4.0 — charts + i18n

### Adicionado

**Charts** (wrappers opinados sobre `fl_chart`)
- `ArchbaseLineChart` — múltiplas séries, eixos auto, tooltip, legend
- `ArchbasePieChart` — slices nomeados, donut com center text, animação
- `ArchbaseBarChart` — barras agrupadas com labels de eixo X
- `ArchbaseAreaChart` — line com fill
- Compartilham `ArchbaseChartSeries`, `ArchbaseChartPoint`, `ArchbaseChartSlice` e `ArchbaseChartLegend`
- Cores automáticas da `ArchbaseColors.chartPalette` quando não informadas

**i18n**
- `ArchbaseLocalizations` (abstract) — bundle com todos os strings da lib (~80 chaves: validators, botões, dialogs, erros HTTP, login, settings, sync banner)
- `ArchbaseLocalizationsPtBr` — implementação default
- `ArchbaseLocalizationsEnUs` — implementação de referência
- `ArchbaseLocalizations.set(...)` para override global
- `ArchbaseLocalizationsScope` (InheritedWidget) para override por subárvore
- `ArchbaseLocalizations.of(context)` resolve scope → global
- Validators e `ArchbaseErrorInterceptor` agora consultam o bundle ativo

### Testes
- +16 testes (charts + i18n) → 202 totais

## 0.3.0 — state management adapters

Sub-pacotes opcionais em `packages/` para ergonomia em um state mgmt
específico. A lib mãe continua agnóstica.

### Adicionado

**`archbase_flutter_riverpod`** (`packages/archbase_flutter_riverpod/`)
- 7 providers para os singletons (`archbaseApiProvider`, etc.)
- 5 stream providers reativos (`archbaseIsAuthenticatedProvider`,
  `archbaseCurrentUserProvider`, `archbaseIsConnectedProvider`,
  `archbaseConnectionTypeProvider`, `archbaseSyncStatusProvider`)
- `ArchbaseRiverpodNotifier<TState>` — `StateNotifier` com `guard()`

**`archbase_flutter_getx`** (`packages/archbase_flutter_getx/`)
- `ArchbaseGetBindings` — registra services no Get container
- `ArchbaseGetController` — `GetxController` base com `guard()`
  (`RxBool isLoading`, `RxnString error`)
- Extension `ValueListenable<T>.asRx()` + `BridgedRx<T>` para usar
  os `ValueNotifier`s da lib com `Obx`

### CI
- 2 jobs novos: `adapter-riverpod`, `adapter-getx` (paralelos ao demo)

## 0.2.0 — anteros migration

Portagem de componentes selecionados da `anterosflutter` (lib antiga). Tudo
foi reescrito para Material 3, sem RxDart/Flare e mantendo o estilo
agnóstico de state management.

### Adicionado

**Validators**
- `cnh`, `plateBr`, `ageMin`, `url`, `creditCard`, `equal`, `notEqual`,
  `pattern`, `numericBetween`

**Formatters / máscaras**
- `ArchbaseMaskFormatter.cnh`, `creditCard`
- `ArchbasePlateFormatter` (uppercase + alphanumeric, 7 chars)

**Forms (sistema declarativo)**
- `ArchbaseForm` + `ArchbaseFormController` (gerencia valores e erros sem
  amarrar a state mgmt externo)
- `ArchbaseFormTextField` integrado ao controller via `name:`
- Campos especializados: `ArchbaseFormCpfField`, `CnpjField`, `CnhField`,
  `PlateField`, `PhoneBrField`, `EmailField`, `CepField`, `BirthDateField`

**Widgets — display**
- `ArchbaseTextAvatar` (iniciais com cor determinística por hash de texto)
- `ArchbaseAvatarStack` (avatares sobrepostos com `+N`)
- `ArchbaseGlassContainer` (glass morphism com BackdropFilter)
- `ArchbaseCarousel` (paginação, autoplay, loop infinito)
- `ArchbaseBadgeAdv` (badge posicional sobre um child)

**Widgets — layout**
- `ArchbaseDraggableHome` (header colapsável, sem RxDart)
- `ArchbaseFloatingNavBar` (bottom nav flutuante com label inline)

**Widgets — structural**
- `ArchbaseAccordion` (single ou multi-open)
- `ArchbaseStickyHeader` + `ArchbaseStickyHeaderDelegate`
- `ArchbaseTimeline` (vertical com pontos+linha)
- `ArchbaseClippers`: `WaveClipper`, `ArcClipper`, `DiagonalClipper`,
  `ArchbaseClippedHeader`

**Widgets — forms**
- `ArchbaseNumericStepper` (touch spin com -/+)
- `ArchbaseCountryPicker` (~28 países com bandeiras emoji e dial code)

**Screens**
- `ArchbaseIntroScreen` (onboarding paginado)

**Utils**
- `ArchbaseExtensions`: 30+ extensions úteis em String, num, DateTime,
  List, Iterable, Map, BuildContext

### Testes
- 186 testes passando (de 138 → 186, +48 novos)

### Não portado (decisão consciente)
- Wrappers de `flare_flutter` (deprecado)
- TabBar/ListTile/Drawer wrappers (Material atual cobre)
- Componentes que duplicam `flutter_colorpicker`, `cool_alert`
- `phone_number:0.12.0+2` (abandonado) — usar `libphonenumber_plus`
  ou similares se precisar

## 0.1.0 — initial

- Setup do pacote, theme system, services base (Api/Auth/Cache/Connectivity/Storage/OfflineSync/Geolocation/Push/Media)
- Widgets reutilizáveis (Loading, Empty, Input, Button, AppBar, AudioRecorder, SignaturePad, PhotoGallery, BarcodeScanner)
- Templates de tela (Login, Splash, Crud List/Form, Settings)
- Validadores brasileiros (CPF/CNPJ/telefone/email/senha) e formatadores
- Modelos: ApiResponse&lt;T&gt;, PaginatedResponse&lt;T&gt;, BaseDto
