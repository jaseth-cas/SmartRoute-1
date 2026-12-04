import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:smartroute_flutter/modulos/autenticacion/datos/session_manager.dart';
import 'package:smartroute_flutter/modulos/padre/vistas/student_facial_biometrics_screen.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_biometric_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_camera_types.dart';
import 'package:smartroute_flutter/nucleo/servicios/student_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';
import 'package:smartroute_flutter/nucleo/widgets/facial_biometric_scanner_panel.dart';

http.Response _jsonResp(http.Request req, Object? data, {int status = 200}) {
  return http.Response(
    data is String ? data : jsonEncode(data),
    status,
    headers: const {'content-type': 'application/json'},
    request: req,
  );
}

RealFaceDetectionResult _mockMlKitCenteredFace() {
  return const RealFaceDetectionResult(
    hasFace: true,
    isNoseAligned: true,
    confidence: 0.96,
    faceX: 0.50,
    faceY: 0.44,
    faceWidth: 0.46,
    faceHeight: 0.42,
    status: 'FACE_CENTERED_MLKIT',
    normalizedBoundingBox: Rect.fromLTRB(0.27, 0.23, 0.73, 0.65),
    normalizedLandmarks: {
      'leftEye': Offset(0.41, 0.37),
      'rightEye': Offset(0.59, 0.37),
      'noseBase': Offset(0.50, 0.46),
      'leftMouth': Offset(0.43, 0.55),
      'rightMouth': Offset(0.57, 0.55),
      'bottomMouth': Offset(0.50, 0.58),
      'leftCheek': Offset(0.36, 0.47),
      'rightCheek': Offset(0.64, 0.47),
      'leftEar': Offset(0.29, 0.43),
      'rightEar': Offset(0.71, 0.43),
    },
    normalizedContours: {
      'face': [
        Offset(0.50, 0.24),
        Offset(0.66, 0.30),
        Offset(0.72, 0.44),
        Offset(0.65, 0.58),
        Offset(0.50, 0.64),
        Offset(0.35, 0.58),
        Offset(0.28, 0.44),
        Offset(0.34, 0.30),
      ],
      'noseBridge': [Offset(0.50, 0.36), Offset(0.50, 0.46)],
      'noseBottom': [Offset(0.46, 0.47), Offset(0.50, 0.48), Offset(0.54, 0.47)],
    },
    imageAspectRatio: 0.75,
    isMirrored: true,
  );
}

class _MockParentCameraAdapter implements FacialCameraAdapter {
  bool _initialized = false;
  FacialFrameSample nextSample;
  RealFaceDetectionResult nextDetection;

  _MockParentCameraAdapter({
    required this.nextSample,
    RealFaceDetectionResult? initialDetection,
  }) : nextDetection = initialDetection ?? _mockMlKitCenteredFace();

  @override
  bool get isInitialized => _initialized;

  @override
  Future<bool> requestCameraPermissionAndInit() async {
    _initialized = true;
    return true;
  }

  @override
  RealFaceDetectionResult analyzeCurrentFrame() => nextDetection;

  @override
  Future<FacialFrameSample?> captureBiometricSample() async => nextSample;

  @override
  Widget buildPreviewWidget({Widget? fallback}) =>
      const Center(child: Text('MOCK CAMERA PREVIEW'));

  @override
  void stop() {
    _initialized = false;
  }
}

FacialFrameSample _sampleFace({required bool variantB}) {
  final grid = List<double>.filled(256, 145.0);
  for (int y = 0; y < 16; y++) {
    for (int x = 0; x < 16; x++) {
      double value = 145.0;
      if (y < 4) {
        value = 188.0;
      } else if (y >= 4 && y <= 7) {
        final isEye = (x >= 3 && x <= 6) || (x >= 9 && x <= 12);
        value = isEye ? 60.0 : 180.0;
      } else if (y >= 12 && y <= 13) {
        value = (x >= 5 && x <= 10) ? 70.0 : 162.0;
      } else {
        value = 165.0;
      }
      if (variantB) {
        value = (255.0 - value + (x < 8 ? -30.0 : 30.0)).clamp(15.0, 240.0);
      }
      grid[y * 16 + x] = value;
    }
  }
  return FacialFrameSample(
    gridWidth: 16,
    gridHeight: 16,
    luminanceGrid: grid,
    hasFace: true,
    faceConfidence: 0.96,
    aspectRatio: variantB ? 1.04 : 0.80,
    eyeDistanceRatio: variantB ? 0.22 : 0.37,
    eyeToNoseRatio: variantB ? 0.43 : 0.27,
    noseToMouthRatio: variantB ? 0.14 : 0.23,
  );
}

Future<void> _ensureBindings() async {
  GoogleFonts.config.allowRuntimeFetching = false;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/shared_preferences'),
    (MethodCall methodCall) async {
      if (methodCall.method == 'getAll') return <String, Object>{};
      return true;
    },
  );
  try {
    Supabase.instance;
  } catch (_) {
    await Supabase.initialize(
      url: SupabaseConfig.supabaseUrl,
      publishableKey: SupabaseConfig.anonKey,
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        autoRefreshToken: false,
      ),
      httpClient: MockClient((req) async => _jsonResp(req, [])),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_ensureBindings);

  group('Módulo Padre - Gestión de Biometría Facial Full-Screen y ML Kit', () {
    testWidgets(
      'permite registrar huella facial con consentimiento, probar verificación y revocar en Supabase',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        int patchCount = 0;
        Map<String, dynamic> dbRow = {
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
              req.method == 'GET') {
            return _jsonResp(req, dbRow);
          }
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'PATCH') {
            patchCount++;
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            dbRow = {...dbRow, ...body};
            return _jsonResp(req, dbRow);
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );

        final biometricService = FacialBiometricService(supabaseClient: supabase);
        final mockCamera = _MockParentCameraAdapter(
          nextSample: _sampleFace(variantB: false),
        );
        final student = StudentPassengerMock.fromMap(dbRow);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SessionManager()
                  ..loginWithSupabase(
                    userId: 'c0000000-0000-0000-0000-000000000003',
                    name: 'Padre de Familia',
                    email: 'padre1@smartroute.com',
                    role: UserRole.student,
                    token: 'test.student.jwt',
                  ),
              ),
              Provider(create: (_) => StudentService(supabaseClient: supabase)),
              Provider.value(value: biometricService),
            ],
            child: MaterialApp(
              home: StudentFacialBiometricsScreen(
                student: student,
                biometricService: biometricService,
                cameraAdapter: mockCamera,
              ),
            ),
          ),
        );

        for (int i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Estado inicial en vista inmersiva a pantalla completa
        expect(find.byType(FacialBiometricScannerPanel), findsOneWidget);
        expect(find.text('Pendiente de registro'), findsOneWidget);
        expect(find.text('REGISTRAR HUELLA FACIAL'), findsOneWidget);

        // Aceptar consentimiento del padre/tutor
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump(const Duration(milliseconds: 120));

        // Registrar huella facial con rostro centrado detectado por ML Kit
        final registerBtn = find.byKey(const Key('parent_facial_register_button'));
        await tester.ensureVisible(registerBtn);
        await tester.tap(registerBtn);
        for (int i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(patchCount, 1);
        expect(dbRow['biometria_facial_activa'], isTrue);
        expect(dbRow['biometria_consentimiento_tutor'], isTrue);
        expect(dbRow['descriptor_facial'], isNotNull);
        expect(find.text('Biometría activa'), findsOneWidget);
        expect(find.text('PROBAR VERIFICACIÓN FACIAL'), findsOneWidget);

        // Probar verificación positiva (mismo rostro)
        final testBtn = find.byKey(const Key('parent_facial_test_button'));
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.textContaining('PRUEBA EXITOSA'), findsOneWidget);

        // Probar verificación negativa (otro rostro)
        mockCamera.nextSample = _sampleFace(variantB: true);
        await tester.tap(testBtn);
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.textContaining('PRUEBA NO COINCIDE'), findsOneWidget);

        // Permitir que el SnackBar flotante termine de ocultarse antes de revocar
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 300));

        // Revocar / eliminar registro biométrico
        final deleteBtn = find.byKey(const Key('parent_facial_delete_button'));
        await tester.ensureVisible(deleteBtn);
        await tester.tap(deleteBtn);
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.tap(find.text('Eliminar registro'));
        for (int i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(patchCount, 2);
        expect(dbRow['biometria_facial_activa'], isFalse);
        expect(dbRow['descriptor_facial'], isNull);
        expect(find.text('Pendiente de registro'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'muestra BUSCANDO ROSTRO sin nodos ni registro habilitado hasta detectar rostro centrado real en 360px',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        Map<String, dynamic> dbRow = {
          'id': 9,
          'nombre': 'Jaseth Estudiante',
          'padre_nombre': 'Jaseth Tutor',
          'padre_telefono': '+507 6000-1234',
          'padre_id': 'c0000000-0000-0000-0000-000000000003',
          'colegio': 'Colegio Ángel María Herrera',
          'direccion_recogida': 'Penonomé Centro',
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
              req.method == 'GET') {
            return _jsonResp(req, dbRow);
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );

        final biometricService = FacialBiometricService(supabaseClient: supabase);
        final mockCamera = _MockParentCameraAdapter(
          nextSample: _sampleFace(variantB: false),
          initialDetection: RealFaceDetectionResult.noFace(),
        );
        final student = StudentPassengerMock.fromMap(dbRow);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SessionManager()
                  ..loginWithSupabase(
                    userId: 'c0000000-0000-0000-0000-000000000003',
                    name: 'Padre de Familia',
                    email: 'padre1@smartroute.com',
                    role: UserRole.student,
                    token: 'test.student.jwt',
                  ),
              ),
              Provider(create: (_) => StudentService(supabaseClient: supabase)),
              Provider.value(value: biometricService),
            ],
            child: MaterialApp(
              home: StudentFacialBiometricsScreen(
                student: student,
                biometricService: biometricService,
                cameraAdapter: mockCamera,
              ),
            ),
          ),
        );

        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Full-screen sin overflow en 360px y botón X presente
        final scannerPanel = tester.widget<FacialBiometricScannerPanel>(
          find.byType(FacialBiometricScannerPanel),
        );
        expect(scannerPanel.height, isNull);
        expect(find.byKey(const Key('parent_facial_close_button')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Sin rostro detectado: muestra "BUSCANDO ROSTRO...", NO pinta nodos en el aire
        expect(find.text('BUSCANDO ROSTRO...'), findsWidgets);
        expect(find.byKey(const Key('facial_mesh_custom_paint')), findsNothing);

        // Incluso aceptando consentimiento, el botón de registro sigue deshabilitado sin rostro
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump(const Duration(milliseconds: 120));
        final disabledBtn = tester.widget<FilledButton>(
          find.byKey(const Key('parent_facial_register_button')),
        );
        expect(disabledBtn.onPressed, isNull);

        // Ahora ML Kit detecta un rostro real centrado con landmarks y contornos
        mockCamera.nextDetection = _mockMlKitCenteredFace();
        for (int i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 130));
        }

        // Los nodos se anclan al rostro real con RealFaceMeshOverlayPainter y se habilita el registro
        final meshPaintFinder = find.byKey(const Key('facial_mesh_custom_paint'));
        expect(meshPaintFinder, findsOneWidget);
        final meshPaint = tester.widget<CustomPaint>(meshPaintFinder);
        expect(meshPaint.painter, isA<RealFaceMeshOverlayPainter>());

        final enabledBtn = tester.widget<FilledButton>(
          find.byKey(const Key('parent_facial_register_button')),
        );
        expect(enabledBtn.onPressed, isNotNull);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
