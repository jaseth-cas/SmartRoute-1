import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import 'package:smartroute_flutter/modulos/autenticacion/datos/session_manager.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/camera_web_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_biometric_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/student_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';
import 'package:smartroute_flutter/nucleo/tema/colors.dart';
import 'package:smartroute_flutter/nucleo/widgets/facial_biometric_scanner_panel.dart';

/// Pantalla inmersiva a pantalla completa del Módulo Padre/Tutor para registrar,
/// actualizar, probar y revocar la huella facial determinística del estudiante en Supabase.
///
/// Mantiene 100% de consistencia visual con la vista del Conductor (`FacialCheckinScreen`):
/// cámara ocupando toda la pantalla, overlays flotantes arriba/abajo, botón `X` sin overflow,
/// malla facial anclada a coordenadas reales de ML Kit y registro bloqueado hasta detectar
/// un rostro centrado real.
class StudentFacialBiometricsScreen extends StatefulWidget {
  final StudentPassengerMock? student;
  final FacialBiometricService? biometricService;
  final FacialCameraAdapter? cameraAdapter;

  const StudentFacialBiometricsScreen({
    super.key,
    this.student,
    this.biometricService,
    this.cameraAdapter,
  });

  static Future<StudentBiometricStatus?> open(
    BuildContext context, {
    StudentPassengerMock? student,
    FacialBiometricService? biometricService,
    FacialCameraAdapter? cameraAdapter,
  }) {
    return Navigator.of(context).push<StudentBiometricStatus?>(
      MaterialPageRoute(
        builder: (_) => StudentFacialBiometricsScreen(
          student: student,
          biometricService: biometricService,
          cameraAdapter: cameraAdapter,
        ),
      ),
    );
  }

  /// Formatea la fecha de registro biométrico en formato legible local (`DD/MM/YYYY HH:mm`).
  static String formatRegistrationDate(DateTime? dateTime) {
    if (dateTime == null) return 'Fecha no disponible';
    final local = dateTime.toLocal();
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    final year = local.year.toString();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$day/$month/$year $hour:$minute';
  }

  @override
  State<StudentFacialBiometricsScreen> createState() =>
      _StudentFacialBiometricsScreenState();
}

class _StudentFacialBiometricsScreenState
    extends State<StudentFacialBiometricsScreen>
    with WidgetsBindingObserver {
  late final FacialCameraAdapter _cameraAdapter;
  StudentPassengerMock? _student;
  StudentBiometricStatus? _biometricStatus;
  FacialVerificationResult? _lastTestResult;

  bool _isLoading = true;
  bool _isBusy = false;
  bool _cameraReady = false;
  bool _cameraDenied = false;
  bool _consentAccepted = false;
  String? _statusError;

  // Telemetría facial en tiempo real (ML Kit / Web)
  Timer? _liveMeshTimer;
  RealFaceDetectionResult? _liveDetection;
  bool _isFaceLocked = false;
  bool _captureConfirmed = false;
  double _scanStability = 0.0;
  double _nodeRevealProgress = 0.0;
  double _faceX = 0.5;
  double _faceY = 0.5;
  String _hudStatusMessage = 'INICIALIZANDO CÁMARA...';

  bool get _hasDetectedFace => _liveDetection?.hasFace ?? false;
  bool get _isFaceCenteredForCapture =>
      _cameraReady &&
      (_liveDetection?.hasFace ?? false) &&
      (_liveDetection?.isNoseAligned ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cameraAdapter = widget.cameraAdapter ?? RealCameraManager();
    _student = widget.student;
    if (widget.student != null) {
      _consentAccepted = widget.student!.biometricsConsentGranted ||
          widget.student!.hasValidFacialBiometrics;
      _biometricStatus = StudentBiometricStatus(
        estudianteId: widget.student!.id,
        active: widget.student!.hasValidFacialBiometrics,
        consentGranted: widget.student!.biometricsConsentGranted,
        registeredAt: widget.student!.biometricsRegisteredAt,
        descriptor:
            FacialDescriptor.tryFromJson(widget.student!.facialDescriptor),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _initializeScreen());
  }

  void _releaseCameraImmediately() {
    _liveMeshTimer?.cancel();
    _liveMeshTimer = null;
    _cameraReady = false;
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
    _releaseCameraImmediately();
    super.dispose();
  }

  Future<void> _initializeScreen() async {
    await _loadBiometricState();
    if (!mounted) return;
    await _activateCamera();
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

  Future<void> _loadBiometricState() async {
    try {
      final biometricService = _resolveBiometricService();
      StudentPassengerMock? target = _student;

      if (target == null) {
        final session = context.read<SessionManager>().currentSession;
        final studentService = context.read<StudentService>();
        final userId =
            SupabaseConfig.client.auth.currentUser?.id ?? session?.userId;
        target = await studentService.getPrimaryStudent(userId);
      }

      StudentBiometricStatus? remoteStatus;
      if (target != null && target.id > 0) {
        remoteStatus =
            await biometricService.obtenerEstadoBiometriaEstudiante(target.id);
      }

      if (!mounted) return;
      setState(() {
        _student = target;
        if (remoteStatus != null) {
          _biometricStatus = remoteStatus;
          if (remoteStatus.active || remoteStatus.consentGranted) {
            _consentAccepted = true;
          }
        }
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error cargando estado biométrico en módulo Padre: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusError =
              'No se pudo consultar el estado biométrico en Supabase.';
        });
      }
    }
  }

  Future<void> _activateCamera() async {
    _liveMeshTimer?.cancel();
    setState(() {
      _isBusy = true;
      _cameraDenied = false;
      _statusError = null;
      _captureConfirmed = false;
      _liveDetection = RealFaceDetectionResult.noFace('BUSCANDO_ROSTRO');
      _isFaceLocked = false;
      _scanStability = 0.0;
      _nodeRevealProgress = 0.0;
      _hudStatusMessage = 'BUSCANDO ROSTRO...';
    });

    final granted = await _cameraAdapter.requestCameraPermissionAndInit();
    if (!mounted) {
      _releaseCameraImmediately();
      return;
    }
    setState(() {
      _isBusy = false;
      _cameraReady = granted;
      _cameraDenied = !granted;
      _hudStatusMessage =
          granted ? 'BUSCANDO ROSTRO...' : 'PERMISO DE CÁMARA DENEGADO';
    });

    if (granted) {
      _pollLiveFaceFrame();
      _startLiveMeshLoop();
    }
  }

  void _pollLiveFaceFrame() {
    if (!mounted || !_cameraReady) return;
    final detection = _cameraAdapter.analyzeCurrentFrame();
    final hasFace = detection.hasFace;
    final aligned = hasFace && detection.isNoseAligned;

    setState(() {
      _liveDetection = detection;

      if (!hasFace) {
        _scanStability = 0.0;
        _isFaceLocked = false;
        _nodeRevealProgress = 0.0;
        _captureConfirmed = false;
        _hudStatusMessage = 'BUSCANDO ROSTRO...';
        return;
      }

      _faceX = detection.faceX;
      _faceY = detection.faceY;

      if (aligned) {
        _scanStability = math.min(100.0, _scanStability + 16.0);
      } else {
        _scanStability = math.max(20.0, _scanStability - 12.0);
      }

      _isFaceLocked = aligned && _scanStability >= 16.0;
      _nodeRevealProgress = aligned
          ? math.min(1.0, math.max(0.32, _scanStability / 82.0))
          : 0.35;

      if (_captureConfirmed) {
        _hudStatusMessage = 'HUELLA FACIAL GUARDADA EN SUPABASE ✓';
      } else if (!aligned) {
        _hudStatusMessage = 'CENTRA EL ROSTRO EN EL ENCUADRE';
      } else {
        final pct = (_nodeRevealProgress * 100).round();
        _hudStatusMessage = pct < 100
            ? 'MAPEANDO ROSTRO REAL // $pct%'
            : 'ROSTRO CENTRADO // LISTO PARA REGISTRAR';
      }
    });
  }

  /// Actualiza en vivo los landmarks y nodos faciales conforme el rostro se mueve.
  void _startLiveMeshLoop() {
    _liveMeshTimer?.cancel();
    _liveMeshTimer = Timer.periodic(const Duration(milliseconds: 120), (timer) {
      if (!mounted || !_cameraReady) {
        timer.cancel();
        return;
      }
      if (_isBusy) return;
      _pollLiveFaceFrame();
    });
  }

  Future<void> _registerOrUpdateBiometrics() async {
    final student = _student;
    if (student == null || student.id <= 0) {
      _showFeedback(
        'Primero guarda los datos del estudiante en tu perfil antes de registrar su biometría.',
        isError: true,
      );
      return;
    }

    if (!_consentAccepted) {
      _showFeedback(
        'Debes aceptar el consentimiento del tutor antes de registrar la huella facial.',
        isError: true,
      );
      return;
    }

    if (!_isFaceCenteredForCapture) {
      _showFeedback(
        'Ubica un rostro centrado frente a la cámara antes de registrar.',
        isError: true,
      );
      return;
    }

    setState(() {
      _isBusy = true;
      _statusError = null;
      _lastTestResult = null;
      _captureConfirmed = false;
      _nodeRevealProgress = 1.0;
      _hudStatusMessage = 'EXTRAYENDO DESCRIPTOR 36-D Y GUARDANDO...';
    });

    try {
      final sample = await _cameraAdapter.captureBiometricSample();
      if (sample == null) {
        if (!mounted) return;
        setState(() {
          _isBusy = false;
          _statusError =
              'No se pudo capturar el fotograma de la cámara. Verifica iluminación y encuadre.';
          _hudStatusMessage = 'ERROR DE CAPTURA // REINTENTA';
        });
        return;
      }

      final service = _resolveBiometricService();
      final extraction = service.extractDescriptorFromFrame(sample);
      if (!extraction.isUsable || extraction.descriptor == null) {
        if (!mounted) return;
        setState(() {
          _isBusy = false;
          _statusError = extraction.issueMessage ??
              'La captura facial no cumple con los requisitos mínimos de calidad.';
          _hudStatusMessage = 'CALIDAD INSUFICIENTE // AJUSTA LUZ O ENCUADRE';
        });
        return;
      }

      final savedStatus = await service.registrarBiometriaEstudiante(
        estudianteId: student.id,
        descriptor: extraction.descriptor!,
        consentimientoTutor: _consentAccepted,
      );

      if (!mounted) return;
      setState(() {
        _biometricStatus = savedStatus;
        _student = student.copyWith(
          facialBiometricsActive: savedStatus.active,
          facialDescriptor: savedStatus.descriptor?.toJson(),
          biometricsRegisteredAt: savedStatus.registeredAt,
          biometricsConsentGranted: savedStatus.consentGranted,
        );
        _captureConfirmed = true;
        _nodeRevealProgress = 1.0;
        _hudStatusMessage = 'HUELLA FACIAL GUARDADA EN SUPABASE ✓';
        _isBusy = false;
      });

      _showFeedback(
        'Huella facial registrada y sincronizada con Supabase correctamente.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _statusError = 'Error al registrar biometría facial: $e';
        _hudStatusMessage = 'ERROR AL GUARDAR EN SUPABASE';
      });
    }
  }

  Future<void> _testBiometricVerification() async {
    final student = _student;
    if (student == null || student.id <= 0) return;

    if (!_cameraReady) {
      await _activateCamera();
      if (!mounted || !_cameraReady) return;
    }

    if (!_hasDetectedFace) {
      _showFeedback(
        'No se detecta un rostro frente a la cámara para ejecutar la prueba.',
        isError: true,
      );
      return;
    }

    setState(() {
      _isBusy = true;
      _statusError = null;
      _nodeRevealProgress = 1.0;
      _hudStatusMessage = 'VERIFICANDO CONTRA DESCRIPTOR EN SUPABASE...';
    });

    try {
      final sample = await _cameraAdapter.captureBiometricSample();
      if (sample == null) {
        if (!mounted) return;
        setState(() {
          _isBusy = false;
          _statusError =
              'No se pudo obtener una captura de prueba desde la cámara.';
        });
        return;
      }

      final service = _resolveBiometricService();
      final result = await service.verificarRostroContraEstudiante(
        estudianteId: student.id,
        captura: sample,
        descriptorPersistido: _biometricStatus?.descriptor,
      );

      if (!mounted) return;
      setState(() {
        _lastTestResult = result;
        _captureConfirmed = result.isApproved;
        _hudStatusMessage = result.isApproved
            ? 'VERIFICACIÓN EXITOSA (${(result.similarity * 100).toStringAsFixed(1)}%) ✓'
            : 'NO COINCIDE (${(result.similarity * 100).toStringAsFixed(1)}%)';
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _statusError = 'Error ejecutando prueba de verificación: $e';
      });
    }
  }

  Future<void> _confirmAndDeleteBiometrics() async {
    final student = _student;
    if (student == null || student.id <= 0) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revocar Biometría Facial'),
        content: Text(
          'Se eliminará permanentemente el descriptor facial guardado de ${student.name} en Supabase. El conductor usará verificación manual hasta que registres una nueva plantilla.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SmartColors.primaryCrimson,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Eliminar registro'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isBusy = true;
      _statusError = null;
    });

    try {
      final service = _resolveBiometricService();
      final revoked = await service.eliminarBiometriaEstudiante(
        estudianteId: student.id,
      );

      if (!mounted) return;
      setState(() {
        _biometricStatus = revoked;
        _student = student.copyWith(clearFacialBiometrics: true);
        _lastTestResult = null;
        _consentAccepted = false;
        _captureConfirmed = false;
        _isFaceLocked = false;
        _scanStability = 0.0;
        _nodeRevealProgress = 0.0;
        _hudStatusMessage = 'BIOMETRÍA REVOCADA // PENDIENTE DE REGISTRO';
        _isBusy = false;
      });

      _showFeedback('Registro biométrico revocado y eliminado de Supabase.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _statusError = 'No se pudo eliminar la biometría: $e';
      });
    }
  }

  void _showFeedback(String message, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 1800),
        backgroundColor:
            isError ? SmartColors.primaryCrimson : SmartColors.deepBlue,
      ),
    );
  }

  void _goBack() {
    _liveMeshTimer?.cancel();
    _cameraAdapter.stop();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(_biometricStatus);
    } else {
      context.go('/student_profile');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isActive = _biometricStatus?.isReadyForVerification ?? false;
    final hasFailedTest = _lastTestResult != null && !_lastTestResult!.isApproved;
    final studentLabel = _student?.name ?? 'ESTUDIANTE';

    return PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          _releaseCameraImmediately();
        }
      },
      child: Scaffold(
        backgroundColor: SmartColors.deepBlack,
        body: SafeArea(
          child: FacialBiometricScannerPanel(
          cameraActive: _cameraReady,
          cameraPreview: _cameraAdapter.buildPreviewWidget(
            fallback: Container(
              color: SmartColors.deepBlack,
              child: const Center(
                child: Icon(
                  Icons.videocam_rounded,
                  color: Colors.white24,
                  size: 48,
                ),
              ),
            ),
          ),
          liveDetection: _liveDetection,
          isFaceLocked: _isFaceLocked,
          nodeRevealProgress: _nodeRevealProgress,
          stabilityScore: _scanStability,
          faceX: _faceX,
          faceY: _faceY,
          isMatchConfirmed: _captureConfirmed,
          isRejected: hasFailedTest,
          targetLabel: studentLabel,
          alignmentInstruction:
              'Ubica el rostro de tu hijo(a) centrado frente a la cámara con buena luz',
          activeBadgeText: 'MAPEO FACIAL // REGISTRO TUTOR',
          confirmedBadgeText: 'HUELLA FACIAL CONFIRMADA',
          rejectedBadgeText: 'VERIFICACIÓN NO COINCIDE',
          inactivePlaceholder: _buildCameraPlaceholder(),
          topHeader: _buildTopFloatingHeader(isActive, studentLabel),
          bottomBar: _buildBottomFloatingControlSheet(isActive),
        ),
      ),
      ),
    );
  }

  Widget _buildCameraPlaceholder() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _cameraDenied
                  ? Icons.videocam_off_rounded
                  : Icons.camera_front_rounded,
              color: _cameraDenied
                  ? SmartColors.primaryCrimson
                  : SmartColors.vibrantCyan,
              size: 52,
            ),
            const SizedBox(height: 12),
            Text(
              _cameraDenied
                  ? 'Permiso de cámara denegado'
                  : 'Activando cámara frontal...',
              textAlign: TextAlign.center,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _cameraDenied
                  ? 'Habilita el permiso de cámara para capturar el descriptor facial del estudiante.'
                  : 'Asegúrate de tener iluminación natural y sin gafas oscuras.',
              textAlign: TextAlign.center,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 12,
                color: Colors.white70,
              ),
            ),
            if (_cameraDenied) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: SmartColors.vibrantCyan,
                  foregroundColor: SmartColors.deepBlack,
                ),
                onPressed: _isBusy ? null : _activateCamera,
                icon: const Icon(Icons.videocam_rounded, size: 18),
                label: const Text('ACTIVAR CÁMARA'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Barra superior flotante idéntica a la del Conductor: badge adaptable + botón `X` sin overflow.
  Widget _buildTopFloatingHeader(bool isActive, String studentLabel) {
    final statusColor =
        isActive ? SmartColors.smartGreen : Colors.amber.shade400;

    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: SmartColors.deepBlack.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: _captureConfirmed
                      ? SmartColors.smartGreen
                      : Colors.white30,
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
                      color: _captureConfirmed
                          ? SmartColors.smartGreen
                          : (_hasDetectedFace
                              ? SmartColors.vibrantCyan
                              : Colors.white70),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'HUELLA FACIAL // ${studentLabel.toUpperCase()}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      isActive ? 'Biometría activa' : 'Pendiente de registro',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 8,
                        fontWeight: FontWeight.w800,
                        color: statusColor,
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
          key: const Key('parent_facial_close_button'),
          onTap: _goBack,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: SmartColors.deepBlack.withValues(alpha: 0.86),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white24, width: 1),
            ),
            child: const Icon(
              Icons.close_rounded,
              color: Colors.white,
              size: 18,
            ),
          ),
        ),
      ],
    );
  }

  /// Tarjeta flotante inferior oscura translúcida sobre la cámara a pantalla completa.
  Widget _buildBottomFloatingControlSheet(bool isActive) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final hash = _biometricStatus?.descriptor?.hash ?? '';
    final shortHash =
        hash.length >= 10 ? hash.substring(0, 10).toUpperCase() : '';
    final nodePct = (_nodeRevealProgress * 100).round();
    final canEnroll = !_isBusy &&
        _consentAccepted &&
        (_student?.id ?? 0) > 0 &&
        _isFaceCenteredForCapture;

    final String registerButtonLabel;
    if (_isBusy) {
      registerButtonLabel = 'PROCESANDO BIOMETRÍA...';
    } else if (!_cameraReady) {
      registerButtonLabel = 'ACTIVAR CÁMARA';
    } else if (isActive) {
      registerButtonLabel = 'ACTUALIZAR HUELLA FACIAL';
    } else {
      registerButtonLabel = 'REGISTRAR HUELLA FACIAL';
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: math.max(220.0, screenHeight * 0.48),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: SmartColors.deepBlack.withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: _captureConfirmed
                ? SmartColors.smartGreen.withValues(alpha: 0.65)
                : Colors.white12,
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_isLoading)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    color: SmartColors.vibrantCyan,
                    backgroundColor: Colors.white12,
                  ),
                ),

              // Fila de telemetría en vivo + recalibración de cámara
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _hudStatusMessage,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: _captureConfirmed
                                ? SmartColors.smartGreen
                                : (_isFaceCenteredForCapture
                                    ? SmartColors.vibrantCyan
                                    : Colors.white),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          isActive
                              ? 'Registrada: ${StudentFacialBiometricsScreen.formatRegistrationDate(_biometricStatus?.registeredAt)}${shortHash.isNotEmpty ? ' • $shortHash…' : ''}'
                              : 'Solo guarda descriptor numérico 36-D (JSONB), sin fotos públicas.',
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
                  if (_cameraReady && _hasDetectedFace) ...[
                    const SizedBox(width: 8),
                    Text(
                      '$nodePct%',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: _captureConfirmed
                            ? SmartColors.smartGreen
                            : SmartColors.vibrantCyan,
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  IconButton(
                    key: const Key('parent_facial_recalibrate_button'),
                    tooltip: 'Recalibrar cámara',
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: EdgeInsets.zero,
                    onPressed: _isBusy ? null : _activateCamera,
                    icon: const Icon(
                      Icons.cameraswitch_rounded,
                      size: 18,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),

              if (_statusError != null) ...[
                const SizedBox(height: 8),
                _buildDarkErrorBanner(_statusError!),
              ],

              if (_lastTestResult != null) ...[
                const SizedBox(height: 8),
                _buildDarkVerificationFeedback(_lastTestResult!),
              ],

              const SizedBox(height: 6),

              // Consentimiento explícito del tutor sobre superficie oscura
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _consentAccepted
                        ? SmartColors.vibrantCyan.withValues(alpha: 0.45)
                        : Colors.white12,
                  ),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: CheckboxListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    value: _consentAccepted,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: SmartColors.vibrantCyan,
                    checkColor: SmartColors.deepBlack,
                    side: const BorderSide(color: Colors.white54, width: 1.5),
                    onChanged: _isBusy
                        ? null
                        : (value) =>
                            setState(() => _consentAccepted = value ?? false),
                    title: Text(
                      'Consentimiento del Padre / Tutor',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    subtitle: Text(
                      'Autorizo registrar el descriptor facial numérico de mi hijo(a) para validar su abordaje escolar.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 10.5,
                        color: Colors.white70,
                        height: 1.25,
                      ),
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 10),

              // Botón principal: deshabilitado hasta que haya consentimiento Y rostro centrado real
              SizedBox(
                height: 44,
                child: FilledButton.icon(
                  key: const Key('parent_facial_register_button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: SmartColors.vibrantCyan,
                    foregroundColor: SmartColors.deepBlack,
                    disabledBackgroundColor: Colors.white12,
                    disabledForegroundColor: Colors.white38,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  onPressed: !_cameraReady
                      ? (_isBusy ? null : _activateCamera)
                      : (canEnroll ? _registerOrUpdateBiometrics : null),
                  icon: Icon(
                    !_cameraReady
                        ? Icons.videocam_rounded
                        : Icons.face_retouching_natural_rounded,
                    size: 18,
                  ),
                  label: Text(
                    registerButtonLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),

              if (isActive) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 38,
                  child: OutlinedButton.icon(
                    key: const Key('parent_facial_test_button'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: SmartColors.vibrantCyan,
                      disabledForegroundColor: Colors.white30,
                      side: BorderSide(
                        color: (_isBusy || !_hasDetectedFace)
                            ? Colors.white12
                            : SmartColors.vibrantCyan.withValues(alpha: 0.65),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    onPressed: (!_isBusy && _hasDetectedFace)
                        ? _testBiometricVerification
                        : null,
                    icon: const Icon(Icons.verified_rounded, size: 16),
                    label: Text(
                      'PROBAR VERIFICACIÓN FACIAL',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 36,
                  child: TextButton.icon(
                    key: const Key('parent_facial_delete_button'),
                    style: TextButton.styleFrom(
                      foregroundColor: SmartColors.primaryCrimson,
                    ),
                    onPressed: _isBusy ? null : _confirmAndDeleteBiometrics,
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: Text(
                      'ELIMINAR REGISTRO BIOMÉTRICO',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDarkErrorBanner(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: SmartColors.primaryCrimson.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: SmartColors.primaryCrimson.withValues(alpha: 0.55),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            color: SmartColors.primaryCrimson,
            size: 16,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDarkVerificationFeedback(FacialVerificationResult result) {
    final approved = result.isApproved;
    final color = approved ? SmartColors.smartGreen : SmartColors.primaryCrimson;
    final pct = (result.similarity * 100).toStringAsFixed(1);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.60)),
      ),
      child: Row(
        children: [
          Icon(
            approved ? Icons.check_circle_rounded : Icons.cancel_rounded,
            color: color,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  approved
                      ? 'PRUEBA EXITOSA • $pct% SIMILITUD'
                      : 'PRUEBA NO COINCIDE • $pct% SIMILITUD',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: color,
                  ),
                ),
                Text(
                  result.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 10.5,
                    color: Colors.white.withValues(alpha: 0.88),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
