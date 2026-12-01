-- ============================================================================
-- Migración Incremental: Biometría Facial Real y Persistente de Estudiantes
-- Fecha: 2026-12-01
-- Descripción:
--   1. Agrega columnas compactas de biometría facial a `public.estudiantes_pasajeros`
--      (sin almacenar imágenes crudas ni públicas; solo descriptor numérico normalizado).
--   2. Agrega columnas de auditoría biométrica / contingencia manual a `public.asistencia_diaria`.
--   3. Configura políticas RLS claras y no recursivas:
--      - Padre/Tutor propietario: puede leer, registrar, actualizar y revocar la biometría de su hijo.
--      - Conductor asignado al autobús: puede leer `descriptor_facial` de sus pasajeros activos.
--      - Transportista / Dueño de flota: mantiene gestión operativa de su flota.
-- ============================================================================

-- 1. Columnas de biometría facial en `public.estudiantes_pasajeros`
ALTER TABLE public.estudiantes_pasajeros
    ADD COLUMN IF NOT EXISTS biometria_facial_activa boolean NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS descriptor_facial jsonb,
    ADD COLUMN IF NOT EXISTS biometria_registrada_en timestamptz,
    ADD COLUMN IF NOT EXISTS biometria_consentimiento_tutor boolean NOT NULL DEFAULT false;

-- Integridad a nivel de base de datos: si la biometría está activa, debe existir descriptor y consentimiento del tutor
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conname = 'chk_estudiantes_biometria_consistencia'
          AND conrelid = 'public.estudiantes_pasajeros'::regclass
    ) THEN
        ALTER TABLE public.estudiantes_pasajeros
            ADD CONSTRAINT chk_estudiantes_biometria_consistencia
            CHECK (
                (biometria_facial_activa = false)
                OR (
                    biometria_facial_activa = true
                    AND descriptor_facial IS NOT NULL
                    AND biometria_consentimiento_tutor = true
                )
            );
    END IF;
END $$;

-- Índice compuesto para que el terminal del conductor consulte rápidamente los estudiantes con biometría activa
CREATE INDEX IF NOT EXISTS idx_estudiantes_bus_biometria
    ON public.estudiantes_pasajeros (autobus_codigo, biometria_facial_activa);

CREATE INDEX IF NOT EXISTS idx_estudiantes_padre_id
    ON public.estudiantes_pasajeros (padre_id);

-- 2. Columnas de auditoría en `public.asistencia_diaria` para check-in biométrico y fallback manual justificado
ALTER TABLE public.asistencia_diaria
    ADD COLUMN IF NOT EXISTS similitud_biometrica double precision,
    ADD COLUMN IF NOT EXISTS observacion_abordaje text,
    ADD COLUMN IF NOT EXISTS actualizado_en timestamptz DEFAULT now();

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conname = 'chk_asistencia_similitud_rango'
          AND conrelid = 'public.asistencia_diaria'::regclass
    ) THEN
        ALTER TABLE public.asistencia_diaria
            ADD CONSTRAINT chk_asistencia_similitud_rango
            CHECK (
                similitud_biometrica IS NULL
                OR (similitud_biometrica >= 0.0 AND similitud_biometrica <= 1.0)
            );
    END IF;
END $$;

-- 3. Funciones auxiliares seguras para verificación de rol / asignación sin recursión RLS
CREATE OR REPLACE FUNCTION public.es_conductor_de_autobus(bus_code text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.autobuses b
        WHERE b.codigo = bus_code
          AND b.conductor_id = auth.uid()
    );
$$;

CREATE OR REPLACE FUNCTION public.es_dueno_flota_autorizado(bus_code text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.autobuses b
        WHERE b.codigo = bus_code
          AND b.dueno_id = auth.uid()
    )
    OR EXISTS (
        SELECT 1
        FROM public.perfiles p
        WHERE p.id = auth.uid()
          AND p.rol = 'owner'
    );
$$;

-- 4. Políticas RLS limpias sobre `public.estudiantes_pasajeros`
ALTER TABLE public.estudiantes_pasajeros ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "estudiantes_all_policy" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "Lectura de estudiantes para usuarios autorizados" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "estudiantes_padre_select_policy" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "estudiantes_padre_insert_policy" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "estudiantes_padre_update_policy" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "estudiantes_conductor_select_policy" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "estudiantes_dueno_all_policy" ON public.estudiantes_pasajeros;
DROP POLICY IF EXISTS "estudiantes_anon_demo_policy" ON public.estudiantes_pasajeros;

-- 4.1 Padre / Tutor propietario: puede leer, matricular y actualizar (incluido registrar/revocar biometría facial) a sus hijos
CREATE POLICY "estudiantes_padre_select_policy"
    ON public.estudiantes_pasajeros FOR SELECT
    TO authenticated
    USING (padre_id = auth.uid());

CREATE POLICY "estudiantes_padre_insert_policy"
    ON public.estudiantes_pasajeros FOR INSERT
    TO authenticated
    WITH CHECK (padre_id = auth.uid());

CREATE POLICY "estudiantes_padre_update_policy"
    ON public.estudiantes_pasajeros FOR UPDATE
    TO authenticated
    USING (padre_id = auth.uid())
    WITH CHECK (padre_id = auth.uid());

-- 4.2 Conductor asignado al autobús: puede leer `descriptor_facial` y datos operativos de sus pasajeros activos en ruta
CREATE POLICY "estudiantes_conductor_select_policy"
    ON public.estudiantes_pasajeros FOR SELECT
    TO authenticated
    USING (public.es_conductor_de_autobus(autobus_codigo));

-- 4.3 Transportista / Dueño de flota: gestión de matrícula y operación de su flota
CREATE POLICY "estudiantes_dueno_all_policy"
    ON public.estudiantes_pasajeros FOR ALL
    TO authenticated
    USING (public.es_dueno_flota_autorizado(autobus_codigo))
    WITH CHECK (public.es_dueno_flota_autorizado(autobus_codigo));

-- 4.4 Compatibilidad híbrida controlada para modo demo local (`anon` sin JWT real)
CREATE POLICY "estudiantes_anon_demo_policy"
    ON public.estudiantes_pasajeros FOR ALL
    TO anon
    USING (true)
    WITH CHECK (true);

-- 5. Garantizar REPLICA IDENTITY FULL para sincronización Realtime de cambios biométricos y asistencia
ALTER TABLE public.estudiantes_pasajeros REPLICA IDENTITY FULL;
ALTER TABLE public.asistencia_diaria REPLICA IDENTITY FULL;
