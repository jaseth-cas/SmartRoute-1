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
import 'package:smartroute_flutter/modulos/conductor/vistas/facial_checkin_screen.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/attendance_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/bus_service.dart';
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

RealFaceDetectionResult _mockDriverMlKitFace() {
  return const RealFaceDetectionResult(
    hasFace: true,
    isNoseAligned: true,
    confidence: 0.97,
    faceX: 0.50,
    faceY: 0.48,
    faceWidth: 0.46,
    faceHeight: 0.44,
    status: 'FACE_CENTERED_MLKIT',
    normalizedBoundingBox: Rect.fromLTRB(0.27, 0.26, 0.73, 0.70),
    normalizedLandmarks: {
      'leftEye': Offset(0.41, 0.40),
      'rightEye': Offset(0.59, 0.40),
      'noseBase': Offset(0.50, 0.49),
      'leftMouth': Offset(0.43, 0.59),
      'rightMouth': Offset(0.57, 0.59),
      'bottomMouth': Offset(0.50, 0.62),
      'leftCheek': Offset(0.36, 0.50),
      'rightCheek': Offset(0.64, 0.50),
    },
    normalizedContours: {
      'face': [
        Offset(0.50, 0.27),
        Offset(0.66, 0.33),
        Offset(0.72, 0.48),
        Offset(0.65, 0.62),
        Offset(0.50, 0.69),
        Offset(0.35, 0.62),
        Offset(0.28, 0.48),
        Offset(0.34, 0.33),
      ],
    },
    imageAspectRatio: 0.75,
    isMirrored: true,
  );
}

class _MockDriverCameraAdapter implements FacialCameraAdapter {
  bool _initialized = false;
  FacialFrameSample nextSample;
  RealFaceDetectionResult nextDetection;

  _MockDriverCameraAdapter({
    required this.nextSample,
    RealFaceDetectionResult? initialDetection,
  }) : nextDetection = initialDetection ?? _mockDriverMlKitFace();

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
      const Center(child: Text('MOCK DRIVER CAMERA'));

  @override
  void stop() {
    _initialized = false;
  }
}

FacialFrameSample _driverSampleFace({required bool isImpostor}) {
  final grid = List<double>.filled(256, 145.0);
  for (int y = 0; y < 16; y++) {
    for (int x = 0; x < 16; x++) {
      double value = 145.0;
      if (y < 4) {
        value = 190.0;
      } else if (y >= 4 && y <= 7) {
        final isEye = (x >= 3 && x <= 6) || (x >= 9 && x <= 12);
        value = isEye ? 58.0 : 182.0;
      } else if (y >= 12 && y <= 13) {
        value = (x >= 5 && x <= 10) ? 68.0 : 160.0;
      } else {
        value = 166.0;
      }
      if (isImpostor) {
        value = (255.0 - value + (x < 8 ? -34.0 : 34.0)).clamp(15.0, 240.0);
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
    aspectRatio: isImpostor ? 1.06 : 0.80,
    eyeDistanceRatio: isImpostor ? 0.21 : 0.37,
    eyeToNoseRatio: isImpostor ? 0.44 : 0.27,
    noseToMouthRatio: isImpostor ? 0.13 : 0.23,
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

  group('Módulo Conductor - Check-in Facial Real y Fallback Manual', () {
    testWidgets(
      'verifica rostro real contra descriptor persistido y guarda asistencia biometrico_facial',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final localExtractor = FacialBiometricService();
        final mateoDescriptor = localExtractor
            .extractDescriptorFromFrame(_driverSampleFace(isImpostor: false))
            .descriptor!;

        Map<String, dynamic>? savedAttendancePayload;
        bool notificationSent = false;

        final mateoRow = {
          'id': 1,
          'nombre': 'Mateo Gómez',
          'padre_nombre': 'Carlos Gómez',
          'padre_telefono': '+507 6300-4567',
          'colegio': 'Colegio Ángel María Herrera',
          'direccion_recogida': 'Vía Sonadora',
          'autobus_codigo': 'BUS-01',
          'orden': 1,
          'cuota_mensual': 65.0,
          'estado_pago': 'Al día',
          'biometria_facial_activa': true,
          'descriptor_facial': mateoDescriptor.toJson(),
          'biometria_registrada_en': '2026-12-01T12:00:00Z',
          'biometria_consentimiento_tutor': true,
        };

        final sofiaRow = {
          'id': 2,
          'nombre': 'Sofía Ramírez',
          'padre_nombre': 'Elena Ramírez',
          'padre_telefono': '+507 6310-9876',
          'colegio': 'Colegio San Agustín',
          'direccion_recogida': 'Miraflores',
          'autobus_codigo': 'BUS-01',
          'orden': 2,
          'cuota_mensual': 65.0,
          'estado_pago': 'Al día',
          'biometria_facial_activa': false,
          'descriptor_facial': null,
          'biometria_registrada_en': null,
          'biometria_consentimiento_tutor': false,
        };

        final mockHttp = MockClient((req) async {
          final wantsObject =
              (req.headers['accept'] ?? '').contains('vnd.pgrst.object+json');
          if (req.url.path == '/rest/v1/autobuses') {
            return _jsonResp(req, [
              {
                'id': 1,
                'codigo': 'BUS-01',
                'placa': 'TBX-492',
                'modelo': 'Toyota Coaster',
                'capacidad': 16,
                'asientos_ocupados': 2,
                'estado': 'En recorrido',
                'conductor_id': 'b0000000-0000-0000-0000-000000000002',
                'colegio_asignado': 'Colegio Ángel María Herrera',
              },
            ]);
          }
          if (req.url.path == '/rest/v1/perfiles') {
            return _jsonResp(req, [
              {
                'id': 'b0000000-0000-0000-0000-000000000002',
                'nombre': 'Carlos Conductor',
              },
            ]);
          }
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'GET') {
            if (wantsObject || req.url.queryParameters['id'] == 'eq.1') {
              return _jsonResp(req, mateoRow);
            }
            return _jsonResp(req, [mateoRow, sofiaRow]);
          }
          if (req.url.path == '/rest/v1/asistencia_diaria' &&
              req.method == 'POST') {
            savedAttendancePayload =
                jsonDecode(req.body) as Map<String, dynamic>;
            return _jsonResp(req, [savedAttendancePayload], status: 201);
          }
          if (req.url.path == '/rest/v1/notificaciones' &&
              req.method == 'POST') {
            notificationSent = true;
            return _jsonResp(req, [jsonDecode(req.body)], status: 201);
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );

        final camera = _MockDriverCameraAdapter(
          nextSample: _driverSampleFace(isImpostor: false),
        );
        final biometricService = FacialBiometricService(supabaseClient: supabase);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SessionManager()
                  ..loginWithSupabase(
                    userId: 'b0000000-0000-0000-0000-000000000002',
                    name: 'Conductor Principal',
                    email: 'conductor@smartroute.com',
                    role: UserRole.driver,
                    token: 'test.driver.jwt',
                  ),
              ),
              Provider(create: (_) => BusService(supabaseClient: supabase)),
              Provider(create: (_) => StudentService(supabaseClient: supabase)),
              Provider(create: (_) => AttendanceService(supabaseClient: supabase)),
              Provider.value(value: biometricService),
            ],
            child: MaterialApp(
              home: FacialCheckinScreen(
                biometricService: biometricService,
                cameraAdapter: camera,
                autoReturnOnSuccess: false,
              ),
            ),
          ),
        );

        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        // Verifica que carga el manifiesto del bus con badges de estado biométrico
        expect(find.text('Mateo Gómez'), findsOneWidget);
        expect(find.text('Sofía Ramírez'), findsOneWidget);
        expect(find.text('Huella registrada'), findsOneWidget);
        expect(find.text('Sin biometría'), findsOneWidget);

        // Inicia escaneo biométrico para Mateo Gómez (espera a que cargue el 100% de nodos)
        final startBtn = find.text('PERMITIR CÁMARA & INICIAR SCAN');
        await tester.ensureVisible(startBtn);
        await tester.tap(startBtn);
        for (int i = 0; i < 28; i++) {
          await tester.pump(const Duration(milliseconds: 130));
        }

        // Debe confirmar identidad real y registrar asistencia en Supabase
        expect(savedAttendancePayload, isNotNull);
        expect(savedAttendancePayload!['estudiante_id'], 1);
        expect(savedAttendancePayload!['estado'], 'onboard');
        expect(
          savedAttendancePayload!['metodo_abordaje'],
          AttendanceService.methodFacialBiometric,
        );
        expect(
          (savedAttendancePayload!['similitud_biometrica'] as num).toDouble(),
          greaterThanOrEqualTo(FacialBiometricService.defaultApprovalThreshold),
        );
        expect(notificationSent, isTrue);
        expect(find.text('ESTUDIANTE VERIFICADO'), findsOneWidget);
        expect(find.text('ABORDAJE CONFIRMADO ✓'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'rechaza rostro que no coincide y permite check-in manual justificado en asistencia_diaria',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final localExtractor = FacialBiometricService();
        final mateoDescriptor = localExtractor
            .extractDescriptorFromFrame(_driverSampleFace(isImpostor: false))
            .descriptor!;

        Map<String, dynamic>? manualAttendancePayload;

        final mateoRow = {
          'id': 1,
          'nombre': 'Mateo Gómez',
          'padre_nombre': 'Carlos Gómez',
          'padre_telefono': '+507 6300-4567',
          'colegio': 'Colegio Ángel María Herrera',
          'direccion_recogida': 'Vía Sonadora',
          'autobus_codigo': 'BUS-01',
          'orden': 1,
          'cuota_mensual': 65.0,
          'estado_pago': 'Al día',
          'biometria_facial_activa': true,
          'descriptor_facial': mateoDescriptor.toJson(),
          'biometria_registrada_en': '2026-12-01T12:00:00Z',
          'biometria_consentimiento_tutor': true,
        };

        final mockHttp = MockClient((req) async {
          final wantsObject =
              (req.headers['accept'] ?? '').contains('vnd.pgrst.object+json');
          if (req.url.path == '/rest/v1/autobuses') {
            return _jsonResp(req, [
              {
                'id': 1,
                'codigo': 'BUS-01',
                'placa': 'TBX-492',
                'modelo': 'Toyota Coaster',
                'capacidad': 16,
                'asientos_ocupados': 1,
                'estado': 'En recorrido',
                'conductor_id': 'b0000000-0000-0000-0000-000000000002',
                'colegio_asignado': 'Colegio Ángel María Herrera',
              },
            ]);
          }
          if (req.url.path == '/rest/v1/perfiles') {
            return _jsonResp(req, [
              {
                'id': 'b0000000-0000-0000-0000-000000000002',
                'nombre': 'Carlos Conductor',
              },
            ]);
          }
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'GET') {
            if (wantsObject || req.url.queryParameters['id'] == 'eq.1') {
              return _jsonResp(req, mateoRow);
            }
            return _jsonResp(req, [mateoRow]);
          }
          if (req.url.path == '/rest/v1/asistencia_diaria' &&
              req.method == 'POST') {
            manualAttendancePayload =
                jsonDecode(req.body) as Map<String, dynamic>;
            return _jsonResp(req, [manualAttendancePayload], status: 201);
          }
          if (req.url.path == '/rest/v1/notificaciones' &&
              req.method == 'POST') {
            return _jsonResp(req, [jsonDecode(req.body)], status: 201);
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );

        // La cámara entrega un rostro diferente al registrado en Supabase
        final camera = _MockDriverCameraAdapter(
          nextSample: _driverSampleFace(isImpostor: true),
        );
        final biometricService = FacialBiometricService(supabaseClient: supabase);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SessionManager()
                  ..loginWithSupabase(
                    userId: 'b0000000-0000-0000-0000-000000000002',
                    name: 'Conductor Principal',
                    email: 'conductor@smartroute.com',
                    role: UserRole.driver,
                    token: 'test.driver.jwt',
                  ),
              ),
              Provider(create: (_) => BusService(supabaseClient: supabase)),
              Provider(create: (_) => StudentService(supabaseClient: supabase)),
              Provider(create: (_) => AttendanceService(supabaseClient: supabase)),
              Provider.value(value: biometricService),
            ],
            child: MaterialApp(
              home: FacialCheckinScreen(
                biometricService: biometricService,
                cameraAdapter: camera,
                autoReturnOnSuccess: false,
              ),
            ),
          ),
        );

        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        await tester.tap(find.text('PERMITIR CÁMARA & INICIAR SCAN'));
        for (int i = 0; i < 28; i++) {
          await tester.pump(const Duration(milliseconds: 130));
        }

        // No debe registrar asistencia automáticamente tras rechazo
        expect(manualAttendancePayload, isNull);
        expect(find.textContaining('ROSTRO NO COINCIDE'), findsOneWidget);

        // El conductor abre check-in manual justificado
        await tester.tap(find.text('CHECK-IN MANUAL'));
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.text('Check-in Manual Justificado'), findsOneWidget);
        await tester.tap(find.text('Confirmar check-in'));
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(manualAttendancePayload, isNotNull);
        expect(manualAttendancePayload!['estudiante_id'], 1);
        expect(manualAttendancePayload!['estado'], 'onboard');
        expect(
          manualAttendancePayload!['metodo_abordaje'],
          AttendanceService.methodManualJustified,
        );
        expect(
          manualAttendancePayload!['observacion_abordaje'],
          isNotEmpty,
        );
        expect(find.text('CHECK-IN MANUAL AUDITADO'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'renderiza sin overflow en pantalla estrecha 360px y completa el ciclo progresivo de nodos faciales',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final localExtractor = FacialBiometricService();
        final studentDescriptor = localExtractor
            .extractDescriptorFromFrame(_driverSampleFace(isImpostor: false))
            .descriptor!;

        final studentRow = {
          'id': 9,
          'nombre': 'Jaseth Estudiante',
          'padre_nombre': 'Jaseth Tutor',
          'padre_telefono': '+507 6000-1234',
          'colegio': 'Colegio Ángel María Herrera',
          'direccion_recogida': 'Penonomé Centro',
          'autobus_codigo': 'BUS-01',
          'orden': 1,
          'cuota_mensual': 65.0,
          'estado_pago': 'Al día',
          'biometria_facial_activa': true,
          'descriptor_facial': studentDescriptor.toJson(),
          'biometria_registrada_en': '2026-12-01T20:38:38Z',
          'biometria_consentimiento_tutor': true,
        };

        final mockHttp = MockClient((req) async {
          final wantsObject =
              (req.headers['accept'] ?? '').contains('vnd.pgrst.object+json');
          if (req.url.path == '/rest/v1/autobuses') {
            return _jsonResp(req, [
              {
                'id': 1,
                'codigo': 'BUS-01',
                'placa': 'TBX-492',
                'modelo': 'Toyota Coaster',
                'capacidad': 16,
                'asientos_ocupados': 1,
                'estado': 'En recorrido',
                'conductor_id': 'b0000000-0000-0000-0000-000000000002',
                'colegio_asignado': 'Colegio Ángel María Herrera',
              },
            ]);
          }
          if (req.url.path == '/rest/v1/perfiles') {
            return _jsonResp(req, [
              {
                'id': 'b0000000-0000-0000-0000-000000000002',
                'nombre': 'Carlos Conductor',
              },
            ]);
          }
          if (req.url.path == '/rest/v1/estudiantes_pasajeros' &&
              req.method == 'GET') {
            if (wantsObject || req.url.queryParameters['id'] == 'eq.9') {
              return _jsonResp(req, studentRow);
            }
            return _jsonResp(req, [studentRow]);
          }
          if (req.url.path == '/rest/v1/asistencia_diaria' &&
              req.method == 'POST') {
            return _jsonResp(req, [jsonDecode(req.body)], status: 201);
          }
          if (req.url.path == '/rest/v1/notificaciones' &&
              req.method == 'POST') {
            return _jsonResp(req, [jsonDecode(req.body)], status: 201);
          }
          return _jsonResp(req, []);
        });

        final supabase = SupabaseClient(
          SupabaseConfig.supabaseUrl,
          SupabaseConfig.anonKey,
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: mockHttp,
        );

        final camera = _MockDriverCameraAdapter(
          nextSample: _driverSampleFace(isImpostor: false),
          initialDetection: RealFaceDetectionResult.noFace(),
        );
        final biometricService = FacialBiometricService(supabaseClient: supabase);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SessionManager()
                  ..loginWithSupabase(
                    userId: 'b0000000-0000-0000-0000-000000000002',
                    name: 'Conductor Principal',
                    email: 'conductor@smartroute.com',
                    role: UserRole.driver,
                    token: 'test.driver.jwt',
                  ),
              ),
              Provider(create: (_) => BusService(supabaseClient: supabase)),
              Provider(create: (_) => StudentService(supabaseClient: supabase)),
              Provider(create: (_) => AttendanceService(supabaseClient: supabase)),
              Provider.value(value: biometricService),
            ],
            child: MaterialApp(
              home: FacialCheckinScreen(
                biometricService: biometricService,
                cameraAdapter: camera,
                autoReturnOnSuccess: false,
              ),
            ),
          ),
        );

        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        // Cabecera del gate con botón X sin desbordamiento en 360px
        expect(find.byKey(const Key('facial_gate_close_button')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Iniciar escaneo sin rostro: debe mostrar "BUSCANDO ROSTRO..." y no pintar nodos en el aire
        final startBtn = find.text('PERMITIR CÁMARA & INICIAR SCAN');
        await tester.ensureVisible(startBtn);
        await tester.tap(startBtn);
        await tester.pump(const Duration(milliseconds: 150));

        expect(find.byType(FacialBiometricScannerPanel), findsOneWidget);
        expect(find.byKey(const Key('facial_hud_close_button')), findsOneWidget);
        expect(find.text('BUSCANDO ROSTRO...'), findsWidgets);
        expect(find.byKey(const Key('facial_mesh_custom_paint')), findsNothing);
        expect(tester.takeException(), isNull);

        // Al detectar rostro real ML Kit, los nodos se forman progresivamente sin validar antes de tiempo
        camera.nextDetection = _mockDriverMlKitFace();
        for (int i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 130));
        }
        expect(find.byKey(const Key('facial_mesh_custom_paint')), findsOneWidget);
        expect(find.text('ESTUDIANTE VERIFICADO'), findsNothing);

        // Completar los frames restantes hasta alcanzar 100% de nodos y ejecutar verificación
        for (int i = 0; i < 22; i++) {
          await tester.pump(const Duration(milliseconds: 130));
        }

        final meshFinder = find.byKey(const Key('facial_mesh_custom_paint'));
        expect(meshFinder, findsOneWidget);
        expect(
          tester.widget<CustomPaint>(meshFinder).painter,
          isA<RealFaceMeshOverlayPainter>(),
        );
        expect(find.text('ESTUDIANTE VERIFICADO'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
