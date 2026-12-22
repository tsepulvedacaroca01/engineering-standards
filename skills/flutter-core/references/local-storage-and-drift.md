# Almacenamiento Local, `Drift` y Preferencias (`SharedPreferences`)

Criterio para elegir entre almacenamiento clave-valor ligero y base relacional local en aplicaciones Flutter offline-first o con caché estructurada, junto con patrones reproducibles de migración, seeding y pruebas.

---

## 1. `SharedPreferences` vs `Drift`

| Necesidad | Herramienta | Ejemplos típicos |
|---|---|---|
| Clave-valor ligero y plano | `SharedPreferences` | Tokens de sesión, dominio del tenant, preferencias de UI, filtros persistidos, presets pequeños en JSON |
| Datos estructurados, relaciones, filtros SQL o historial | `Drift` (SQLite tipado) | Catálogos offline, progreso por ítem, colecciones/listas personalizadas, bitácoras de sesiones o métricas locales |

- **Regla de alcance:** distinguir siempre preferencias de **dispositivo** (tema, filtros globales en apps offline) vs preferencias de **sesión** (tokens, dominio del tenant — se limpian al cerrar sesión).
- **Nunca** guardar catálogos grandes ni historiales crecientes en `SharedPreferences`.

---

## 2. Arquitectura recomendada con `Drift`

```text
lib/data/
├── db/
│   ├── app_database.dart         # Singleton + factory forTesting + MigrationStrategy
│   ├── enums.dart                # Enums persistidos con textEnum<T>() (usa .name)
│   ├── tables/                   # Definición de tablas por entidad (1 archivo por tabla)
│   ├── daos/                     # DatabaseAccessor<AppDatabase> por dominio
│   └── seed/                     # Seeders idempotentes desde assets/data/*.json
├── models/                       # Tipos agregados de lectura (ItemWithProgress, StatsSummary)
└── repositories/                 # Única puerta de entrada hacia DAOs + lógica de dominio local
```

### Patrón de `AppDatabase`

```dart
@DriftDatabase(
  tables: [Items, ItemProgressTable, CustomCollections, CustomCollectionItems],
  daos: [ItemsDao, ProgressDao, CollectionsDao],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase._([QueryExecutor? executor]) : super(executor ?? _openConnection());

  static final AppDatabase instance = AppDatabase._();

  @visibleForTesting
  factory AppDatabase.forTesting(QueryExecutor executor) => AppDatabase._(executor);

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (m) => m.createAll(),
      onUpgrade: (m, from, to) async {
        if (from < 2) {
          await m.addColumn(items, items.notes);
          await m.createTable(customCollections);
          await m.createTable(customCollectionItems);
        }
      },
      beforeOpen: (details) async {
        await customStatement('PRAGMA foreign_keys = ON');
      },
    );
  }

  static QueryExecutor _openConnection() => driftDatabase(name: 'app_db');
}
```

### Invariantes obligatorios

1. **`PRAGMA foreign_keys = ON` siempre en `beforeOpen`:** SQLite desactiva las llaves externas por defecto; sin esto, `onDelete: KeyAction.cascade` y la integridad referencial no se aplican. Nunca activarlo antes de `onUpgrade`, porque las migraciones `m.alterTable(...)` en SQLite requieren recrear tablas con llaves externas desactivadas.
2. **Migraciones incrementales en `onUpgrade`:** cada cambio de esquema sube `schemaVersion` y agrega un bloque `if (from < N)` idempotente; nunca depender de borrar la base del usuario. Cubrir al menos una prueba de migración con `NativeDatabase.memory()`.
3. **Enums persistidos con `textEnum<T>()`:** al almacenar el `.name` de Dart, renombrar un valor del enum rompe filas existentes salvo que se acompañe de migración de datos o se use un `TypeConverter` con claves explícitas estables.
4. **Repository como única frontera:** páginas y BLoCs/Cubits consumen el `Repository`, nunca los DAOs directamente.
5. **Tests en memoria y `*.g.dart`:** instanciar `AppDatabase.forTesting(NativeDatabase.memory())` y cerrar en `tearDown(() => db.close())`. Nunca editar `*.g.dart` manualmente; regenerar con `fvm dart run build_runner build --delete-conflicting-outputs`.

---

## 3. Seeding idempotente por clave natural (`DoUpdate`)

Cuando un catálogo se carga desde `assets/data/*.json` y otras tablas referencian su `id` autoincremental por FK, el seeder **debe** hacer upsert por una clave única natural (`uniqueKeys => [{code}]`), preservando el `id` existente:

```dart
Future<void> upsertMany(List<ItemsCompanion> entries) {
  return transaction(() async {
    for (final entry in entries) {
      await into(items).insert(
        entry,
        onConflict: DoUpdate((_) => entry, target: [items.code]),
      );
    }
  });
}
```

- **Preservar PK autoincremental:** construir las entradas con `ItemsCompanion.insert(...)` dejando `id` ausente (`Value.absent()`) para actualizar en sitio y no romper FKs existentes.
- **Prohibido `InsertMode.insertOrReplace`** en tablas referenciadas por FK: SQLite ejecuta `DELETE` + `INSERT`, lo que borra en cascada el progreso/historial del usuario o falla por integridad referencial con `PRAGMA foreign_keys = ON`.
- **Al retirar ítems obsoletos del seed:** nunca ejecutar un `DELETE` incondicional si pueden existir FKs en tablas de historial/progreso del usuario; eliminar solo filas sin referencias.
- **Test de integridad del JSON seed:** agregar un unit test que cargue el asset real, verifique ausencia de claves duplicadas, valide presencia de campos requeridos, compruebe que el segundo `seed()` no duplica filas y cubra todas las categorías/niveles esperados.

---

## 4. `SettingsCubit` sobre `SharedPreferences`

En lugar de llamar `await SharedPreferences.getInstance()` en cada tap de la interfaz o mantener copias desincronizadas entre pantallas:

1. Precargar el wrapper tipado (`AppSettings`) una sola vez en `main()` antes de `runApp()`.
2. Proveer un `SettingsCubit` global (`lib/bloc/state/settings/`) en `MultiBlocProvider` que mantenga el estado inmutable (`Equatable`) y persista cada cambio de forma reactiva.
3. Permitir inyectar `AppSettings` en constructores de página o `SettingsCubit` en `BlocProvider.value` para simplificar tests de widgets (usar `SharedPreferences.setMockInitialValues({})` en tests que ejerciten `AppSettings` real).
4. **Filtros y presets:** serializar colecciones pequeñas de presets del usuario como JSON string en `SharedPreferences` (con `try/catch` defensivo ante JSON corrupto o valores de enum eliminados).

---

## 5. Wrappers inyectables para plugins nativos (Audio / TTS / Sensores)

Los plugins sin soporte en `flutter test` (`flutter_tts`, `audioplayers`, etc.) se encapsulan detrás de interfaces mínimas:

```dart
abstract class TtsSpeaker {
  Future<void> speak(String text, VoiceSettings voice);
  Future<void> stop();
}
```

- El servicio real (`instance` singleton) implementa la interfaz y vive en `lib/services/`.
- Páginas y widgets aceptan la interfaz como parámetro opcional (`this.tts`) cayendo al singleton en producción, y en tests se inyecta un `Fake*` en `test/helpers/` (p. ej. `test/helpers/mocks.dart` o `test/helpers/fakes.dart`).
- Los fallos de audio/TTS nunca deben romper la sesión principal ni dejar timers pendientes en `dispose()` (invocar `stop()` en `dispose()` además de usar un token incremental para cancelar bucles async).
