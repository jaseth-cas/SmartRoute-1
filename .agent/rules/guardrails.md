# SmartRoute Flutter - Guardarraíles Permanentes del Proyecto

Estas reglas son obligatorias en TODAS las sesiones de trabajo dentro de `smartroute_flutter`:

## 1. Enrutamiento Obligatorio de Skills (Cuándo activar cada una)
Antes de responder o modificar código, evalúa la tarea y aplica activamente las instrucciones de las skills correspondientes en `.agent/skills/`:
- **SIEMPRE (En toda tarea de código o arquitectura):** Aplica `smartroute-product-focus` (mantener el foco en la plataforma escolar de Penonomé, roles Padre/Conductor/Transportista, sin desviarse a ataques teóricos ni romper decisiones MVP) y la parte **Anti-Alucinaciones** de `owasp-security-anti-hallucination` (verificar archivos reales en `lib/`, `supabase/migrations/` y `test/` antes de afirmar nada).
- **Cuando haya código nuevo o refactorización:** Aplica silenciosamente la higiene básica de `owasp-security-anti-hallucination` (consultas parametrizadas, sin secretos hardcodeados, validar ownership) y ejecuta los criterios de `quality-gate-testing-guard` (`flutter analyze` con 0 incidencias y pruebas modulares en `test/modulos/`)[cite: 4].
- **Cuando toques `supabase/` o consultas Dart a Supabase:** Activa `supabase-flutter-architect` (solo migraciones incrementales nuevas, políticas RLS limpias y cierre de streams Realtime)[cite: 4].
- **Cuando toques mapas, GPS, OSRM o Dijkstra:** Activa `geospatial-routing-specialist` (precisión en coordenadas DD/DMM/DMS, exclusión de ausentes antes de Dijkstra y fallback offline intacto)[cite: 4].
- **Cuando trabajes en `load_tests/k6/`, pruebas de carga o métricas de Grafana:** Activa `grafana-k6-observability` (aislamiento estricto en `load_tests/k6/`, cero tokens hardcodeados, variables `__ENV`/`K6_OTEL_*` y exportación OTLP `http/protobuf`)[cite: 5].

## 2. Reglas Inquebrantables de Ejecución
1. **Cero Alucinaciones:** Nunca inventes nombres de tablas, columnas, rutas de archivos ni métodos de paquetes. Si no has leído el archivo en el workspace, léelo primero con tus herramientas[cite: 4].
2. **Cero Paranoia Innecesaria:** Si el usuario pide construir o arreglar una pantalla/función, entrega el código funcional directamente. Solo haz auditorías extensas de vulnerabilidades OWASP si el usuario pide explícitamente revisar o auditar seguridad[cite: 4].
3. **Protección del Quality Gate:** Ningún cambio debe dejar warnings en `flutter analyze` ni romper las pruebas existentes en `test/modulos/`[cite: 4].
4. **Respeto a la Arquitectura:** Mantén la estructura Feature-First (`lib/modulos/{autenticacion,conductor,padre,transportista}` y `lib/nucleo/`), `provider` para estado y `go_router` para navegación[cite: 4].
5. **Transparencia y Lenguaje Natural en Pruebas y Documentación:** Nunca ocultes ni maquilles fallos ocurridos durante las pruebas o validaciones en los archivos `.md` ni en los resúmenes. Si una prueba, migración o verificación falla inicialmente y luego se corrige en tiempo real, es obligatorio dejar constancia explícita de qué falló, por qué ocurrió y cómo se solucionó, redactado en **lenguaje natural, claro y sin tecnicismos innecesarios** para que cualquier persona del equipo lo entienda (por ejemplo: *"Al probar el guardado de ubicación con el teclado abierto falló por falta de espacio en pantalla, pero se ajustó la altura del modal y volvió a pasar correctamente"*).