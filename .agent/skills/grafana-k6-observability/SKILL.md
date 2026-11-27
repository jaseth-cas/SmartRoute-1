---
name: grafana-k6-observability
description: Configure and maintain Grafana Cloud OpenTelemetry (OTLP) instrumentation and Grafana k6 load testing scripts for SmartRoute Flutter (Supabase local REST/Auth and OSRM routing). Use whenever setting up k6 scripts, Grafana Cloud exporters, performance thresholds, or load testing documentation.
---

# Grafana Cloud & k6 Performance Engineering

Maintain a clean, isolated, and secure Grafana k6 + Grafana Cloud OpenTelemetry (OTLP) setup for SmartRoute Flutter without polluting Dart/Flutter source directories or exposing credentials.

## Isolation & Security Rules

1. **Strict Directory Isolation:**
   - Keep all k6 scripts, environment templates, and documentation inside `load_tests/k6/` at the repository root.
   - Never place `.js` files or k6 artifacts inside `lib/` or `test/` so `flutter analyze`, `flutter test`, and SonarQube Quality Gate remain unaffected.
2. **Zero Hardcoded Grafana or Supabase Secrets:**
   - Never commit Grafana Cloud tokens (`glc_...`), Base64 `Authorization=Basic` headers, or Supabase keys into `.js` files, `.env.example`, or `.md` documentation.
   - Load all endpoints and credentials dynamically via `__ENV` variables (`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `OSRM_URL`) and standard OpenTelemetry environment variables (`K6_OTEL_EXPORTER_OTLP_ENDPOINT`, `K6_OTEL_EXPORTER_OTLP_HEADERS`, `K6_OTEL_SERVICE_NAME`).
   - Ensure `load_tests/k6/.env` and `load_tests/k6/results/` are listed in `.gitignore`.

## SmartRoute k6 Standards

1. **Grounded Endpoints & Demo Users:**
   - Inspect `supabase/config.toml`, `supabase/migrations/`, and `lib/nucleo/servicios/osrm_routing_service.dart` before writing load scripts so endpoints, table names (`public.perfiles`, `public.autobuses`, `public.estudiantes_pasajeros`, `public.asistencia_diaria`), and demo accounts match the real repository.
2. **Realistic Thresholds & Penonomé Context:**
   - Set explicit `thresholds` (`http_req_failed: ['rate<0.01']`, `http_req_duration: ['p(95)<500']` for local Supabase REST calls) and use realistic Penonomé, Coclé coordinates (~8.5° N, -80.3° W) for OSRM routing load checks.
3. **Grafana Cloud OTLP Export:**
   - Configure scripts and docs to export metrics to Grafana Cloud via `-o experimental-opentelemetry` using `http/protobuf` without requiring any code changes inside the script body.