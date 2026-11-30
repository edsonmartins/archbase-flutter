# Archbase Flutter

[![pub.dev](https://img.shields.io/pub/v/archbase_flutter.svg?label=archbase_flutter&logo=dart)](https://pub.dev/packages/archbase_flutter)
[![pub.dev riverpod](https://img.shields.io/pub/v/archbase_flutter_riverpod.svg?label=archbase_flutter_riverpod&logo=dart)](https://pub.dev/packages/archbase_flutter_riverpod)
[![pub.dev getx](https://img.shields.io/pub/v/archbase_flutter_getx.svg?label=archbase_flutter_getx&logo=dart)](https://pub.dev/packages/archbase_flutter_getx)

[![CI](https://github.com/edsonmartins/archbase-flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/edsonmartins/archbase-flutter/actions/workflows/ci.yml)
[![Maestro Cloud](https://github.com/edsonmartins/archbase-flutter/actions/workflows/maestro-cloud.yml/badge.svg)](https://github.com/edsonmartins/archbase-flutter/actions/workflows/maestro-cloud.yml)
[![Docs](https://img.shields.io/badge/docs-edsonmartins.github.io-2196F3?logo=read-the-docs)](https://edsonmartins.github.io/archbase-flutter-docs/)
[![Flutter](https://img.shields.io/badge/Flutter-3.22%2B-02569B?logo=flutter)](https://flutter.dev)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

Framework Flutter da família **Archbase** (junto com `archbase-react` e o backend Java). Reúne os padrões que se repetiam nos apps internos (gestor-rq, de-olho-na-obra, vendax-promoter): client HTTP, autenticação, cache offline-first, geolocalização, push notifications, captura de mídia, theme system e widgets/templates de tela prontos.

## Princípios

- **Agnóstico de state management** — as classes base usam `ChangeNotifier` / `ValueNotifier` / `Stream` do próprio Flutter. Funciona com Riverpod, GetX, Provider ou Bloc sem amarração.
- **Offline-first** — `Hive` para cache, fila de sincronização com retry em backoff exponencial.
- **Brasileiro por padrão** — validadores de CPF/CNPJ, máscaras, formatadores de data/moeda em pt-BR.
- **Material 3 + responsivo** — theme light/dark com tokens semânticos, integração com `flutter_screenutil`.

## Instalação

```yaml
dependencies:
  archbase_flutter: ^0.5.3
```

Ou:

```bash
flutter pub add archbase_flutter
```

Adapters (escolha um, opcional):

```yaml
dependencies:
  archbase_flutter_riverpod: ^0.2.0  # OU
  archbase_flutter_getx: ^0.2.0
```

## Bootstrap

Em `main.dart`:

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await ArchbaseBootstrap.init(
    config: const ArchbaseConfig(
      appName: 'Meu App',
      appVersion: '1.0.0',
      currentEnv: ArchbaseEnv.dev,
      environments: {
        ArchbaseEnv.dev: 'https://api-dev.exemplo.com.br',
        ArchbaseEnv.homolog: 'https://api-homolog.exemplo.com.br',
        ArchbaseEnv.prod: 'https://api.exemplo.com.br',
      },
      tenantId: 'tenant-x', // usado no login; com sessão, vale o tenant do token
    ),
  );

  // Plug do AuthService customizado:
  final auth = MeuAuthService(
    apiClient: ArchbaseBootstrap.api,
    tokens: ArchbaseTokenHolder(ArchbaseBootstrap.storage),
  );
  await auth.init();
  ArchbaseBootstrap.setAuthService(auth);

  runApp(const MyApp());
}
```

Após o `init`, ficam disponíveis (sem container DI):

- `ArchbaseBootstrap.api` — `ArchbaseApiClient` (Dio + interceptors)
- `ArchbaseBootstrap.storage` — `ArchbaseStorageService`
- `ArchbaseBootstrap.cache` — `ArchbaseCacheService` (Hive + TTL)
- `ArchbaseBootstrap.connectivity` — `ArchbaseConnectivityService`
- `ArchbaseBootstrap.syncQueue` — `ArchbaseOfflineSyncQueue`
- `ArchbaseBootstrap.auth` — o serviço de auth do app (depois de `setAuthService`)

## Mapa dos módulos

### `core/`
- `ArchbaseConfig`, `ArchbaseEnv`, `ArchbaseStorageKeys`
- Exceções: `ArchbaseException`, `ApiException` (com `fieldErrors`), `AuthException`
- Bases de state: `ArchbaseService` (substitui `init/dispose`), `ArchbaseController<TState>` (com `guard()` que cuida de loading/erro)

### `models/`
- `ApiResponse<T>` — wrapper success/error com `orThrow`, `map`
- `PaginatedResponse<T>` — compatível com Spring Data Pageable, com `appendPage`, `hasMore`
- `BaseDto`, `JsonParse` — parsing tolerante (datas em vários formatos, fallback de chaves)
- `LabeledEnum` mixin — enums com `(value, label, fromString)` em uma só declaração
- `SyncOperation`, `SyncMethod` — modelo da fila offline

### `services/`
- **api** — `ArchbaseApiClient` com `getJson`, `getList`, `getPaged`, `postJson`, `putJson`, `delete`, `upload`. Interceptors de auth (Bearer, `X-TENANT-ID` do claim `tenantId` do token, refresh coordenado em 401; 403 de permissão propaga sem deslogar), logging conciso, normalização de erros
- **auth** — `ArchbaseAuthService<U extends ArchbaseUser>` abstrata (você implementa `performLogin` e `performRefresh` — o resto está pronto). `SimpleArchbaseUser` para casos simples. `ArchbaseTokenHolder` para persistência segura
- **cache** — `ArchbaseCacheService` com TTL, purge automática
- **connectivity** — `ArchbaseConnectivityService` com `isConnected`, tipo de conexão, streams `onConnected/onDisconnected`
- **offline** — `ArchbaseOfflineSyncQueue` com retry, backoff, auto-sync por timer e ao reconectar
- **geolocation** — `ArchbaseGeolocationService` (posição, stream, geocoding reverso, geofence helper)
- **push** — `ArchbasePushNotificationService` (Firebase + flutter_local_notifications, canais, foreground/background)
- **media** — `ArchbaseImageService` (camera/galeria + compressão), `ArchbaseAudioRecorderService` (record + audioplayers)
- **storage** — `ArchbaseStorageService` (SharedPrefs + secure_storage unificados)

### `theme/`
- `ArchbaseColors` — paleta padrão (primary/status/charts/gradient)
- `ArchbaseTheme.light()` / `.dark()` — Material 3 ThemeData, suporte a alto contraste e escala de fonte
- `ArchbaseThemeController` — toggle system/light/dark + acessibilidade, persistido
- Extension `context.archbase` / `context.archbaseColors` / `context.isDarkMode`

### `i18n/`
- `ArchbaseLocalizations` (abstract) — bundle com todos os strings da lib
- `ArchbaseLocalizationsPtBr` (default), `ArchbaseLocalizationsEnUs` (exemplo)
- `ArchbaseLocalizations.set(...)` para override global ou `ArchbaseLocalizationsScope` para subárvore
- Validators e `ArchbaseErrorInterceptor` leem do bundle ativo

### `utils/`
- `ArchbaseValidators` — `required`, `email`, `cpf`, `cnpj`, `cpfOrCnpj`, `phoneBr`, `strongPassword`, `confirm`, `compose`
- `ArchbaseDateFormatter` — `date`, `dateTime`, `time`, `relative` ("Hoje", "Ontem", "Há N dias"), `duration`
- `ArchbaseCurrencyFormatter` — `brl`, `brlCompact`, `decimal`, `percent`, `parseBrl`
- `ArchbasePhoneFormatter` + `ArchbaseMaskFormatter` (`phoneBr`, `cpf`, `cnpj`, `cep`, `dateBr`)
- `Debouncer`, `Throttler`, `JwtUtils`, `UuidUtils`, `ArchbaseResponsive`

### `widgets/`
- **feedback** — `ArchbaseLoading`, `ArchbaseInlineLoading`, `ArchbaseEmptyState`, `ArchbaseErrorView`, `ArchbaseShimmer`/`ArchbaseShimmerList`, `ArchbaseSyncStatusBanner`
- **forms** — `ArchbaseTextField`, `ArchbasePasswordField`, `ArchbaseButton` (4 variantes + loading), `ArchbaseDropdown.forEnum<E>()`, `ArchbaseSearchField` (com debounce), `ArchbaseNumericStepper`, `ArchbaseCountryPicker`
- **layout** — `ArchbaseAppBar`, `ArchbaseScaffold` (banner offline embutido), `ArchbaseSectionHeader`, `ArchbaseCard`, `ArchbaseDraggableHome` (header colapsável), `ArchbaseFloatingNavBar`
- **display** — `ArchbaseTextAvatar` + `ArchbaseAvatarStack`, `ArchbaseGlassContainer` (glass morphism), `ArchbaseCarousel`, `ArchbaseBadgeAdv`
- **structural** — `ArchbaseAccordion`, `ArchbaseStickyHeader`, `ArchbaseTimeline`, clippers (`Wave`, `Arc`, `Diagonal`, `ClippedHeader`)
- **charts** — `ArchbaseLineChart`, `ArchbasePieChart` (donut), `ArchbaseBarChart`, `ArchbaseAreaChart` (wrappers sobre `fl_chart` com cores da paleta do tema)
- **dialogs** — `ArchbaseConfirmDialog.show()`, `ArchbaseAlertDialog.show()` (4 severidades), `ArchbaseBottomSheet.show()`, `ArchbaseToast`
- **media** — `ArchbaseAudioRecorderWidget`, `ArchbaseSignaturePad`, `ArchbasePhotoGallery`, `ArchbaseBarcodeScanner.open()`, `ArchbaseSwipeToConfirm`

### `screens/`
- `ArchbaseLoginScreen` — form com username/password, biometric opcional, dev users, lock por tentativas
- `ArchbaseSplashScreen` — bootstrap async + rota condicional
- `ArchbaseCrudListScreen<T>` — paginação infinita + busca + filtros + empty/error states
- `ArchbaseCrudFormScreen` — form com validação + confirmação de descarte + delete
- `ArchbaseDetailScreen` — abas ou seções verticais
- `ArchbaseSettingsScreen` — tema, fonte, alto contraste, biometria, logout
- `ArchbaseIntroScreen` — onboarding paginado com indicators

### `forms/` (sistema declarativo)
- `ArchbaseForm` + `ArchbaseFormController` — agrega valores e erros sem amarrar a state mgmt externo
- `ArchbaseFormTextField` — TextFormField integrado ao controller via `name:`
- Campos especializados: `ArchbaseFormCpfField`, `CnpjField`, `CnhField`, `PlateField`, `PhoneBrField`, `EmailField`, `CepField`, `BirthDateField`

## Exemplo mínimo

`example/` traz um app de "hello world" da lib (login + CRUD didático).

```bash
cd example
flutter create .          # gera as plataformas (1ª vez)
flutter pub get
flutter run
```

## App demo completo + E2E

`demo/` é um app completo de visitas/promotor que exercita ~80% dos
componentes (offline-first, sync queue, mock backend, theme controller)
e tem **4 flows Maestro** cobrindo login, CRUD, offline e settings.

```bash
cd demo
flutter pub get
flutter run

# em outra aba, rodar os flows E2E
maestro test demo/.maestro/
```

Detalhes: [`demo/README.md`](demo/README.md) e [`demo/.maestro/README.md`](demo/.maestro/README.md).

## Adapters opcionais (state management)

A lib mãe é **agnóstica** de state management. Para quem quer
ergonomia adicional num framework específico:

| Pacote | O que provê |
|---|---|
| [`archbase_flutter_riverpod`](packages/archbase_flutter_riverpod/) | Providers globais para os singletons, Stream providers reativos para `ValueNotifier`s da lib, e `ArchbaseRiverpodNotifier<TState>` com `guard()` |
| [`archbase_flutter_getx`](packages/archbase_flutter_getx/) | `ArchbaseGetBindings` para registrar services no Get, `ArchbaseGetController` base com `guard()` e extension `ValueListenable<T>.asRx()` para usar com `Obx` |

```yaml
# Só inclua o que escolher (são alternativos, não complementares)
dependencies:
  archbase_flutter_riverpod:
    path: ../archbase-flutter/packages/archbase_flutter_riverpod
  # OU
  archbase_flutter_getx:
    path: ../archbase-flutter/packages/archbase_flutter_getx
```

## CLI — gerador de features

A lib expõe um CLI Dart (`archbase`) que cria todo o esqueleto de uma
feature CRUD seguindo as convenções do framework:

```bash
# dentro do app que depende de archbase_flutter
dart run archbase_flutter:archbase feature visita
```

Gera em `lib/features/visita/`:
- `models/visita.dart` — DTO + LabeledEnum de status
- `visita_repository.dart` — wrapper do `ArchbaseApiClient`
- `visita_controller.dart` — `ArchbaseController<VisitaState>` com
  `loadFirstPage`, `loadNextPage`, `save`, `remove`
- `visita_list_page.dart` — `ArchbaseCrudListScreen`
- `visita_form_page.dart` — `ArchbaseCrudFormScreen`
- `visita_detail_page.dart` — `ArchbaseDetailScreen`

Opções:
- `--root` (default `lib`): pasta raiz do app.
- `--endpoint` (default `/<snake>s`): rota REST.
- `--force`: sobrescreve arquivos existentes.

O nome aceita kebab / snake / camel / Pascal — o gerador normaliza para
o casing certo em cada arquivo.

## Roadmap

- v0.6: bricks Mason equivalentes ao CLI Dart (interativo) — opcional

## Licença

MIT
