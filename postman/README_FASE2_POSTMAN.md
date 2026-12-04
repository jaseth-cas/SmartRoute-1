# Fase 2 – Pruebas de API y Base de Datos (Postman + PostgreSQL)

Guía lista para ejecutar y documentar las evidencias de la **Fase 2 (Caja Blanca + Pruebas de Integración)** del proyecto **SmartRoute** según la rúbrica de Ingeniería de Software III (UTP).

---

## 1. Archivos Generados

- **Colección Postman v2.1 (24 peticiones con scripts `pm.test` automatizados):**  
  `postman/SmartRoute_Fase2_Postman_Collection.json`
- **Entorno Local Supabase (`http://127.0.0.1:54321`):**  
  `postman/SmartRoute_Local_Supabase.postman_environment.json`

---

## 2. Cómo Importar y Ejecutar en Postman

1. Verifica que Supabase Docker esté corriendo en local (`http://127.0.0.1:54321` y Studio en `http://127.0.0.1:54323`).
2. Abre **Postman** → botón **Import** → selecciona ambos archivos de la carpeta `postman/`.
3. En la esquina superior derecha de Postman, selecciona el entorno **`SmartRoute - Local Supabase (Fase 2)`**.
4. Haz clic en los tres puntos (`...`) de la colección **`SmartRoute - Fase 2`** → **Run collection** → **Run**.
   - Las peticiones `1.1`, `1.2` y `1.3` guardan automáticamente los JWT (`owner_token`, `driver_token`, `parent_token`).
   - Las carpetas `2`, `3` y `4` prueban CRUD real, RLS, biometría facial 36-D, asistencia e incidentes.
   - La carpeta `5` elimina únicamente los registros temporales de prueba (`BUS-PM99`, estudiante e incidente) para que puedas re-ejecutar el runner cuantas veces necesites.

---

## 3. Matriz de Evidencias para Entregar en la Fase 2

| Código HTTP | Petición en Postman | Qué demuestra (Rúbrica Fase 2) |
| :---: | :--- | :--- |
| **`200 OK`** | `1.1 Login Dueño`, `2.1 Consultar Autobuses`, `2.4 Actualizar Autobús`, `3.1 Pasajeros BUS-01 (RLS)`, `3.4 Registrar Descriptor 36-D`, `4.5 Notificaciones` | Integración API ↔ PostgreSQL y autorización por rol JWT/RLS |
| **`201 Created`** | `2.2 Crear Autobús BUS-PM99`, `3.2 Registrar Estudiante`, `4.1 Check-in Biométrico`, `4.3 Reportar Incidente` | Inserción persistente de datos desde API hacia tablas SQL |
| **`400 Bad Request`** | `1.4 Contraseña Incorrecta`, `2.5 Tipo Inválido (22P02)`, `3.3 Biometría sin Consentimiento (23514)`, `4.2 Similitud > 1.0 (23514)`, `4.4 Tipo Incidente Inválido (23514)` | Pruebas de Caja Blanca: validación de entrada y constraints `CHECK` en BD |
| **`401 / 403`** | `1.5 Acceso con Token Inválido` | Control de acceso JWT en capa de autenticación |
| **`404 Not Found`** | `2.7 Recurso Inexistente` (y `2.6 BUS-INEXISTENTE` devuelve `200 []`) | Manejo controlado de recursos/entidades inexistentes |
| **`409 Conflict`** | `2.3 Código/Placa Duplicado (23505)` | Integridad referencial / unicidad `UNIQUE` en PostgreSQL |
| **`200 / 204`** | `5.1`, `5.2`, `5.3` Limpieza `DELETE` | Eliminación limpia y `ON DELETE CASCADE` en asistencia |

---

## 4. Capturas SQL Recomendadas (Evidencia en Base de Datos)

Para la evidencia **"Capturas del registro insertado en SQL"**, ejecuta primero las carpetas `1`, `2`, `3` y `4` (sin correr aún la carpeta `5` de limpieza) y toma captura en **Supabase Studio** (`http://127.0.0.1:54323` → *SQL Editor*) o desde PowerShell:

```powershell
docker exec -i supabase_db_smartroute_flutter psql -U postgres -d postgres -c "SELECT codigo, placa, modelo, capacidad, estado FROM public.autobuses WHERE codigo = 'BUS-PM99';"
docker exec -i supabase_db_smartroute_flutter psql -U postgres -d postgres -c "SELECT id, nombre, autobus_codigo, biometria_facial_activa, biometria_consentimiento_tutor FROM public.estudiantes_pasajeros WHERE autobus_codigo = 'BUS-PM99';"
docker exec -i supabase_db_smartroute_flutter psql -U postgres -d postgres -c "SELECT estudiante_id, estado, metodo_abordaje, similitud_biometrica FROM public.asistencia_diaria ORDER BY id DESC LIMIT 5;"
```

Después de tomar tus capturas SQL, corre la carpeta **5. Limpieza de Datos de Prueba** en Postman para dejar la base de datos limpia.
