# Informe Técnico de Integración: Frontend Neumórfico & Backend Supabase

> **Proyecto:** SmartRoute Flutter  
> **Última actualización documental:** Noviembre 2026  
> **Rama principal:** `main` (integrada con `PruebaBackend` en `78b4cea`)  
> **Estado de Pruebas en `test/modulos/`:** 23 pruebas definidas en 5 archivos (`19/19` verificadas en ejecución del 14/11/2026 + 4 casos añadidos el 16/11/2026 en `7ce2689`)  
> **Análisis Estático y SonarQube:** `flutter analyze` con 0 incidencias y Quality Gate `Passed` (`SmartRoute-Flutter`) en la corrida del 14/11/2026  

---

## 1. Resumen Ejecutivo de la Fusión

El objetivo de esta integración fue **unificar la interfaz neumórfica y detección biométrica facial** con la **arquitectura de backend en Supabase local (`127.0.0.1:54321`), enrutamiento OSRM/Dijkstra y pruebas por módulos**:
1. **Interfaz adaptativa y biometría:** Se conservaron los componentes tipo cápsula (`NeumorphicBox`), paleta Quivox, diseño responsivo para móvil (`360px`) y escritorio, detección facial BlazeFace en Web y rutas georreferenciadas en Penonomé, Coclé.
2. **Backend incremental (`supabase/migrations/` — 9 archivos):** Esquema PostgreSQL con PostGIS, triggers de perfil en `auth.users`, tablas de incidentes/notificaciones, políticas híbridas, usuarios semilla, coordenadas de recogida, Realtime para estudiantes/paradas, resincronización de secuencias y soporte multi-colegio por autobús.
3. **Resiliencia operativa:** Si no hay conexión con Supabase local (`127.0.0.1:54321`) ni con el servidor público OSRM, las pantallas muestran mensajes explícitos de error o aplican respaldo controlado dentro de Penonomé sin congelar la aplicación.

---

## 2. Mapa Detallado: ¿Qué Se Hizo? (Implementado y Fusionado)

### 2.1. Capa de Backend (Supabase & PostgreSQL — 9 migraciones)
* [x] **Esquema y Triggers (`20261023000000_schema_smartroute.sql`, `20261023000001_auth_triggers.sql`):** Tablas `perfiles`, `autobuses`, `estudiantes_pasajeros`, `asistencia_diaria`, `paradas_ruta` y sincronización automática desde `auth.users`.
* [x] **Incidentes, Notificaciones y Políticas Híbridas (`20261023000002_incidentes_notificaciones.sql`, `20261025000003_allow_anon_hybrid_policies.sql`):** Registro de alertas en ruta y permisos híbridos para entorno de desarrollo local.
* [x] **Semilla Determinística (`20261025000004_seed_deterministic_demo_users.sql` y `supabase/seed.sql`):** Cuentas `dueno@smartroute.com`, `conductor@smartroute.com`, `conductor2@smartroute.com`, `padre1@smartroute.com` y `padre2@smartroute.com` con clave `Password123!` (`docs/usuarios_prueba.md`).
* [x] **Coordenadas, Realtime, Secuencias y Multi-Colegio (`20261114000005` a `20261116000008`):**
  - `20261114000005_add_pickup_coordinates_estudiantes.sql`: coordenadas reales `latitud_recogida` y `longitud_recogida` por alumno.
  - `20261114000006_enable_realtime_estudiantes_paradas.sql`: Realtime en `estudiantes_pasajeros` y `paradas_ruta`.
  - `20261116000007_fix_sequences_and_rls_checks.sql`: resincronización de secuencias `bigserial` (`setval`) tras `seed.sql` y `REPLICA IDENTITY FULL` en `autobuses`, `asistencia_diaria` y `notificaciones`.
  - `20261116000008_bus_multi_school_support.sql`: soporte para múltiples colegios por autobús (`colegio_asignado` por defecto `'Múltiples colegios'` e índice `(autobus_codigo, colegio)`).
* [x] **Capa de Servicios Dart (`lib/nucleo/servicios/`):** `supabase_client.dart`, `auth_service.dart`, `student_service.dart`, `bus_service.dart`, `attendance_service.dart`, `incident_service.dart`, `gps_permission_helper.dart`, `osrm_routing_service.dart`, `route_optimizer_service.dart` y `telemetry_simulation_service.dart`.

---

### 2.2. Capa de Frontend (UI/UX, Enrutamiento y Ajustes)
* [x] **Diseño Neumórfico y Adaptabilidad:** Corrección de desbordamientos en `student_home_screen.dart`, `notifications_screen.dart`, `driver_home_screen.dart`, `driver_card_sorting_screen.dart` y `school_selector_field.dart` (adaptado al teclado virtual).
* [x] **Módulo Padre (`lib/modulos/padre/`):** `student_home_screen.dart`, `simulated_map_screen.dart`, `edit_profile_screen.dart`, `student_location_picker_screen.dart` (DD/DMM/DMS + OSRM) y `notifications_screen.dart`.
* [x] **Módulo Conductor (`lib/modulos/conductor/`):** `driver_welcome_splash_screen.dart`, `driver_card_sorting_screen.dart`, `driver_dijkstra_routing_screen.dart` (omisión de ausentes + multi-colegio), `driver_home_screen.dart`, `driver_demand_screen.dart`, `facial_checkin_screen.dart` y `report_incident_screen.dart`.
* [x] **Módulo Transportista (`lib/modulos/transportista/`):** `register_bus_screen.dart`, `owner_map_screen.dart` (colores por unidad y filtro multi-selección de buses) y `owner_home_screen.dart`.

---

### 2.3. Configuración y Pruebas Automatizadas (`test/modulos/`)
* [x] **`pubspec.yaml`:** SDK Dart `^3.13.1`, `supabase_flutter: ^2.18.3`, `flutter_map: ^8.3.2`, `latlong2: ^0.10.1`, `geolocator: ^14.0.3`, `go_router: ^17.5.0`, `provider: ^6.1.5+1`, `google_fonts: ^8.2.1`, `camera: ^0.12.1`.
* [x] **Suite Modular Actual (5 archivos, 23 pruebas definidas):**
  - `test/modulos/autenticacion_module_test.dart`: **3** pruebas.
  - `test/modulos/conductor_module_test.dart`: **5** pruebas.
  - `test/modulos/nucleo_module_test.dart`: **6** pruebas.
  - `test/modulos/padre_module_test.dart`: **5** pruebas.
  - `test/modulos/transportista_module_test.dart`: **4** pruebas.
  *(Las pruebas anteriores basadas en funciones sueltas —`trust_safety_test.dart`, `models_test.dart`, `validators_test.dart` y `widget_test.dart`— fueron eliminadas al migrar a pruebas por módulos).*

---

## 3. Hallazgos Reales, Fallos Previos y Cómo Se Resolvieron (Regla 5)

Para mantener total transparencia sobre cómo evolucionaron las pruebas y validaciones reales:

| Qué falló inicialmente | Por qué ocurrió | Cómo se resolvió |
| :--- | :--- | :--- |
| **La prueba del selector de mapa (`StudentLocationPickerScreen`) se quedaba colgada al finalizar** | Aunque las validaciones internas pasaban rápido, al cerrarse la prueba quedaban pendientes el temporizador del aviso flotante (`SnackBar`), el controlador del mapa sin liberar y un retroceso sin verificar historial (`pop`). | Se añadió `_mapController.dispose()`, se validó `canPop()` antes de retroceder, se permitió inyectar `osrmService` en pruebas y se ordenó la limpieza del test (`addTearDown`), pasando las **19/19** pruebas el 14/11/2026. |
| **Desbordamientos visuales (*overflow*) en pantallas pequeñas y con teclado abierto** | En teléfonos angostos (`360px`) y al abrir el teclado dentro de formularios o en el selector de colegio, el contenido superaba el alto o ancho disponible. | Se ajustaron tarjetas y encabezados con contenedores flexibles y se calculó dinámicamente la altura del diálogo de colegios restando el espacio del teclado (`viewInsets`). |
| **Error `23505` (clave duplicada) al insertar nuevos registros tras cargar datos iniciales** | Al sembrar datos de ejemplo con IDs del `1` al `8` en `seed.sql`, los contadores automáticos (`bigserial`) de PostgreSQL quedaron desfasados y chocaban al crear registros nuevos. | Se creó la migración `20261116000007_fix_sequences_and_rls_checks.sql` para sincronizar todos los contadores al máximo ID actual (`setval`) y asegurar `REPLICA IDENTITY FULL`. |
| **Rutas con un solo colegio por bus y errores silenciosos cuando fallaba Supabase/OSRM** | Cada bus asumía un único colegio y algunos servicios ocultaban fallos de red solo en consola; además, al reportar incidentes sin ruta previa, volver causaba fallo de navegación. | Se agregó la migración `20261116000008_bus_multi_school_support.sql` + `BusService.extractCoveredSchools`, se añadió `rethrow` en servicios, `canPop()` al volver de incidentes, respaldo OSRM dentro de Penonomé y carga paralela con `Future.wait`. |
| **Problemas al subir reportes a SonarQube desde Docker en Windows y conflicto al fusionar ramas** | En SonarQube inicialmente salían `0` archivos indexados por reglas de Git, error con el formato del analizador y rutas de Windows en `tests.output`; en Git hubo conflicto en `test/widget_test.dart` al fusionar en `78b4cea`. | Se ajustó `sonar-project.properties` (`LEGACY`, `scm.exclusions.disabled=true` y `SmartRoute-Flutter`), se normalizaron rutas en `coverage/` logrando **Quality Gate Passed** (`30.9%` cobertura), y se consolidó `test/modulos/`. |

---

## 4. ¿Qué NO Se Hizo o Quedó Fuera de Alcance?

| Módulo / Funcionalidad | Estado Actual | Pendiente / Trabajo Futuro Recomendado |
| :--- | :--- | :--- |
| **Comparación de Vectores Faciales en Servidor (`pgvector`)** | El reconocimiento facial valida el rostro mediante BlazeFace en frontend y registra la confirmación en `asistencia_diaria`. | Implementar `pgvector` en PostgreSQL y Edge Function para comparar embeddings de 128/512 dimensiones en servidor. |
| **Notificaciones Push en Segundo Plano (FCM / APNs)** | Se persisten en `notificaciones` y se reflejan en tiempo real dentro de la app abierta. | Integrar `firebase_messaging` para alertas con la app cerrada. |
| **Telemetría desde GPS físico / hardware OBD-II** | `BusTelemetryController` soporta simulación sobre polilínea OSRM y tiene contrato listo para `TelemetryMode.realGps`. | Conectar lectura continua desde dispositivo físico del conductor o hardware vehicular. |

---

## 5. Guía Rápida para el Desarrollador

### Ejecutar análisis y suite modular
```bash
flutter analyze --no-pub
flutter test
```
*(En la corrida registrada del 14/11/2026 aprobaron las `19/19` pruebas base; los `4` casos adicionales del 16/11/2026 elevan la suite a `23` pruebas definidas en `test/modulos/`, pendientes de re-ejecución en terminal en esta revisión documental).*

### Cuentas de Demostración (`supabase/seed.sql`)
- **Dueño de Flota:** `dueno@smartroute.com` / `Password123!`
- **Conductor 1 (`BUS-01`):** `conductor@smartroute.com` / `Password123!`
- **Conductor 2 (`BUS-02`):** `conductor2@smartroute.com` / `Password123!`
- **Padre 1 (`BUS-01`):** `padre1@smartroute.com` / `Password123!`
- **Padre 2 (`BUS-02`):** `padre2@smartroute.com` / `Password123!`
