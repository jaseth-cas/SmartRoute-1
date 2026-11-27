# 📊 Pruebas de Carga k6 + Grafana Cloud (OTLP)

Esta carpeta aísla los scripts de **Grafana k6** fuera de `lib/` y `test/` para no afectar `flutter analyze`, `flutter test` ni el Quality Gate de SonarQube.

## 1. Configurar credenciales locales (`.env`)
1. Copia la plantilla predeterminada a `.env` dentro de `load_tests/k6/`:
   ```powershell
   Copy-Item load_tests/k6/grafana_k6_config.txt load_tests/k6/.env
   ```
2. Edita `load_tests/k6/.env` y reemplaza `<TU_CREDENCIAL_BASE64>` en `K6_OTEL_HEADERS=Authorization=Basic <TU_CREDENCIAL_BASE64>`.
   > El archivo `load_tests/k6/.env` está protegido en `.gitignore` y nunca debe subirse al repositorio.

## 2. Enviar la primera señal de prueba a Grafana Cloud

### Opción A: Con Docker (`grafana/k6`)
```powershell
docker run --rm `
  --env-file load_tests/k6/.env `
  -e SUPABASE_URL=http://host.docker.internal:54321 `
  -v "${PWD}/load_tests/k6:/scripts" `
  grafana/k6 run -o opentelemetry /scripts/smoke_grafana.js
```

### Opción B: Con `k6` instalado en Windows
```powershell
Get-Content load_tests/k6/.env | ForEach-Object {
  if ($_ -match '^\s*([^#][^=]+)=(.*)$') {
    [Environment]::SetEnvironmentVariable($matches[1].Trim(), $matches[2].Trim(), 'Process')
  }
}

k6 run -o opentelemetry load_tests/k6/smoke_grafana.js
```

Las métricas de latencia (`http_req_duration`), tasa de éxito (`checks`) y errores (`http_req_failed`) se exportarán vía **OTLP HTTP** a Grafana Cloud bajo el servicio `smartroute-k6`.
