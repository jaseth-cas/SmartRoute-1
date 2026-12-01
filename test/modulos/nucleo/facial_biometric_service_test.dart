import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:smartroute_flutter/nucleo/servicios/facial_biometric_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_camera_types.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';

http.Response _jsonResp(http.Request req, Object? data, {int status = 200}) {
  return http.Response(
    data is String ? data : jsonEncode(data),
    status,
    headers: const {'content-type': 'application/json'},
    request: req,
  );
}

/// Genera una matriz determinística 16x16 con estructura facial simulada (frente, ojos, nariz, boca).
FacialFrameSample _buildFaceSampleA({
  double luminanceScale = 1.0,
  double luminanceShift = 0.0,
}) {
  final grid = List<double>.filled(256, 145.0);
  for (int y = 0; y < 16; y++) {
    for (int x = 0; x < 16; x++) {
      double value = 145.0;
      if (y < 4) {
        value = 185.0;
      } else if (y >= 4 && y <= 7) {
        final isEye = (x >= 3 && x <= 6) || (x >= 9 && x <= 12);
        final isBridge = x == 7 || x == 8;
        value = isEye ? 62.0 : (isBridge ? 196.0 : 155.0);
      } else if (y >= 8 && y <= 11) {
        value = (x >= 6 && x <= 9) ? 138.0 : 178.0;
      } else if (y >= 12 && y <= 13) {
        value = (x >= 5 && x <= 10) ? 72.0 : 158.0;
      } else {
        value = 166.0;
      }
      grid[y * 16 + x] =
          (value * luminanceScale + luminanceShift).clamp(0.0, 255.0);
    }
  }
  return FacialFrameSample(
    gridWidth: 16,
    gridHeight: 16,
    luminanceGrid: grid,
    hasFace: true,
    faceConfidence: 0.96,
    aspectRatio: 0.80,
    eyeDistanceRatio: 0.38,
    eyeToNoseRatio: 0.27,
    noseToMouthRatio: 0.23,
    source: 'test_camera_a',
  );
}

/// Genera un segundo patrón facial claramente distinto para pruebas negativas de comparación.
FacialFrameSample _buildFaceSampleB() {
  final base = _buildFaceSampleA().luminanceGrid;
  final grid = List<double>.filled(256, 120.0);
  for (int y = 0; y < 16; y++) {
    for (int x = 0; x < 16; x++) {
      final inv = 255.0 - base[y * 16 + x];
      final skew = x < 8 ? -32.0 : 32.0;
      grid[y * 16 + x] = (inv + skew).clamp(15.0, 240.0);
    }
  }
  return FacialFrameSample(
    gridWidth: 16,
    gridHeight: 16,
    luminanceGrid: grid,
    hasFace: true,
    faceConfidence: 0.94,
    aspectRatio: 1.05,
    eyeDistanceRatio: 0.22,
    eyeToNoseRatio: 0.44,
    noseToMouthRatio: 0.14,
    source: 'test_camera_b',
  );
}

FacialFrameSample _buildDarkFrame() {
  return FacialFrameSample(
    gridWidth: 16,
    gridHeight: 16,
    luminanceGrid: List<double>.filled(256, 12.0),
    hasFace: true,
    faceConfidence: 0.60,
    source: 'test_dark',
  );
}

void main() {
  group('Módulo Núcleo - FacialBiometricService', () {
    test(
      'extrae descriptor determinístico, aprueba mismo rostro con cambio de luz y rechaza rostro distinto',
      () {
        final service = FacialBiometricService();

        final extA1 = service.extractDescriptorFromFrame(_buildFaceSampleA());
        final extA2 = service.extractDescriptorFromFrame(
          _buildFaceSampleA(luminanceScale: 0.85, luminanceShift: 10.0),
        );
        final extB = service.extractDescriptorFromFrame(_buildFaceSampleB());
        final extDark = service.extractDescriptorFromFrame(_buildDarkFrame());

        expect(extA1.isUsable, isTrue);
        expect(extA1.descriptor, isNotNull);
        expect(extA1.descriptor!.dimensions, 36);
        expect(extA1.descriptor!.hash.length, 64);

        // Determinismo exacto para la misma entrada
        final extARepeat = service.extractDescriptorFromFrame(_buildFaceSampleA());
        expect(extARepeat.descriptor!.hash, extA1.descriptor!.hash);

        // Mismo rostro con variación moderada de iluminación -> similitud alta (>= umbral)
        final simSame = service.compararDescriptores(
          extA1.descriptor!,
          extA2.descriptor!,
        );
        expect(simSame, greaterThanOrEqualTo(FacialBiometricService.defaultApprovalThreshold));

        // Rostro distinto -> similitud baja (< umbral)
        final simDifferent = service.compararDescriptores(
          extA1.descriptor!,
          extB.descriptor!,
        );
        expect(simDifferent, lessThan(FacialBiometricService.defaultApprovalThreshold));

        // Captura demasiado oscura -> marcada como mala iluminación
        expect(extDark.isUsable, isFalse);
        expect(extDark.isLowLight, isTrue);
        expect(extDark.issueMessage, contains('Iluminación insuficiente'));
      },
    );

    test(
      'persiste registro biométrico, verifica positivo/negativo contra Supabase y permite revocación',
      () async {
        Map<String, dynamic> dbStudentRow = {
          'id': 1,
          'nombre': 'Mateo Gómez',
          'padre_nombre': 'Carlos Gómez',
          'padre_telefono': '+507 6300-4567',
          'padre_id': 'c0000000-0000-0000-0000-000000000003',
          'colegio': 'Colegio Ángel María Herrera',
          'direccion_recogida': 'Vía Sonadora Norte',
          'autobus_codigo': 'BUS-01',
          'orden': 1,
          'cuota_mensual': 65.0,
          'estado_pago': 'Al día',
          'biometria_facial_activa': false,
          'descriptor_facial': null,
          'biometria_registrada_en': null,
          'biometria_consentimiento_tutor': false,
        };

        final mockHttp = MockClient((req) async {
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'PATCH') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            dbStudentRow = {...dbStudentRow, ...body};
            return _jsonResp(req, dbStudentRow);
          }
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'GET') {
            return _jsonResp(req, dbStudentRow);
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );
        final service = FacialBiometricService(supabaseClient: supabase);

        final descriptorA =
            service.extractDescriptorFromFrame(_buildFaceSampleA()).descriptor!;

        // Sin consentimiento explícito del tutor debe rechazarse
        await expectLater(
          () => service.registrarBiometriaEstudiante(
            estudianteId: 1,
            descriptor: descriptorA,
            consentimientoTutor: false,
          ),
          throwsA(isA<StateError>()),
        );

        // Registro con consentimiento -> persiste en Supabase
        final registered = await service.registrarBiometriaEstudiante(
          estudianteId: 1,
          descriptor: descriptorA,
          consentimientoTutor: true,
        );
        expect(registered.active, isTrue);
        expect(registered.consentGranted, isTrue);
        expect(registered.registeredAt, isNotNull);
        expect(dbStudentRow['biometria_facial_activa'], isTrue);
        expect(dbStudentRow['descriptor_facial'], isA<Map<String, dynamic>>());

        // Verificación positiva contra descriptor persistido en Supabase
        final positive = await service.verificarRostroContraEstudiante(
          estudianteId: 1,
          captura: _buildFaceSampleA(luminanceScale: 0.90, luminanceShift: 6.0),
        );
        expect(positive.isApproved, isTrue);
        expect(positive.status, FacialVerificationStatus.approved);
        expect(positive.recommendsManualFallback, isFalse);

        // Verificación negativa contra descriptor persistido en Supabase
        final negative = await service.verificarRostroContraEstudiante(
          estudianteId: 1,
          captura: _buildFaceSampleB(),
        );
        expect(negative.isApproved, isFalse);
        expect(negative.status, FacialVerificationStatus.mismatch);
        expect(negative.recommendsManualFallback, isTrue);

        // Verificación con mala iluminación recomienda fallback manual
        final darkResult = await service.verificarRostroContraEstudiante(
          estudianteId: 1,
          captura: _buildDarkFrame(),
        );
        expect(darkResult.isApproved, isFalse);
        expect(darkResult.status, FacialVerificationStatus.lowLight);
        expect(darkResult.recommendsManualFallback, isTrue);

        // Revocación / eliminación de biometría
        final revoked = await service.eliminarBiometriaEstudiante(estudianteId: 1);
        expect(revoked.active, isFalse);
        expect(revoked.descriptor, isNull);
        expect(dbStudentRow['biometria_facial_activa'], isFalse);
        expect(dbStudentRow['descriptor_facial'], isNull);

        // Tras eliminar, verificar reporta notEnrolled
        final afterRevoke = await service.verificarRostroContraEstudiante(
          estudianteId: 1,
          captura: _buildFaceSampleA(),
        );
        expect(afterRevoke.status, FacialVerificationStatus.notEnrolled);
        expect(afterRevoke.recommendsManualFallback, isTrue);
      },
    );

    test(
      'tolera variación de distancia mediante candidatos multi-escala sin aceptar rostros distintos',
      () async {
        final service = FacialBiometricService();
        final baseSample = _buildFaceSampleA();
        final storedDescriptor =
            service.extractDescriptorFromFrame(baseSample).descriptor!;

        final mockHttp = MockClient((req) async {
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'GET') {
            return _jsonResp(req, {
              'id': 9,
              'biometria_facial_activa': true,
              'descriptor_facial': storedDescriptor.toJson(),
              'biometria_registrada_en': '2026-12-01T20:38:38Z',
              'biometria_consentimiento_tutor': true,
            });
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );
        final remoteService = FacialBiometricService(supabaseClient: supabase);

        // Simula captura principal ligeramente desplazada + candidato multi-escala alineado
        final shiftedPrimary = _buildFaceSampleB().luminanceGrid;
        final multiScaleMatch = FacialFrameSample(
          gridWidth: 16,
          gridHeight: 16,
          luminanceGrid: shiftedPrimary,
          candidateLuminanceGrids: [
            _buildFaceSampleA(luminanceScale: 0.92, luminanceShift: 5.0)
                .luminanceGrid,
          ],
          hasFace: true,
          faceConfidence: 0.96,
          aspectRatio: 0.80,
          eyeDistanceRatio: 0.38,
          eyeToNoseRatio: 0.27,
          noseToMouthRatio: 0.23,
          source: 'mlkit_face_rgba',
        );

        final approved = await remoteService.verificarRostroContraEstudiante(
          estudianteId: 9,
          captura: multiScaleMatch,
        );
        expect(approved.isApproved, isTrue);

        // Candidatos de otra persona siguen siendo rechazados
        final impostorMultiScale = FacialFrameSample(
          gridWidth: 16,
          gridHeight: 16,
          luminanceGrid: _buildFaceSampleB().luminanceGrid,
          candidateLuminanceGrids: [_buildFaceSampleB().luminanceGrid],
          hasFace: true,
          faceConfidence: 0.95,
          aspectRatio: 1.05,
          eyeDistanceRatio: 0.22,
          eyeToNoseRatio: 0.44,
          noseToMouthRatio: 0.14,
          source: 'mlkit_face_rgba',
        );
        final rejected = await remoteService.verificarRostroContraEstudiante(
          estudianteId: 9,
          captura: impostorMultiScale,
        );
        expect(rejected.isApproved, isFalse);
        expect(rejected.status, FacialVerificationStatus.mismatch);
      },
    );

    test(
      'extrae muestra 16x16 desde plano Y NV21 con rotación Android 270° y valida geometría ML Kit',
      () {
        const rawW = 64;
        const rawH = 48;
        final yPlane = Uint8List(rawW * rawH);
        for (int ry = 0; ry < rawH; ry++) {
          for (int rx = 0; rx < rawW; rx++) {
            final idx = ry * rawW + rx;
            final isEyeBand = rx >= 30 && rx <= 44;
            final isEyeSpot = (ry >= 12 && ry <= 19) || (ry >= 28 && ry <= 35);
            yPlane[idx] = (isEyeBand && isEyeSpot) ? 55 : 175;
          }
        }

        final sample = FacialFrameSample.fromNv21YPlane(
          yPlaneBytes: yPlane,
          rawWidth: rawW,
          rawHeight: rawH,
          bytesPerRow: rawW,
          rotationDegrees: 270,
          cropLeftRatio: 0.15,
          cropTopRatio: 0.15,
          cropWidthRatio: 0.70,
          cropHeightRatio: 0.70,
          includeMultiScaleCandidates: true,
        );

        expect(sample.hasFace, isTrue);
        expect(sample.luminanceGrid.length, 256);
        expect(sample.candidateLuminanceGrids.length, 2);
        expect(sample.source, 'mlkit_stream_nv21');

        final service = FacialBiometricService();
        final ext = service.extractDescriptorFromFrame(sample);
        expect(ext.isUsable, isTrue);
        expect(ext.descriptor, isNotNull);
        expect(ext.descriptor!.dimensions, 36);

        final noFace = RealFaceDetectionResult.noFace();
        expect(noFace.hasFace, isFalse);
        expect(noFace.hasRealGeometry, isFalse);

        const withMlKit = RealFaceDetectionResult(
          hasFace: true,
          isNoseAligned: true,
          confidence: 0.96,
          faceX: 0.50,
          faceY: 0.48,
          faceWidth: 0.44,
          faceHeight: 0.46,
          status: 'FACE_CENTERED_MLKIT',
          normalizedBoundingBox: Rect.fromLTRB(0.28, 0.25, 0.72, 0.71),
          normalizedLandmarks: {
            'leftEye': Offset(0.42, 0.42),
            'rightEye': Offset(0.58, 0.42),
            'noseBase': Offset(0.50, 0.52),
            'bottomMouth': Offset(0.50, 0.63),
          },
          imageAspectRatio: 0.75,
          isMirrored: true,
        );
        expect(withMlKit.hasRealGeometry, isTrue);
      },
    );
  });
}
