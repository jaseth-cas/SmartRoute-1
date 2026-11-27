# 📋 Especificación de Requisitos de Software (SRS) - SmartRoute

> **Plataforma Integral de Confianza, Logística y Biometría para Transporte Escolar Independiente**  
> *Versión del Documento:* 2.0 (Post-Pivote Arquitectónico)  
> *Fecha de emisión:* Octubre 2026  
> *Estado:* Aprobado para Implementación  

---

## 🎯 1. Introducción y Propósito del Software

**SmartRoute** es una solución tecnológica integral (SaaS y Marketplace) orientada a formalizar y optimizar el transporte escolar privado e independiente. 

Resuelve la falta de visibilidad y desconfianza de los **padres de familia** respecto a la seguridad de sus hijos, a la vez que dota a los **dueños de flotas** y **conductores** de herramientas para gestionar cupos de asientos, optimización de trayectos y verificación biométrica de abordaje con Inteligencia Artificial.

---

## 👥 2. Actores del Sistema

| Código | Actor | Rol y Responsabilidad |
| :--- | :--- | :--- |
| **ACT-01** | **Padre / Tutor Legal** | Usuario final que contrata el servicio, registra al estudiante, monitorea el trayecto en vivo y reporta inasistencias. |
| **ACT-02** | **Conductor Escolar** | Operador detrás del volante. Valida la subida/bajada de estudiantes mediante reconocimiento facial o manual, recibe alertas de ausencias y transmite telemetría GPS. |
| **ACT-03** | **Transportista / Dueño de Flota** | Proveedor principal y cliente SaaS. Administra sus autobuses, cupos, y **es el validador oficial del Sello de Confianza (Trust & Safety)** auditando la documentación legal, récord policivo y revisión técnica (RTM) de los choferes que contrata. |

---

## ⚙️ 3. Requisitos Funcionales (RF)

### 🔐 Módulo A: Identidad, Roles y Perfiles

* #### **RF-01: Autenticación Basada en Roles**
  * **Descripción:** El sistema debe permitir iniciar sesión y registrarse mediante correo/contraseña o token seguro, direccionando automáticamente al usuario a su interfaz correspondiente (`Padre`, `Conductor` o `Transportista`).
  * **Actores:** Todos.
  * **Prioridad:** Alta (Crítica).

* #### **RF-02: Gestión de Perfil de Padre y Estudiantes Asociados**
  * **Descripción:** El padre podrá registrar y editar la información de sus hijos (nombre, colegio de destino, dirección exacta de recogida/retorno, teléfono de emergencia y fotografía base para biometría).
  * **Actores:** ACT-01 (Padre).
  * **Prioridad:** Alta.

* #### **RF-03: Onboarding y Verificación Documental de Conductores por el Dueño**
  * **Descripción:** El Dueño de Flota podrá registrar o recibir las solicitudes de conductores contratados, auditando en su panel sus documentos obligatorios (licencia de conducir comercial, récord policivo / antecedentes penales, y revisión técnica vehicular) antes de asignarlos a una ruta y otorgarles el distintivo de conductor verificado.
  * **Actores:** ACT-02 (Conductor), ACT-03 (Dueño de Flota).
  * **Prioridad:** Alta.

---

### 🚌 Módulo B: Gestión de Flota y Cupos (Dueño / SaaS)

* #### **RF-04: Registro y Configuración de Unidades Escolares Multi-Colegio**
  * **Descripción:** El dueño de flota podrá dar de alta autobuses definiendo código de unidad, número de placa, modelo, capacidad total de asientos (`capacidad`) y colegio base opcional (`colegio_asignado`, por defecto `'Múltiples colegios'`), derivando automáticamente los colegios cubiertos según sus estudiantes asignados (`BusService.extractCoveredSchools`).
  * **Actores:** ACT-03 (Dueño de Flota).
  * **Prioridad:** Alta.

* #### **RF-05: Gestión de Cupos y Asignación de Pasajeros**
  * **Descripción:** El sistema debe controlar el aforo por autobús, impidiendo sobrecupos y vinculando formalmente cada estudiante inscrito a un asiento físico dentro de una unidad determinada.
  * **Actores:** ACT-03 (Dueño de Flota).
  * **Prioridad:** Alta.

* #### **RF-07: Monitoreo Multivehicular de Flota en Vivo con Colores y Filtro Multi-Selección**
  * **Descripción:** Mapa interactivo (`OwnerMapScreen`) con soporte geoespacial que proyecta las rutas óptimas Dijkstra + OSRM y ubicaciones de los autobuses en tiempo real, diferenciando cada unidad por color (polilínea, marcador de bus y pines de alumnos) y permitiendo filtrar dinámicamente 1, 2 o $N$ buses simultáneamente junto con sus colegios destino.
  * **Actores:** ACT-03 (Dueño de Flota).
  * **Prioridad:** Alta.

---

### 👨‍✈️ Módulo C: Operativa del Conductor y Abordaje Inteligente

* #### **RF-08: Manifiesto Dinámico de Pasajeros del Día**
  * **Descripción:** El conductor dispondrá de una lista ordenada cronológicamente con las paradas de recogida y entrega, visualizando datos del estudiante, tutor y teléfono de contacto directo.
  * **Actores:** ACT-02 (Conductor).
  * **Prioridad:** Alta.

* #### **RF-09: Terminal de Abordaje Biométrico con IA (AI Facial Boarding)**
  * **Descripción:** La cámara del dispositivo en cabina detectará el rostro del estudiante al subir y, tras verificar coincidencia con el perfil, marcará automáticamente su estado como *"A bordo del bus"* registrando fecha y hora exacta.
  * **Actores:** ACT-02 (Conductor).
  * **Prioridad:** Alta (Killer Feature).

* #### **RF-10: Check-in Manual de Contingencia**
  * **Descripción:** En caso de que la iluminación, mascarilla o ángulo impidan el reconocimiento facial, el conductor podrá confirmar el abordaje de forma manual con un toque en el manifiesto.
  * **Actores:** ACT-02 (Conductor).
  * **Prioridad:** Alta.

* #### **RF-11: Recálculo Inteligente de Ruta Dijkstra + OSRM por Inasistencias y Asignaciones**
  * **Descripción:** `RouteOptimizerService` recalcula reactivamente vía Supabase Realtime la ruta óptima (Dijkstra + OSRM multi-colegio) excluyendo estudiantes ausentes en `asistencia_diaria` e incorporando en vivo nuevos estudiantes asignados o cambios de coordenadas/colegio.
  * **Actores:** ACT-02, ACT-01, ACT-03.
  * **Prioridad:** Alta.

* #### **RF-12: Transmisión Telemática y Simulación Realista (`BusTelemetryController`)**
  * **Descripción:** El controlador de telemetría soporta `TelemetryMode.simulated` (avance progresivo sobre la polilínea OSRM a 30–44 km/h con pausa, `1x`/`2x` y cálculo de próxima parada) y `TelemetryMode.realGps` (contrato listo para `geolocator`), publicando coordenadas y velocidad en `public.autobuses`.
  * **Actores:** ACT-02 (Conductor), ACT-03 (Dueño de Flota).
  * **Prioridad:** Alta.

* #### **RF-13: Reporte de Incidentes en Ruta**
  * **Descripción:** El conductor podrá emitir alertas rápidas (avería mecánica, tráfico severo, desvío de emergencia) que notifiquen de forma masiva e instantánea a todos los padres de la ruta.
  * **Actores:** ACT-02 (Conductor).
  * **Prioridad:** Media.

---

### 👨‍👩‍👧 Módulo D: Experiencia del Padre de Familia

* #### **RF-14: Rastreo Satelital del Autobús en Vivo**
  * **Descripción:** El padre podrá abrir el mapa satelital interactivo y visualizar la ubicación exacta del autobús escolar aproximándose a su domicilio o en dirección al colegio.
  * **Actores:** ACT-01 (Padre).
  * **Prioridad:** Alta.

* #### **RF-15: Notificación Push de Confirmación de Abordaje (Prueba de Vida)**
  * **Descripción:** Al momento exacto en que el menor es reconocido facialmente al subir o bajar, el padre recibirá una notificación push inmediata indicando hora, ubicación y confirmación de seguridad.
  * **Actores:** ACT-01 (Padre).
  * **Prioridad:** Alta (Killer Feature).

* #### **RF-16: Reporte de Inasistencias con un Solo Toque**
  * **Descripción:** Botón directo en la pantalla de inicio del padre que permite declarar la ausencia del estudiante para el recorrido de la mañana o de la tarde antes de que el bus inicie el tramo.
  * **Actores:** ACT-01 (Padre).
  * **Prioridad:** Alta.

* #### **RF-17: Cálculo de ETA y Alerta de Proximidad**
  * **Descripción:** El sistema calculará el tiempo estimado de llegada a la parada y alertará al padre cuando el vehículo se encuentre a menos de 5 o 10 minutos de distancia.
  * **Actores:** ACT-01 (Padre).
  * **Prioridad:** Media.

---

## 🛡️ 4. Requisitos No Funcionales (RNF)

> **Nota Crítica:** Los RNF abarcan todas las condiciones técnicas, legales, físicas, de hardware y operativas indispensables para que la solución funcione en el mundo real, más allá de la pantalla del software.

### ⚖️ 4.1. Legalidad, Privacidad y Tratamiento de Datos de Menores

* #### **RNF-01: Protección Criptográfica de Biometría Facial (No almacenar fotos en crudo)**
  * **Requisito:** El sistema **no debe** almacenar archivos de imágenes fotográficas reales de menores en bases de datos vulnerables o accesibles por internet.
  * **Implementación:** La foto original se procesará localmente o mediante microservicio aislado para extraer un vector numérico unidireccional (*face embedding* de 128 o 512 dimensiones). Solo los vectores matemáticos cifrados (AES-256) serán persistidos en la base de datos relacional.

* #### **RNF-02: Consentimiento Parental Digital Expreso**
  * **Requisito:** Cumplimiento con legislaciones de protección de datos personales de menores. Ningún registro de menor podrá completarse sin la aceptación expresa y trazable (con timestamp e IP) de los Términos de Servicio y Autorización de Tratamiento Biométrico por parte del tutor legal.

---

### 📶 4.2. Tolerancia a Fallos, Edge AI y Modo Offline

* #### **RNF-03: Reconocimiento Facial en el Borde (Offline Edge Computing)**
  * **Requisito:** El escaneo facial en la terminal del conductor debe funcionar de manera 100% autónoma en el dispositivo móvil/tablet sin requerir conexión a internet activa en ese instante (útil en zonas rurales o puntos ciegos de cobertura celular).
  * **Implementación:** Los *embeddings* de los estudiantes asignados a la ruta se sincronizan localmente en la memoria SQLite/Hive del dispositivo al inicio del día. El modelo de inferencia local (ej. Google ML Kit / TFLite) ejecuta la comparación *on-device*.

* #### **RNF-04: Sincronización en Cola Asíncrona (Queue & Retry)**
  * **Requisito:** Los eventos de abordaje capturados sin red se almacenarán en una cola de persistencia local y se sincronizarán automáticamente con Supabase en cuanto el dispositivo recupere señal 4G/LTE.

---

### 🏎️ 4.3. Rendimiento, Concurrencia y Latencia

* #### **RNF-05: Latencia de Inferencia Biométrica (< 1.2 segundos)**
  * **Requisito:** El tiempo total desde que la cámara enfoca el rostro del menor hasta que emite el sonido de confirmación visual/auditivo no debe superar 1.2 segundos, previniendo congestiones o filas al abordar el vehículo escolar.

* #### **RNF-06: Latencia de Telemetría GPS (< 4 segundos)**
  * **Requisito:** La posición del vehículo en los mapas de padres y dueños debe actualizarse con un retraso máximo de 3 a 5 segundos bajo condiciones estándar de red móvil.

* #### **RNF-07: Resiliencia ante Picos de Tráfico Escolar**
  * **Requisito:** La infraestructura backend (Supabase / PostgreSQL) debe soportar concurrencia masiva concentrada en dos ventanas horarias pico diarias (6:00 AM - 8:30 AM y 1:30 PM - 4:30 PM), manteniendo tiempos de respuesta de API por debajo de 300 ms.

---

### 📱 4.4. Hardware Vehicular y Condiciones de Instalación (Entorno Físico)

* #### **RNF-08: Especificaciones de Dispositivo en Cabina (Terminal del Conductor)**
  * **Requisito:**
    * Dispositivo Android (versión 10+) o iOS (15+) con procesador Octa-Core y mínimo 3 GB de memoria RAM.
    * Cámara frontal de al menos 8 MP con autoenfoque y buen comportamiento en condiciones de baja/alta luminosidad matutina.
    * Módulo satelital GNSS compatible con GPS y GLONASS con precisión menor a 5 metros.

* #### **RNF-09: Soporte Físico y Alimentación Continua en el Autobús**
  * **Requisito:** El autobús debe contar con un soporte rígido vehicular industrial anti-vibración instalado en el tablero o mampara de acceso a la altura promedio de los alumnos (1.10 m - 1.40 m), con toma de carga de 12V a 5V/3A continuo para evitar que el dispositivo se descargue por el uso intensivo de GPS y pantalla encendida.

---

### 🛡️ 4.5. Seguridad de Software y Control de Accesos

* #### **RNF-10: Cifrado Extremo a Extremo en Tránsito**
  * **Requisito:** Todas las peticiones HTTP y canales de WebSocket para streaming GPS deben transmitirse bajo protocolos TLS 1.3 con certificados SSL válidos.

* #### **RNF-11: Seguridad a Nivel de Filas (Row-Level Security - RLS)**
  * **Requisito:** En la base de datos PostgreSQL/Supabase, las políticas de RLS deben garantizar estrictamente que:
    * Un padre **únicamente** pueda consultar la ubicación del autobús y los datos del estudiante del cual es tutor legal.
    * Un conductor **únicamente** acceda a los estudiantes asignados a su unidad de transporte activa.
    * Un transportista **únicamente** visualice las unidades que pertenezcan a su propia empresa o flota.

---

### 📋 4.6. Verificación Operativa y "Sello de Confianza" (Proceso Humano / Trust & Safety)

* #### **RNF-12: Proceso de Certificación y Sello de Confianza (Responsabilidad del Transportista)**
  * **Requisito:** El Dueño de Flota, como operador comercial y legal responsable ante los padres de familia, debe validar obligatoriamente antes de asignar un chofer a un autobús escolar:
    1. Antecedentes judiciales y récord policivo limpio del conductor.
    2. Licencia de conducir comercial vigente y apta para transporte de menores.
    3. Póliza de seguro con cobertura de accidentes a pasajeros / escolares.
    4. Certificado de Revisión Técnica y Mecánica (RTM) con vigencia no mayor a 6 meses.

---

## 📊 5. Matriz de Cobertura: Estado Actual vs. Backend Implementado

| Módulo / Requisito | Estado en Frontend | Conexión Backend (Supabase / PostgreSQL) | Estado Final |
| :--- | :---: | :---: | :---: |
| **RF-01: Auth & Roles** | ✅ Conectado (`login_screen.dart`) | Conectado a Supabase Auth + tabla `perfiles` | <span style="color:green;font-weight:bold;">✅ 100% Completado</span> |
| **RF-04: Registro Autobuses** | ✅ Conectado (`register_bus_screen.dart`) | `INSERT` en tabla `autobuses` con validaciones | <span style="color:green;font-weight:bold;">✅ 100% Completado</span> |
| **RF-07: Monitoreo Multivehicular de Flota en Vivo** | ✅ Conectado (`owner_map_screen.dart`) | Suscripción WebSocket Realtime a `autobuses`, filtro multi-bus y colores por unidad | <span style="color:green;font-weight:bold;">✅ Completado</span> |
| **RF-09: Abordaje Facial AI** | ✅ Conectado (`facial_boarding_dialog.dart`) | Persistencia y broadcast en `asistencia_diaria` | <span style="color:green;font-weight:bold;">✅ Completado</span> |
| **RF-11: Inasistencias y Rutas Multi-Colegio** | ✅ Conectado (`student_home_screen.dart`, `driver_dijkstra_routing_screen.dart`) | `AttendanceService.reportAbsence()` y `RouteOptimizerService` (Dijkstra + OSRM) en tiempo real | <span style="color:green;font-weight:bold;">✅ Completado</span> |
| **RF-14: Mapa GPS Padre y Selector Domicilio** | ✅ Conectado (`simulated_map_screen.dart`, `student_location_picker_screen.dart`) | Stream satelital reactivo, coordenadas DD/DMM/DMS y snap OSRM | <span style="color:green;font-weight:bold;">✅ Completado</span> |
| **RF-03/RNF-12: Trust & Safety** | ✅ Conectado (`trust_safety_dialog.dart`) | Certificación documental de chofer y RTM | <span style="color:green;font-weight:bold;">✅ Completado</span> |
| **Calidad, Migraciones y Pruebas Modulares** | ✅ `test/modulos/` (5 archivos, 23 pruebas escritas) | 9 migraciones SQL + SonarQube `Quality Gate: Passed` (`30.9%` cobertura base) | <span style="color:green;font-weight:bold;">✅ Verificado con correcciones</span> |

---

## 📌 6. Registro Transparente de Pruebas, Fallos Previos y Soluciones

Durante la validación del sistema no todo funcionó a la primera. En las pruebas realizadas se detectaron y corrigieron los siguientes fallos reales:

1. **Desbordamiento de pantalla con el teclado abierto y en teléfonos angostos (`360px`):** Al abrir el teclado virtual en selectores (como la búsqueda de colegio en `SchoolSelectorField`) o ver tarjetas en cabina y alertas en pantallas pequeñas, parte del contenido se recortaba o producía errores visuales. Se ajustó la altura del modal restando el espacio del teclado virtual y se hicieron flexibles las filas y textos largos.
2. **Error de navegación y bloqueo al cerrar el selector de ubicación:** Al confirmar una ubicación en `StudentLocationPickerScreen` o regresar tras reportar un incidente (`ReportIncidentScreen`), la pantalla intentaba cerrar una ruta inexistente o dejaba recursos del mapa sin liberar, lo que incluso dejaba colgada la prueba automatizada al finalizar. Se añadió validación previa de si se puede retroceder (`canPop()`), redirección segura a la pantalla del conductor cuando aplica y limpieza explícita del controlador del mapa al salir.
3. **Choques de IDs duplicados (`23505`) al guardar después de los datos de ejemplo:** Al crear nuevas unidades o registros tras ejecutar `seed.sql`, la base de datos rechazaba el guardado por reutilizar IDs del `1` en adelante. Se corrigió con la migración `20261116000007_fix_sequences_and_rls_checks.sql`, que resincroniza los contadores automáticos de cada tabla y asegura `REPLICA IDENTITY FULL` para actualizaciones en tiempo real.
4. **Rutas limitadas a un solo colegio por autobús y errores silenciosos de red:** Un bus no podía agrupar correctamente alumnos de distintos colegios, y cuando fallaba la conexión local (`127.0.0.1:54321`) o las políticas híbridas, algunas pantallas no mostraban error al usuario. Se añadió soporte multi-colegio (`20261116000008_bus_multi_school_support.sql` y `BusService.extractCoveredSchools`), políticas híbridas (`20261025000003`) y propagación clara de errores con respaldo offline para Penonomé en OSRM.
5. **Alcance de la suite de pruebas:** Se retiraron las pruebas antiguas por función para organizar `5` archivos por módulo (`23` pruebas definidas en total). En la corrida completa verificada el 14/11/2026 pasaron `19/19` pruebas tras resolver el bloqueo del selector de ubicación, con `0` incidencias en `flutter analyze` y **Quality Gate Passed** en SonarQube; posteriormente (16/11/2026) se agregaron `4` pruebas adicionales para multi-colegio, Dijkstra/telemetría, selector de colegio con teclado y mapa multi-bus.
