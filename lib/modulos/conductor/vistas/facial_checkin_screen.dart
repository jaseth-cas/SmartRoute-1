import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import 'package:smartroute_flutter/modulos/autenticacion/datos/session_manager.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/attendance_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/bus_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/camera_web_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_biometric_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/student_service.dart';
import 'package:smartroute_flutter/nucleo/tema/colors.dart';
import 'package:smartroute_flutter/nucleo/widgets/facial_biometric_scanner_panel.dart';
import 'package:smartroute_flutter/nucleo/widgets/neumorphic_box.dart';

/// Tipo de registro de asistencia que realiza el conductor desde la terminal biométrica.
enum CheckinActionMode {
  boarding('Abordaje (Subida)', 'abordado'),
  delivery('Entrega (Colegio)', 'entregado');

  final String label;
  final String shortLabel;
  const CheckinActionMode(this.label, this.shortLabel);
}

/// Terminal Real de Reconocimiento Facial del Conductor.
/// Conecta `BusService`, `StudentService`, `FacialBiometricService`, `AttendanceService`
/// y el panel visual unificado `FacialBiometricScannerPanel`.
class FacialCheckinScreen extends StatefulWidget {
  final int? studentId;
  final FacialBiometricService? biometricService;
  final FacialCameraAdapter? cameraAdapter;
  final bool autoReturnOnSuccess;

  const FacialCheckinScreen({
    super.key,
    this.studentId,
    this.biometricService,
    this.cameraAdapter,
    this.autoReturnOnSuccess = true,
  });

  @override
  State<FacialCheckinScreen> createState() => _FacialCheckinScreenState();
}

class _FacialCheckinScreenState extends State<FacialCheckinScreen>
    with WidgetsBindingObserver {
  // Fases del flujo:
  // 0: Selección de estudiante del bus y permisos de cámara
  // 1: Alineación facial en vivo
  // 2: Mapeo progresivo de nodos y verificación real contra descriptor_facial en Supabase
  // 3: Check-in confirmado (biométrico o manual justificado)
  int _currentPhase = 0;

  late final FacialCameraAdapter _cameraAdapter;
  BusMock? _driverBus;
  List<StudentPassengerMock> _busStudents = [];
  StudentPassengerMock? _targetStudent;
  CheckinActionMode _actionMode = CheckinActionMode.boarding;

  bool _isLoadingStudents = true;
  bool _cameraPermissionDenied = false;
  bool _isVerifyingBiometrics = false;
  bool _isSavingAttendance = false;
  bool _matchConfirmed = false;
  bool _confirmedViaManual = false;
  String? _confirmedJustification;
  String? _confirmedTimestamp;
  FacialVerificationResult? _verificationResult;

  bool _isNoseLocked = false;
  RealFaceDetectionResult? _liveDetection;
  double _faceStabilityScore = 0.0;
  int _consecutiveFaceFrames = 0;
  double _faceRealX = 0.5;
  double _faceRealY = 0.5;

  Timer? _liveFaceDetectionTimer;
  Timer? _countdownTimer;

  int _secondsToReturn = 4;
  double _matchingConfidence = 0.0;
  double _nodeRevealProgress = 0.0;
  String _statusMessage = 'CALIBRANDO SENSOR ÓPTICO...';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cameraAdapter = widget.cameraAdapter ?? RealCameraManager();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadBusStudents());
  }

  void _releaseCameraImmediately() {
    _liveFaceDetectionTimer?.cancel();
    _liveFaceDetectionTimer = null;
    _cameraAdapter.stop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _releaseCameraImmediately();
    }
  }

  @override
  void deactivate() {
    _releaseCameraImmediately();
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _releaseCameraImmediately();
    super.dispose();
  }

  FacialBiometricService _resolveBiometricService() {
    if (widget.biometricService != null) return widget.biometricService!;
    try {
      return context.read<FacialBiometricService>();
    } catch (e) {
      debugPrint('Usando instancia local de FacialBiometricService: $e');
      return FacialBiometricService();
    }
  }

  BusService? _tryReadBusService() {
    try {
      return context.read<BusService>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadBusStudents() async {
    try {
      final studentService = context.read<StudentService>();
      final busService = _tryReadBusService();
      final session = context.read<SessionManager>().currentSession;

      BusMock? assignedBus;
      if (busService != null && session != null && session.userId.isNotEmpty) {
        assignedBus = await busService.getBusByDriver(session.userId);
      }

      List<StudentPassengerMock> students = [];
      if (assignedBus != null) {
        students = await studentService.getStudentsByBus(assignedBus.code);
      }

      StudentPassengerMock? preselected;
      if (widget.studentId != null) {
        preselected =
            students.where((s) => s.id == widget.studentId).firstOrNull;
        preselected ??= await studentService.getStudentById(widget.studentId!);
        if (preselected != null &&
            !students.any((s) => s.id == preselected!.id)) {
          students = [preselected, ...students];
        }
      }

      if (students.isEmpty && widget.studentId == null) {
        students = await studentService.getAllStudents();
      }

      preselected ??=
          students
              .where(
                (s) =>
                    s.hasValidFacialBiometrics &&
                    s.status != PassengerStatus.absent &&
                    s.status != PassengerStatus.delivered,
              )
              .firstOrNull ??
          students
              .where(
                (s) =>
                    s.status != PassengerStatus.absent &&
                    s.status != PassengerStatus.delivered,
              )
              .firstOrNull ??
          students.firstOrNull;

      if (!mounted) return;
      setState(() {
        _driverBus = assignedBus;
        _busStudents = students;
        _targetStudent = preselected;
        if (preselected != null) {
          _actionMode = preselected.status == PassengerStatus.onboard
              ? CheckinActionMode.delivery
              : CheckinActionMode.boarding;
        }
        _isLoadingStudents = false;
      });
    } catch (e) {
      debugPrint('Error cargando estudiantes del autobús en FacialCheckin: $e');
      if (mounted) {
        setState(() => _isLoadingStudents = false);
      }
    }
  }

  void _selectStudent(StudentPassengerMock student) {
    setState(() {
      _targetStudent = student;
      _verificationResult = null;
      _matchConfirmed = false;
      _confirmedViaManual = false;
      _confirmedJustification = null;
      _actionMode = student.status == PassengerStatus.onboard
          ? CheckinActionMode.delivery
          : CheckinActionMode.boarding;
    });
  }

  // ---------------------------------------------------------------------------
  // FLUJO DE CÁMARA REAL Y VERIFICACIÓN BIOMÉTRICA CONTRA SUPABASE
  // ---------------------------------------------------------------------------
  Future<void> _requestCameraPermissionAndStart() async {
    final target = _targetStudent;
    if (target == null) {
      _showSnack(
        'No hay un estudiante seleccionado para verificar.',
        isError: true,
      );
      return;
    }

    if (!target.hasValidFacialBiometrics) {
      _showSnack(
        '${target.name} aún no tiene huella facial registrada. Usa el check-in manual justificado.',
        isError: true,
      );
      return;
    }

    final granted = await _cameraAdapter.requestCameraPermissionAndInit();
    if (!mounted) {
      _releaseCameraImmediately();
      return;
    }

    if (!granted) {
      setState(() {
        _cameraPermissionDenied = true;
      });
      return;
    }

    setState(() {
      _cameraPermissionDenied = false;
      _currentPhase = 1;
      _isNoseLocked = false;
      _liveDetection = RealFaceDetectionResult.noFace('BUSCANDO_ROSTRO');
      _isVerifyingBiometrics = false;
      _faceStabilityScore = 0.0;
      _consecutiveFaceFrames = 0;
      _verificationResult = null;
      _matchingConfidence = 0.0;
      _nodeRevealProgress = 0.0;
      _matchConfirmed = false;
      _confirmedViaManual = false;
      _confirmedJustification = null;
      _statusMessage = 'BUSCANDO ROSTRO...';
    });

    _startLiveFaceTrackingLoop();
  }

  void _startLiveFaceTrackingLoop() {
    _liveFaceDetectionTimer?.cancel();

    _liveFaceDetectionTimer = Timer.periodic(
      const Duration(milliseconds: 120),
      (timer) {
        if (!mounted || _currentPhase >= 3 || _isVerifyingBiometrics) {
          if (!mounted || _currentPhase >= 3) timer.cancel();
          return;
        }

        final result = _cameraAdapter.analyzeCurrentFrame();
        final noseInTarget = result.hasFace && result.isNoseAligned;

        setState(() {
          _liveDetection = result;

          if (!result.hasFace) {
            _faceStabilityScore = 0.0;
            _consecutiveFaceFrames = 0;
            _isNoseLocked = false;
            _currentPhase = 1;
            _matchingConfidence = 0.0;
            _nodeRevealProgress = 0.0;
            _statusMessage = 'BUSCANDO ROSTRO...';
            return;
          }

          _faceRealX = result.faceX;
          _faceRealY = result.faceY;

          if (noseInTarget) {
            _faceStabilityScore = math.min(100.0, _faceStabilityScore + 5.0);
            _consecutiveFaceFrames++;
          } else {
            _faceStabilityScore = math.max(0.0, _faceStabilityScore - 10.0);
            _consecutiveFaceFrames = math.max(0, _consecutiveFaceFrames - 2);
          }

          _isNoseLocked = _faceStabilityScore >= 5.0;

          if (!_isNoseLocked) {
            _currentPhase = 1;
            _matchingConfidence = 0.0;
            _nodeRevealProgress = 0.0;
            _statusMessage =
                'CENTRA EL ROSTRO // SITÚA AL ESTUDIANTE EN EL ENCUADRE';
            return;
          }

          _currentPhase = 2;
          _nodeRevealProgress = (_faceStabilityScore / 100.0).clamp(0.0, 1.0);
          final pct = (_nodeRevealProgress * 100).round();
          _statusMessage = _faceStabilityScore < 100.0
              ? 'TOPOGRAFÍA FACIAL // FORMANDO NODOS BIOMÉTRICOS ($pct%)'
              : 'MALLA FACIAL COMPLETA (100%) // VALIDANDO IDENTIDAD...';
        });

        // Permite completar el 100% de la malla de nodos (~2.4s) y mantenerla fija (~0.5s)
        // antes de disparar la verificación real contra Supabase.
        if (_faceStabilityScore >= 100.0 &&
            _consecutiveFaceFrames >= 24 &&
            !_isVerifyingBiometrics &&
            !_matchConfirmed) {
          timer.cancel();
          unawaited(_performRealBiometricVerification());
        }
      },
    );
  }

  Future<void> _performRealBiometricVerification() async {
    final target = _targetStudent;
    if (target == null || _isVerifyingBiometrics || _matchConfirmed) return;

    _liveFaceDetectionTimer?.cancel();
    setState(() {
      _isVerifyingBiometrics = true;
      _currentPhase = 2;
      _nodeRevealProgress = 1.0;
      _verificationResult = null;
      _statusMessage = 'VALIDANDO CAPTURA CONTRA DESCRIPTOR EN SUPABASE...';
    });

    try {
      final sample = await _cameraAdapter.captureBiometricSample();
      if (!mounted) return;

      if (sample == null) {
        setState(() {
          _isVerifyingBiometrics = false;
          _verificationResult = const FacialVerificationResult(
            status: FacialVerificationStatus.error,
            similarity: 0.0,
            threshold: FacialBiometricService.defaultApprovalThreshold,
            message:
                'No se pudo capturar el fotograma de la cámara. Reintenta o usa check-in manual justificado.',
            recommendsManualFallback: true,
          );
          _statusMessage = 'ERROR DE CAPTURA // REINTENTO O FALLBACK MANUAL';
        });
        return;
      }

      final biometricService = _resolveBiometricService();
      final result = await biometricService.verificarRostroContraEstudiante(
        estudianteId: target.id,
        captura: sample,
        descriptorPersistido:
            FacialDescriptor.tryFromJson(target.facialDescriptor),
      );

      if (!mounted) return;

      if (result.isApproved) {
        await _persistAttendanceCheckIn(
          student: target,
          method: AttendanceService.methodFacialBiometric,
          biometricSimilarity: result.similarity,
          verificationResult: result,
        );
      } else {
        setState(() {
          _isVerifyingBiometrics = false;
          _verificationResult = result;
          _matchingConfidence = result.similarity;
          _statusMessage = result.status == FacialVerificationStatus.lowLight
              ? 'MALA ILUMINACIÓN DETECTADA // USE FALLBACK MANUAL'
              : result.status == FacialVerificationStatus.notEnrolled
                  ? 'ESTUDIANTE SIN BIOMETRÍA REGISTRADA'
                  : 'NO COINCIDE (${(result.similarity * 100).toStringAsFixed(1)}%)';
        });
      }
    } catch (e) {
      debugPrint('Error en verificación biométrica real: $e');
      if (!mounted) return;
      setState(() {
        _isVerifyingBiometrics = false;
        _verificationResult = FacialVerificationResult(
          status: FacialVerificationStatus.error,
          similarity: 0.0,
          threshold: FacialBiometricService.defaultApprovalThreshold,
          message: 'Error validando biometría: $e',
          recommendsManualFallback: true,
        );
        _statusMessage = 'ERROR DE VERIFICACIÓN // USE FALLBACK MANUAL';
      });
    }
  }

  Future<void> _persistAttendanceCheckIn({
    required StudentPassengerMock student,
    required String method,
    double? biometricSimilarity,
    String? justification,
    FacialVerificationResult? verificationResult,
  }) async {
    if (_isSavingAttendance) return;
    setState(() => _isSavingAttendance = true);

    try {
      final attendanceService = context.read<AttendanceService>();
      if (_actionMode == CheckinActionMode.boarding) {
        await attendanceService.checkInPassenger(
          studentId: student.id,
          method: method,
          biometricSimilarity: biometricSimilarity,
          justification: justification,
        );
      } else {
        await attendanceService.checkOutPassenger(
          studentId: student.id,
          method: method,
          biometricSimilarity: biometricSimilarity,
          justification: justification,
        );
      }

      if (!mounted) return;

      final now = DateTime.now();
      final formattedTime =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
      final newStatus = _actionMode == CheckinActionMode.boarding
          ? PassengerStatus.onboard
          : PassengerStatus.delivered;
      final updatedStudent = student.copyWith(
        status: newStatus,
        lastBoardingTime: formattedTime,
        boardingMethod: method,
      );

      setState(() {
        _isSavingAttendance = false;
        _isVerifyingBiometrics = false;
        _matchConfirmed = true;
        _nodeRevealProgress = 1.0;
        _confirmedViaManual = method == AttendanceService.methodManualJustified;
        _confirmedJustification = justification;
        _confirmedTimestamp = formattedTime;
        _verificationResult = verificationResult;
        _matchingConfidence = biometricSimilarity ?? 0.0;
        _targetStudent = updatedStudent;
        _busStudents = _busStudents
            .map((s) => s.id == updatedStudent.id ? updatedStudent : s)
            .toList();
        _currentPhase = 3;
        _statusMessage = _confirmedViaManual
            ? 'CHECK-IN MANUAL REGISTRADO: ${student.name.toUpperCase()}'
            : 'IDENTIDAD CONFIRMADA: ${student.name.toUpperCase()} (${((biometricSimilarity ?? 0.0) * 100).toStringAsFixed(1)}%)';
      });

      if (widget.autoReturnOnSuccess) {
        _startReturnCountdown();
      }
    } catch (e) {
      debugPrint('Error guardando asistencia en Supabase: $e');
      if (!mounted) return;
      setState(() {
        _isSavingAttendance = false;
        _isVerifyingBiometrics = false;
      });
      _showSnack(
        'No se pudo guardar el check-in en Supabase: $e',
        isError: true,
      );
    }
  }

  Future<void> _openManualCheckinDialog() async {
    final target = _targetStudent;
    if (target == null) return;

    _liveFaceDetectionTimer?.cancel();

    final presets = <String>[
      if (!target.hasValidFacialBiometrics)
        'Estudiante sin biometría facial registrada',
      'Mala iluminación en parada',
      'Lentes / gorra / obstrucción facial',
      'Falla temporal de cámara',
    ];

    final reasonController = TextEditingController(text: presets.first);
    String? errorText;

    final selectedReason = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(
                'Check-in Manual Justificado',
                style: GoogleFonts.plusJakartaSans(fontWeight: FontWeight.w800),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Estudiante: ${target.name} (${_actionMode.shortLabel})',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: presets.map((preset) {
                        return ActionChip(
                          label: Text(
                            preset,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          onPressed: () {
                            setDialogState(() {
                              reasonController.text = preset;
                              errorText = null;
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: reasonController,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Motivo / Justificación obligatoria',
                        errorText: errorText,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancelar'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: SmartColors.deepBlue,
                  ),
                  onPressed: () {
                    final text = reasonController.text.trim();
                    if (text.length < 4) {
                      setDialogState(() {
                        errorText = 'Indica un motivo breve para auditoría.';
                      });
                      return;
                    }
                    Navigator.of(dialogContext).pop(text);
                  },
                  child: const Text('Confirmar check-in'),
                ),
              ],
            );
          },
        );
      },
    );

    reasonController.dispose();

    if (selectedReason != null && selectedReason.isNotEmpty && mounted) {
      await _persistAttendanceCheckIn(
        student: target,
        method: AttendanceService.methodManualJustified,
        justification: selectedReason,
      );
    }
  }

  void _retryBiometricScan() {
    setState(() {
      _verificationResult = null;
      _liveDetection = RealFaceDetectionResult.noFace('BUSCANDO_ROSTRO');
      _faceStabilityScore = 0.0;
      _consecutiveFaceFrames = 0;
      _matchingConfidence = 0.0;
      _nodeRevealProgress = 0.0;
      _isNoseLocked = false;
      _currentPhase = 1;
      _statusMessage = 'BUSCANDO ROSTRO...';
    });
    _startLiveFaceTrackingLoop();
  }

  void _startReturnCountdown() {
    _countdownTimer?.cancel();
    _secondsToReturn = 4;
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        if (_secondsToReturn > 1) {
          _secondsToReturn--;
        } else {
          timer.cancel();
          _returnToDriverHome();
        }
      });
    });
  }

  void _returnToDriverHome() {
    _liveFaceDetectionTimer?.cancel();
    _countdownTimer?.cancel();
    _cameraAdapter.stop();
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/driver_home');
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor:
            isError ? SmartColors.primaryCrimson : SmartColors.deepBlue,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          _releaseCameraImmediately();
        }
      },
      child: Scaffold(
        backgroundColor: SmartColors.deepBlack,
        body: SafeArea(
          child: _currentPhase == 0
              ? _buildPermissionGateUI()
              : _buildFacialScannerHUD(),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // FASE 0: Selección de Pasajero del Autobús y Permisos de Cámara
  // ---------------------------------------------------------------------------
  Widget _buildPermissionGateUI() {
    final target = _targetStudent;
    final enrolledCount =
        _busStudents.where((s) => s.hasValidFacialBiometrics).length;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: NeumorphicBox(
            borderRadius: BorderRadius.circular(28),
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildGateHeader(),
                const SizedBox(height: 14),
                Text(
                  'TERMINAL FACIAL AI // ABORDAJE',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                    color: SmartColors.deepBlack,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _driverBus != null
                      ? 'Unidad ${_driverBus!.code} • $enrolledCount/${_busStudents.length} estudiantes con huella facial registrada'
                      : 'Selecciona el pasajero para validar su huella facial contra Supabase.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12.5,
                    color: SmartColors.smartGray,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 14),
                _buildActionModeSelector(),
                const SizedBox(height: 14),
                if (_isLoadingStudents)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else
                  _buildStudentRosterList(),
                const SizedBox(height: 14),
                if (target != null && !target.hasValidFacialBiometrics)
                  _buildNoBiometricsWarning(target),
                if (_cameraPermissionDenied) ...[
                  const SizedBox(height: 12),
                  _buildCameraDeniedBanner(),
                ],
                const SizedBox(height: 16),
                if (target != null && target.hasValidFacialBiometrics)
                  NeumorphicBox(
                    isDark: true,
                    borderRadius: BorderRadius.circular(999),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 15,
                    ),
                    onTap: _requestCameraPermissionAndStart,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _cameraPermissionDenied
                              ? Icons.refresh_rounded
                              : Icons.videocam_rounded,
                          color: SmartColors.vibrantCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            _cameraPermissionDenied
                                ? 'REINTENTAR ACCESO A CÁMARA'
                                : 'PERMITIR CÁMARA & INICIAR SCAN',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                              color: SmartColors.ghostWhite,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (target != null) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed:
                        _isSavingAttendance ? null : _openManualCheckinDialog,
                    icon: const Icon(Icons.fact_check_outlined, size: 18),
                    label: Text(
                      'CHECK-IN MANUAL JUSTIFICADO (${_actionMode.shortLabel.toUpperCase()})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _returnToDriverHome,
                  child: Text(
                    'CANCELAR // REGRESAR A CABINA',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: SmartColors.smartGray,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Cabecera del gate con `Expanded` para evitar el desbordamiento de 48px del botón `X` en 360px.
  Widget _buildGateHeader() {
    return Row(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: SmartColors.deepBlack,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.shield_rounded,
                  size: 14,
                  color: SmartColors.vibrantCyan,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'PROTOCOLO TRUST & SAFETY // BIOMETRÍA REAL',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      color: SmartColors.ghostWhite,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          key: const Key('facial_gate_close_button'),
          icon: const Icon(Icons.close_rounded, color: SmartColors.deepBlack),
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          padding: EdgeInsets.zero,
          onPressed: _returnToDriverHome,
        ),
      ],
    );
  }

  Widget _buildActionModeSelector() {
    return Row(
      children: CheckinActionMode.values.map((mode) {
        final selected = _actionMode == mode;
        return Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _actionMode = mode),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                decoration: BoxDecoration(
                  color: selected ? SmartColors.deepBlue : SmartColors.neuInset,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected
                        ? SmartColors.deepBlue
                        : SmartColors.smartGray.withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  mode.label,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : SmartColors.deepBlack,
                  ),
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildStudentRosterList() {
    if (_busStudents.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: SmartColors.neuInset,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          'No se encontraron estudiantes asignados a este autobús.',
          textAlign: TextAlign.center,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 12.5,
            color: SmartColors.smartGray,
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: _busStudents.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final student = _busStudents[index];
          final isSelected = _targetStudent?.id == student.id;
          final hasBio = student.hasValidFacialBiometrics;
          final bioColor =
              hasBio ? SmartColors.smartGreen : Colors.orange.shade700;

          return InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _selectStudent(student),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: isSelected
                    ? SmartColors.deepBlue.withValues(alpha: 0.10)
                    : SmartColors.neuInset,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isSelected ? SmartColors.deepBlue : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    hasBio
                        ? Icons.face_retouching_natural_rounded
                        : Icons.face_outlined,
                    color: bioColor,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          student.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: SmartColors.deepBlack,
                          ),
                        ),
                        Text(
                          '${student.schoolName} • ${student.status.displayName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 11,
                            color: SmartColors.smartGray,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: bioColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      hasBio ? 'Huella registrada' : 'Sin biometría',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: bioColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildNoBiometricsWarning(StudentPassengerMock target) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.shade600.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            color: Colors.orange.shade800,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${target.name} aún no tiene huella facial registrada por su padre/tutor. Puedes realizar el check-in manual justificado.',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: SmartColors.deepBlack,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraDeniedBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SmartColors.primaryCrimson.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: SmartColors.primaryCrimson.withValues(alpha: 0.5),
          width: 1.4,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.videocam_off_rounded,
            color: SmartColors.primaryCrimson,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Permiso de cámara bloqueado. Habilita el acceso a la cámara o utiliza el check-in manual justificado.',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 11.5,
                color: SmartColors.deepBlack,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // HUD UNIFICADO DE CÁMARA Y VERIFICACIÓN EN TIEMPO REAL
  // ---------------------------------------------------------------------------
  Widget _buildFacialScannerHUD() {
    final hasRejection = _verificationResult != null &&
        !_verificationResult!.isApproved &&
        !_matchConfirmed;

    Widget? overlayContent;
    if (hasRejection) {
      overlayContent = Center(
        child: _buildVerificationRejectedCard(_verificationResult!),
      );
    } else if (_matchConfirmed || _currentPhase >= 3) {
      overlayContent = _buildFloatingIdentificationCard();
    }

    return FacialBiometricScannerPanel(
      cameraPreview: _cameraAdapter.buildPreviewWidget(
        fallback: Container(
          color: SmartColors.deepBlack,
          child: const Center(
            child: Icon(
              Icons.videocam_outlined,
              color: Colors.white24,
              size: 42,
            ),
          ),
        ),
      ),
      cameraActive: true,
      liveDetection: _liveDetection,
      isFaceLocked: _isNoseLocked,
      nodeRevealProgress: _nodeRevealProgress,
      stabilityScore: _faceStabilityScore,
      faceX: _faceRealX,
      faceY: _faceRealY,
      isMatchConfirmed: _matchConfirmed,
      isRejected: hasRejection,
      targetLabel: _targetStudent?.name ?? 'ESTUDIANTE',
      alignmentInstruction:
          'Ubique el rostro del estudiante en el punto central para validar',
      activeBadgeText: 'ROSTRO EN VIVO // VALIDACIÓN REAL',
      confirmedBadgeText: 'SUJETO IDENTIFICADO',
      topHeader: _buildTopTelemetryHeader(),
      bottomBar: _buildBottomStatusBar(),
      overlayContent: overlayContent,
    );
  }

  Widget _buildVerificationRejectedCard(FacialVerificationResult result) {
    final pct = (result.similarity * 100).toStringAsFixed(1);
    final thresholdPct = (result.threshold * 100).toStringAsFixed(0);
    final isLowLight = result.status == FacialVerificationStatus.lowLight;
    final accent =
        isLowLight ? Colors.orange.shade400 : SmartColors.primaryCrimson;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(18),
      constraints: const BoxConstraints(maxWidth: 420),
      decoration: BoxDecoration(
        color: SmartColors.deepBlack.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: accent, width: 1.6),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isLowLight ? Icons.light_mode_outlined : Icons.gpp_bad_rounded,
                color: accent,
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isLowLight
                      ? 'MALA ILUMINACIÓN DETECTADA'
                      : 'ROSTRO NO COINCIDE ($pct% < $thresholdPct%)',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            result.message,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 12.5,
              color: Colors.white.withValues(alpha: 0.9),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white38),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                  ),
                  onPressed: _retryBiometricScan,
                  child: const Text(
                    'REINTENTAR',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: SmartColors.vibrantCyan,
                    foregroundColor: SmartColors.deepBlack,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                  ),
                  onPressed: _openManualCheckinDialog,
                  child: const Text(
                    'CHECK-IN MANUAL',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFloatingIdentificationCard() {
    final target = _targetStudent;
    final accent =
        _confirmedViaManual ? SmartColors.vibrantCyan : SmartColors.smartGreen;
    final matchLabel = _confirmedViaManual
        ? 'MANUAL JUSTIFICADO'
        : '${(_matchingConfidence * 100).toStringAsFixed(1)}% MATCH';
    final badgeTitle = _confirmedViaManual
        ? 'CHECK-IN MANUAL AUDITADO'
        : 'ESTUDIANTE VERIFICADO';
    final actionBadge = _actionMode == CheckinActionMode.boarding
        ? 'ABORDAJE CONFIRMADO ✓'
        : 'ENTREGA CONFIRMADA ✓';

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenWidth = constraints.maxWidth;
        final screenHeight = constraints.maxHeight;
        final isWide = screenWidth > 760;

        final boxCenterX = screenWidth / 2 + (_faceRealX - 0.5) * 40.0;
        final boxCenterY = screenHeight / 2 + (_faceRealY - 0.5) * 32.0;
        final boxTopLeft = Offset(boxCenterX - 140, boxCenterY - 175);

        final cardWidth = math.min(320.0, screenWidth - 32.0);
        final cardLeft =
            isWide ? math.max(20.0, boxCenterX - 140 - 340) : 16.0;
        final cardTop = isWide ? math.max(68.0, boxCenterY - 140) : 64.0;
        final cardRight = cardLeft + cardWidth;
        final cardMidY = cardTop + 90;

        return Stack(
          children: [
            if (isWide)
              Positioned.fill(
                child: CustomPaint(
                  painter: SurveillanceConnectorPainter(
                    start: Offset(cardRight, cardMidY),
                    end: boxTopLeft,
                    color: accent,
                  ),
                ),
              ),
            Positioned(
              left: cardLeft,
              top: cardTop,
              width: cardWidth,
              child: Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(
                  color: SmartColors.deepBlack.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: accent, width: 1.5),
                  boxShadow: [
                    BoxShadow(
                      color: accent.withValues(alpha: 0.28),
                      blurRadius: 20,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              badgeTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 8.5,
                                fontWeight: FontWeight.w900,
                                color: SmartColors.deepBlack,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            matchLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w900,
                              color: accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 56,
                          height: 64,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: accent, width: 1.4),
                          ),
                          child: Icon(
                            _confirmedViaManual
                                ? Icons.fact_check_rounded
                                : Icons.face_retouching_natural_rounded,
                            color: accent,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                target?.name ?? 'Estudiante Verificado',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.plusJakartaSans(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'ID: EST-${target?.id ?? 0} • ${target?.busCode ?? 'BUS'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white70,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                target?.schoolName ?? 'Colegio asignado',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.plusJakartaSans(
                                  fontSize: 10.5,
                                  color: Colors.white60,
                                ),
                              ),
                              if (_confirmedTimestamp != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Hora: $_confirmedTimestamp',
                                  style: GoogleFonts.jetBrainsMono(
                                    fontSize: 9,
                                    color: Colors.white60,
                                  ),
                                ),
                              ],
                              if (_confirmedJustification != null &&
                                  _confirmedJustification!.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Motivo: $_confirmedJustification',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.plusJakartaSans(
                                    fontSize: 10,
                                    color: SmartColors.vibrantCyan,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  actionBadge,
                                  style: GoogleFonts.jetBrainsMono(
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.w800,
                                    color: accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    NeumorphicBox(
                      color: accent,
                      borderRadius: BorderRadius.circular(999),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      onTap: _returnToDriverHome,
                      child: Center(
                        child: Text(
                          widget.autoReturnOnSuccess
                              ? 'VOLVER A CABINA ($_secondsToReturn s)'
                              : 'VOLVER A CABINA',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5,
                            color: SmartColors.deepBlack,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTopTelemetryHeader() {
    final targetName = (_targetStudent?.name ?? 'ESTUDIANTE').toUpperCase();
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: SmartColors.deepBlack.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color:
                      _matchConfirmed ? SmartColors.smartGreen : Colors.white30,
                  width: 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color:
                          _matchConfirmed ? SmartColors.smartGreen : Colors.white,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _matchConfirmed
                          ? 'VERIFICADO // $targetName'
                          : !_isNoseLocked
                              ? 'TERMINAL FACIAL // $targetName'
                              : 'ESCANEANDO // $targetName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          key: const Key('facial_hud_close_button'),
          onTap: _returnToDriverHome,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: SmartColors.deepBlack.withValues(alpha: 0.85),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white24, width: 1),
            ),
            child: const Icon(Icons.close_rounded, color: Colors.white, size: 18),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomStatusBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: SmartColors.deepBlack.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12, width: 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _statusMessage,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: _matchConfirmed ? SmartColors.smartGreen : Colors.white,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _matchConfirmed
                      ? 'Asistencia registrada en Supabase y notificada al padre.'
                      : 'Modo: ${_actionMode.label} • Umbral ${(FacialBiometricService.defaultApprovalThreshold * 100).toStringAsFixed(0)}%',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 10.5,
                    color: Colors.white60,
                  ),
                ),
              ],
            ),
          ),
          if (!_matchConfirmed && _currentPhase >= 1) ...[
            const SizedBox(width: 4),
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: (_isVerifyingBiometrics ||
                      !(_liveDetection?.hasFace ?? false))
                  ? null
                  : _performRealBiometricVerification,
              child: Text(
                'VALIDAR',
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: SmartColors.vibrantCyan,
                ),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: _isSavingAttendance ? null : _openManualCheckinDialog,
              child: Text(
                'MANUAL',
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: Colors.white70,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
