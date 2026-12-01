import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:smartroute_flutter/nucleo/servicios/facial_camera_types.dart';
import 'package:smartroute_flutter/nucleo/tema/colors.dart';

/// Panel táctico unificado de reconocimiento biométrico facial compartido entre
/// el módulo **Conductor** (`FacialCheckinScreen`) y el módulo **Padre/Tutor**
/// (`StudentFacialBiometricsScreen`).
///
/// Características visuales consistentes en ambos módulos:
/// - Feed real de cámara a pantalla completa (Android NV21 + ML Kit / iOS BGRA / Web).
/// - Cuando no se detecta rostro: muestra `"BUSCANDO ROSTRO..."` sin pintar nodos en el aire.
/// - Cuando ML Kit entrega geometría real (`boundingBox`, landmarks y contornos):
///   proyecta con `BoxFit.cover` + espejo frontal y dibuja la malla **directamente sobre
///   las coordenadas reales del rostro** para que se mueva con la cara en tiempo real.
/// - Mantiene respaldo limpio para Web o mocks sin landmarks explícitos.
class FacialBiometricScannerPanel extends StatefulWidget {
  final Widget cameraPreview;
  final bool cameraActive;
  final bool isFaceLocked;
  final double nodeRevealProgress;
  final double stabilityScore;
  final double faceX;
  final double faceY;
  final RealFaceDetectionResult? liveDetection;
  final bool isMatchConfirmed;
  final bool isRejected;
  final String targetLabel;
  final String alignmentInstruction;
  final String activeBadgeText;
  final String confirmedBadgeText;
  final String rejectedBadgeText;
  final Widget? topHeader;
  final Widget? bottomBar;
  final Widget? overlayContent;
  final Widget? inactivePlaceholder;
  final double? height;
  final BorderRadius? borderRadius;

  const FacialBiometricScannerPanel({
    super.key,
    required this.cameraPreview,
    this.cameraActive = true,
    this.isFaceLocked = false,
    this.nodeRevealProgress = 0.0,
    this.stabilityScore = 0.0,
    this.faceX = 0.5,
    this.faceY = 0.5,
    this.liveDetection,
    this.isMatchConfirmed = false,
    this.isRejected = false,
    this.targetLabel = 'ESTUDIANTE',
    this.alignmentInstruction =
        'Ubica el rostro centrado frente a la cámara con buena luz',
    this.activeBadgeText = 'ROSTRO EN VIVO // MAPEO FACIAL',
    this.confirmedBadgeText = 'SUJETO IDENTIFICADO',
    this.rejectedBadgeText = 'VERIFICACIÓN RECHAZADA',
    this.topHeader,
    this.bottomBar,
    this.overlayContent,
    this.inactivePlaceholder,
    this.height,
    this.borderRadius,
  });

  @override
  State<FacialBiometricScannerPanel> createState() =>
      _FacialBiometricScannerPanelState();
}

class _FacialBiometricScannerPanelState
    extends State<FacialBiometricScannerPanel>
    with TickerProviderStateMixin {
  late final AnimationController _laserController;
  late final Animation<double> _laserAnimation;
  late final AnimationController _meshPulseController;
  late final Animation<double> _meshPulseAnimation;
  late final AnimationController _trackingJitterController;

  @override
  void initState() {
    super.initState();

    _laserController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    );
    _laserAnimation = Tween<double>(begin: 0.05, end: 0.95).animate(
      CurvedAnimation(parent: _laserController, curve: Curves.easeInOut),
    );

    _meshPulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    );
    _meshPulseAnimation = Tween<double>(begin: 0.85, end: 1.25).animate(
      CurvedAnimation(parent: _meshPulseController, curve: Curves.easeInOut),
    );

    _trackingJitterController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );

    _syncAnimationControllers();
  }

  @override
  void didUpdateWidget(covariant FacialBiometricScannerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimationControllers();
  }

  /// Pausa controladores de 60 FPS cuando la cámara está inactiva o el rostro ya fue confirmado/rechazado.
  void _syncAnimationControllers() {
    final shouldAnimate =
        widget.cameraActive && !widget.isMatchConfirmed && !widget.isRejected;
    final needsFallbackJitter =
        shouldAnimate && !(widget.liveDetection?.hasRealGeometry ?? false);

    if (shouldAnimate) {
      if (!_laserController.isAnimating) _laserController.repeat(reverse: true);
      if (!_meshPulseController.isAnimating) {
        _meshPulseController.repeat(reverse: true);
      }
    } else {
      if (_laserController.isAnimating) _laserController.stop();
      if (_meshPulseController.isAnimating) _meshPulseController.stop();
    }

    if (needsFallbackJitter) {
      if (!_trackingJitterController.isAnimating) {
        _trackingJitterController.repeat(reverse: true);
      }
    } else if (_trackingJitterController.isAnimating) {
      _trackingJitterController.stop();
    }
  }

  @override
  void dispose() {
    _laserController.dispose();
    _meshPulseController.dispose();
    _trackingJitterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detection = widget.liveDetection;
    final hasFace =
        detection != null ? detection.hasFace : widget.isFaceLocked;
    final hasRealGeometry = detection?.hasRealGeometry ?? false;

    final content = Container(
      height: widget.height,
      color: const Color(0xFF061017),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : 360.0;
          final maxH = constraints.maxHeight.isFinite ? constraints.maxHeight : 640.0;
          final isCompact = maxH < 420;

          final boxWidth = math.min(280.0, math.max(170.0, maxW * 0.72));
          final boxHeight = math.min(
            isCompact ? maxH * 0.62 : 350.0,
            math.max(150.0, maxH * 0.66),
          );

          return Stack(
            alignment: Alignment.center,
            children: [
              // 1. Feed real de cámara o vista en espera
              Positioned.fill(
                child: widget.cameraActive
                    ? widget.cameraPreview
                    : (widget.inactivePlaceholder ?? _buildDefaultInactiveView()),
              ),

              // 2. Rejilla óptica HUD sutil
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _CameraGridPainter(),
                  ),
                ),
              ),

              // 3. Sin rostro detectado: muestra "BUSCANDO ROSTRO..." sin pintar nodos en el aire
              if (widget.cameraActive &&
                  !hasFace &&
                  !widget.isRejected &&
                  !widget.isMatchConfirmed)
                IgnorePointer(
                  child: _buildSearchingFaceOverlay(isCompact: isCompact),
                ),

              // 4A. Malla y nodos anclados directamente a coordenadas reales de ML Kit (Android/iOS)
              if (widget.cameraActive &&
                  hasFace &&
                  hasRealGeometry &&
                  !widget.isRejected)
                Positioned.fill(
                  child: IgnorePointer(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(
                        end: widget.isMatchConfirmed
                            ? 1.0
                            : math.max(
                                0.08,
                                widget.nodeRevealProgress.clamp(0.0, 1.0),
                              ),
                      ),
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      builder: (context, animatedReveal, _) {
                        return AnimatedBuilder(
                          animation: Listenable.merge([
                            _meshPulseAnimation,
                            _laserAnimation,
                          ]),
                          builder: (context, _) {
                            return RepaintBoundary(
                              child: CustomPaint(
                                key: const Key('facial_mesh_custom_paint'),
                                size: Size.infinite,
                                painter: RealFaceMeshOverlayPainter(
                                  detection: detection!,
                                  pulseFactor: _meshPulseAnimation.value,
                                  laserY: _laserAnimation.value,
                                  nodeRevealProgress: animatedReveal,
                                  isMatchConfirmed: widget.isMatchConfirmed,
                                  isCentered: detection.isNoseAligned,
                                  badgeText: widget.isMatchConfirmed
                                      ? widget.confirmedBadgeText
                                      : (detection.isNoseAligned
                                          ? widget.activeBadgeText
                                          : 'CENTRA EL ROSTRO'),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),

              // 4B. Respaldo proporcional (Web / mocks sin landmarks explícitos) solo cuando hay rostro
              if (widget.cameraActive &&
                  hasFace &&
                  !hasRealGeometry &&
                  (widget.isFaceLocked || widget.isMatchConfirmed) &&
                  !widget.isRejected)
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _trackingJitterController,
                    builder: (context, child) {
                      final offsetScale = isCompact ? 18.0 : 40.0;
                      final trackingOffset = Offset(
                        (widget.faceX - 0.5) * offsetScale,
                        (widget.faceY - 0.5) * (offsetScale * 0.8),
                      );
                      return Transform.translate(
                        offset: trackingOffset,
                        child: _buildFallbackTrackingBoundingBox(
                          width: boxWidth,
                          height: boxHeight,
                        ),
                      );
                    },
                  ),
                ),

              // 5. Overlay opcional (tarjeta de identidad confirmada o rechazo)
              if (widget.overlayContent != null)
                Positioned.fill(child: widget.overlayContent!),

              // 6. Encabezado telemétrico superior flotante
              if (widget.topHeader != null)
                Positioned(
                  top: isCompact ? 10 : 14,
                  left: isCompact ? 12 : 16,
                  right: isCompact ? 12 : 16,
                  child: widget.topHeader!,
                ),

              // 7. Barra o tarjeta inferior flotante
              if (widget.bottomBar != null)
                Positioned(
                  bottom: isCompact ? 10 : 14,
                  left: isCompact ? 12 : 16,
                  right: isCompact ? 12 : 16,
                  child: widget.bottomBar!,
                ),
            ],
          );
        },
      ),
    );

    if (widget.borderRadius != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius!,
        child: content,
      );
    }
    return content;
  }

  Widget _buildDefaultInactiveView() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.camera_front_rounded,
            color: SmartColors.vibrantCyan,
            size: 44,
          ),
          const SizedBox(height: 10),
          Text(
            'Cámara en espera de activación',
            textAlign: TextAlign.center,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Ubica el rostro frente a la luz natural sin gorra ni gafas oscuras.',
            textAlign: TextAlign.center,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 11,
              color: Colors.white70,
            ),
          ),
        ],
      ),
    );
  }

  /// Indicador limpio cuando no se detecta ningún rostro: sin nodos ni malla en el aire.
  Widget _buildSearchingFaceOverlay({required bool isCompact}) {
    return Align(
      alignment: const Alignment(0, -0.22),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: SmartColors.deepBlack.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: SmartColors.vibrantCyan.withValues(alpha: 0.65),
                  width: 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: SmartColors.vibrantCyan,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'BUSCANDO ROSTRO...',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.7,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: isCompact ? 12 : 18),
            AnimatedBuilder(
              animation: _meshPulseAnimation,
              builder: (context, child) {
                final dotSize = isCompact ? 76.0 : 96.0;
                return SizedBox(
                  width: dotSize,
                  height: dotSize,
                  child: CustomPaint(
                    painter: _NoseAlignmentTargetPainter(
                      pulseFactor: _meshPulseAnimation.value,
                    ),
                  ),
                );
              },
            ),
            SizedBox(height: isCompact ? 10 : 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: SmartColors.deepBlack.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                widget.alignmentInstruction,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: isCompact ? 11 : 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: 0.90),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackTrackingBoundingBox({
    required double width,
    required double height,
  }) {
    final isMatch = widget.isMatchConfirmed;
    final boxColor = isMatch
        ? SmartColors.smartGreen
        : (widget.isRejected ? SmartColors.primaryCrimson : Colors.white);
    final badgeText = isMatch
        ? widget.confirmedBadgeText
        : (widget.isRejected ? widget.rejectedBadgeText : widget.activeBadgeText);

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: boxColor.withValues(alpha: isMatch ? 0.90 : 0.38),
          width: isMatch ? 1.8 : 1.0,
        ),
        boxShadow: isMatch
            ? [
                BoxShadow(
                  color: SmartColors.smartGreen.withValues(alpha: 0.30),
                  blurRadius: 20,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Stack(
        children: [
          _buildCornerMarker(Alignment.topLeft, boxColor),
          _buildCornerMarker(Alignment.topRight, boxColor),
          _buildCornerMarker(Alignment.bottomLeft, boxColor),
          _buildCornerMarker(Alignment.bottomRight, boxColor),
          Positioned(
            top: 8,
            left: 10,
            right: 10,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: SmartColors.deepBlack.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: boxColor.withValues(alpha: 0.45),
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: boxColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            badgeText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              color: boxColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '36-D',
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 8,
                    fontWeight: FontWeight.w600,
                    color: Colors.white54,
                  ),
                ),
              ],
            ),
          ),

          // Malla facial proporcional (respaldo Web / sin landmarks ML Kit)
          Positioned.fill(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(
                end: widget.isMatchConfirmed
                    ? 1.0
                    : widget.nodeRevealProgress.clamp(0.0, 1.0),
              ),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              builder: (context, animatedReveal, child) {
                if (animatedReveal <= 0.02) {
                  return const SizedBox.shrink();
                }
                return AnimatedBuilder(
                  animation: Listenable.merge([
                    _meshPulseAnimation,
                    _laserAnimation,
                    _trackingJitterController,
                  ]),
                  builder: (context, _) {
                    return CustomPaint(
                      key: const Key('facial_mesh_custom_paint'),
                      painter: FacialMeshOverlayPainter(
                        pulseFactor: _meshPulseAnimation.value,
                        laserY: _laserAnimation.value,
                        nodeRevealProgress: animatedReveal,
                        isMatchConfirmed: isMatch,
                        stabilityScore: widget.stabilityScore,
                        jitterFactor: _trackingJitterController.value,
                      ),
                    );
                  },
                );
              },
            ),
          ),

          if (!isMatch)
            AnimatedBuilder(
              animation: _laserAnimation,
              builder: (context, child) {
                return Positioned(
                  top: _laserAnimation.value * (height - 20).clamp(20.0, 340.0),
                  left: 12,
                  right: 12,
                  child: Container(
                    height: 1.5,
                    decoration: BoxDecoration(
                      color: SmartColors.vibrantCyan.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(1),
                      boxShadow: [
                        BoxShadow(
                          color: SmartColors.vibrantCyan.withValues(alpha: 0.4),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCornerMarker(Alignment alignment, Color color) {
    return Align(
      alignment: alignment,
      child: Container(
        width: 14,
        height: 14,
        margin: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          border: Border(
            top: alignment == Alignment.topLeft ||
                    alignment == Alignment.topRight
                ? BorderSide(color: color, width: 1.6)
                : BorderSide.none,
            bottom: alignment == Alignment.bottomLeft ||
                    alignment == Alignment.bottomRight
                ? BorderSide(color: color, width: 1.6)
                : BorderSide.none,
            left: alignment == Alignment.topLeft ||
                    alignment == Alignment.bottomLeft
                ? BorderSide(color: color, width: 1.6)
                : BorderSide.none,
            right: alignment == Alignment.topRight ||
                    alignment == Alignment.bottomRight
                ? BorderSide(color: color, width: 1.6)
                : BorderSide.none,
          ),
        ),
      ),
    );
  }
}

/// Dibuja la malla biométrica y sus nodos **directamente sobre las coordenadas reales**
/// detectadas por Google ML Kit (`boundingBox`, 10 landmarks y contornos faciales),
/// aplicando la proyección exacta `BoxFit.cover` y espejo horizontal de cámara frontal.
class RealFaceMeshOverlayPainter extends CustomPainter {
  final RealFaceDetectionResult detection;
  final double pulseFactor;
  final double laserY;
  final double nodeRevealProgress;
  final bool isMatchConfirmed;
  final bool isCentered;
  final String badgeText;

  RealFaceMeshOverlayPainter({
    required this.detection,
    required this.pulseFactor,
    required this.laserY,
    required this.nodeRevealProgress,
    required this.isMatchConfirmed,
    required this.isCentered,
    required this.badgeText,
  });

  /// Proyecta un punto normalizado `[0..1]` del frame vertical de cámara al canvas
  /// replicando exactamente `FittedBox(fit: BoxFit.cover)` + espejo horizontal si es cámara frontal.
  Offset _projectPoint(Offset norm, Size canvasSize) {
    final imageAspect = detection.imageAspectRatio.clamp(0.35, 2.5);
    final canvasAspect =
        canvasSize.width / math.max(1.0, canvasSize.height);

    double renderedW;
    double renderedH;
    double offsetX;
    double offsetY;

    if (imageAspect > canvasAspect) {
      renderedH = canvasSize.height;
      renderedW = canvasSize.height * imageAspect;
      offsetX = (canvasSize.width - renderedW) / 2.0;
      offsetY = 0.0;
    } else {
      renderedW = canvasSize.width;
      renderedH = canvasSize.width / imageAspect;
      offsetX = 0.0;
      offsetY = (canvasSize.height - renderedH) / 2.0;
    }

    final mx = detection.isMirrored ? (1.0 - norm.dx) : norm.dx;
    return Offset(
      offsetX + mx * renderedW,
      offsetY + norm.dy * renderedH,
    );
  }

  Rect _projectRect(Rect normRect, Size canvasSize) {
    final p1 = _projectPoint(normRect.topLeft, canvasSize);
    final p2 = _projectPoint(normRect.bottomRight, canvasSize);
    return Rect.fromLTRB(
      math.min(p1.dx, p2.dx),
      math.min(p1.dy, p2.dy),
      math.max(p1.dx, p2.dx),
      math.max(p1.dy, p2.dy),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!detection.hasFace) return;

    final accentColor = isMatchConfirmed
        ? SmartColors.smartGreen
        : (isCentered ? SmartColors.vibrantCyan : Colors.amberAccent);

    // 1. Calcular rectángulo real del rostro proyectado en pantalla
    Rect? faceRect;
    if (detection.normalizedBoundingBox != null) {
      faceRect = _projectRect(detection.normalizedBoundingBox!, size);
    }

    // 2. Proyectar landmarks reales
    final lm = <String, Offset>{};
    detection.normalizedLandmarks.forEach((key, value) {
      lm[key] = _projectPoint(value, size);
    });

    // 3. Proyectar contornos reales de ML Kit
    final contours = <String, List<Offset>>{};
    detection.normalizedContours.forEach((key, pts) {
      if (pts.isNotEmpty) {
        contours[key] = pts.map((p) => _projectPoint(p, size)).toList(growable: false);
      }
    });

    // Inferir faceRect desde landmarks/contornos si no venía boundingBox explícito
    if (faceRect == null) {
      final allPts = <Offset>[
        ...lm.values,
        for (final list in contours.values) ...list,
      ];
      if (allPts.isEmpty) return;
      double minX = allPts.first.dx;
      double maxX = allPts.first.dx;
      double minY = allPts.first.dy;
      double maxY = allPts.first.dy;
      for (final p in allPts) {
        if (p.dx < minX) minX = p.dx;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dy > maxY) maxY = p.dy;
      }
      faceRect = Rect.fromLTRB(minX - 18, minY - 24, maxX + 18, maxY + 18);
    }

    // 4. Dibujar marco táctico y esquinas directamente alrededor del rostro real
    final paddedRect = faceRect.inflate(8.0);
    final frameRRect = RRect.fromRectAndRadius(paddedRect, const Radius.circular(14));
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = accentColor.withValues(alpha: isMatchConfirmed ? 0.72 : 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isMatchConfirmed ? 1.8 : 1.0,
    );
    _drawCornerBrackets(canvas, paddedRect, accentColor);

    // 5. Recopilar aristas y nodos reales anclados al rostro (orden anatómico progresivo)
    final edges = <List<Offset>>[];
    final nodes = <Offset>[];
    final majorNodes = <Offset>{};

    void addEdge(String aKey, String bKey) {
      final a = lm[aKey];
      final b = lm[bKey];
      if (a != null && b != null) {
        edges.add([a, b]);
      }
    }

    void addContourPolyline(
      String key, {
      bool closed = false,
      int nodeStride = 2,
    }) {
      final pts = contours[key];
      if (pts == null || pts.length < 2) return;
      for (int i = 0; i < pts.length - 1; i++) {
        edges.add([pts[i], pts[i + 1]]);
      }
      if (closed && pts.length > 2) {
        edges.add([pts.last, pts.first]);
      }
      for (int i = 0; i < pts.length; i += math.max(1, nodeStride)) {
        nodes.add(pts[i]);
      }
    }

    // Ola 1: Nariz y puente nasal
    addContourPolyline('noseBridge', nodeStride: 1);
    addContourPolyline('noseBottom', nodeStride: 1);
    if (lm['noseBase'] != null) {
      nodes.add(lm['noseBase']!);
      majorNodes.add(lm['noseBase']!);
    }

    // Ola 2: Ojos y cejas reales
    addContourPolyline('leftEye', closed: true, nodeStride: 3);
    addContourPolyline('rightEye', closed: true, nodeStride: 3);
    addContourPolyline('leftEyebrowTop', nodeStride: 2);
    addContourPolyline('rightEyebrowTop', nodeStride: 2);
    for (final k in const ['leftEye', 'rightEye']) {
      if (lm[k] != null) {
        nodes.add(lm[k]!);
        majorNodes.add(lm[k]!);
      }
    }
    addEdge('leftEye', 'rightEye');
    addEdge('leftEye', 'noseBase');
    addEdge('rightEye', 'noseBase');

    // Ola 3: Mejillas y orejas reales
    for (final k in const ['leftCheek', 'rightCheek', 'leftEar', 'rightEar']) {
      if (lm[k] != null) {
        nodes.add(lm[k]!);
        if (k == 'leftCheek' || k == 'rightCheek') {
          majorNodes.add(lm[k]!);
        }
      }
    }
    addEdge('leftEye', 'leftCheek');
    addEdge('rightEye', 'rightCheek');
    addEdge('noseBase', 'leftCheek');
    addEdge('noseBase', 'rightCheek');
    addEdge('leftCheek', 'leftEar');
    addEdge('rightCheek', 'rightEar');
    addEdge('leftEye', 'leftEar');
    addEdge('rightEye', 'rightEar');

    // Ola 4: Boca y labios reales
    addContourPolyline('upperLipTop', nodeStride: 2);
    addContourPolyline('lowerLipBottom', nodeStride: 2);
    for (final k in const ['leftMouth', 'rightMouth', 'bottomMouth']) {
      if (lm[k] != null) {
        nodes.add(lm[k]!);
        majorNodes.add(lm[k]!);
      }
    }
    addEdge('noseBase', 'leftMouth');
    addEdge('noseBase', 'rightMouth');
    addEdge('noseBase', 'bottomMouth');
    addEdge('leftMouth', 'bottomMouth');
    addEdge('rightMouth', 'bottomMouth');
    addEdge('leftMouth', 'rightMouth');
    addEdge('leftCheek', 'leftMouth');
    addEdge('rightCheek', 'rightMouth');

    // Ola 5: Contorno completo del óvalo facial / mandíbula
    addContourPolyline('face', closed: true, nodeStride: 3);

    // Conectar puntos del contorno oval a los landmarks principales para efecto malla 3D real
    final faceOval = contours['face'];
    if (faceOval != null && faceOval.length >= 12) {
      final topForehead = faceOval.first;
      final chin = faceOval[faceOval.length ~/ 2];
      majorNodes.add(chin);
      if (lm['leftEye'] != null) edges.add([topForehead, lm['leftEye']!]);
      if (lm['rightEye'] != null) edges.add([topForehead, lm['rightEye']!]);
      if (lm['bottomMouth'] != null) edges.add([lm['bottomMouth']!, chin]);
      if (lm['leftMouth'] != null) edges.add([lm['leftMouth']!, chin]);
      if (lm['rightMouth'] != null) edges.add([lm['rightMouth']!, chin]);
    }

    // 6. Dibujar haz láser estrictamente dentro del bounding box real del rostro
    final laserPixelY =
        paddedRect.top + (laserY.clamp(0.0, 1.0) * paddedRect.height);
    if (!isMatchConfirmed) {
      final laserPaint = Paint()
        ..color = accentColor.withValues(alpha: 0.72)
        ..strokeWidth = 1.6;
      canvas.drawLine(
        Offset(paddedRect.left + 8, laserPixelY),
        Offset(paddedRect.right - 8, laserPixelY),
        laserPaint,
      );
    }

    // 7. Dibujar aristas progresivas directamente sobre el rostro real (reutilizando Paint)
    final reveal = nodeRevealProgress.clamp(0.0, 1.0);
    final exactEdges = edges.length * reveal;
    final fullEdges = exactEdges.floor().clamp(0, edges.length);
    final partialFrac = exactEdges - fullEdges;
    final edgePaint = Paint()..style = PaintingStyle.stroke;

    for (int i = 0; i < edges.length; i++) {
      if (i > fullEdges) break;
      final p1 = edges[i][0];
      final rawP2 = edges[i][1];
      final p2 = (i == fullEdges && fullEdges < edges.length)
          ? Offset.lerp(p1, rawP2, partialFrac)!
          : rawP2;

      final midY = (p1.dy + p2.dy) / 2.0;
      final distToLaser = (midY - laserPixelY).abs();
      final laserGlow =
          isMatchConfirmed ? 0.0 : math.max(0.0, 1.0 - (distToLaser / 38.0));

      final lineColor = isMatchConfirmed
          ? SmartColors.smartGreen.withValues(alpha: 0.58)
          : Color.lerp(
              Colors.white.withValues(alpha: 0.36),
              accentColor.withValues(alpha: 0.88),
              laserGlow,
            )!;

      edgePaint
        ..color = lineColor
        ..strokeWidth = 0.95 + (isMatchConfirmed ? 0.3 : 0.7 * laserGlow);
      canvas.drawLine(p1, p2, edgePaint);
    }

    // 8. Dibujar nodos luminosos progresivos directamente sobre los puntos reales detectados
    final exactNodes = nodes.length * reveal;
    final visibleNodes = exactNodes.ceil().clamp(0, nodes.length);
    final circlePaint = Paint()..style = PaintingStyle.fill;

    for (int i = 0; i < visibleNodes; i++) {
      final pos = nodes[i];
      final isMajor = majorNodes.contains(pos);
      final popFactor = (exactNodes - i).clamp(0.30, 1.0);
      final distToLaser = (pos.dy - laserPixelY).abs();
      final laserProximity =
          isMatchConfirmed ? 0.0 : math.max(0.0, 1.0 - (distToLaser / 38.0));
      final laserBoost = math.pow(laserProximity, 1.4).toDouble();

      final baseCore = isMajor ? 3.0 : 1.9;
      final coreRadius =
          ((baseCore * (0.92 + 0.14 * pulseFactor)) + (2.0 * laserBoost)) *
              popFactor;
      final haloRadius =
          ((isMajor ? 6.4 : 4.0) * pulseFactor + (6.0 * laserBoost)) *
              popFactor;

      final haloColor = isMatchConfirmed
          ? SmartColors.smartGreen.withValues(alpha: 0.36)
          : (laserProximity > 0.10
              ? accentColor.withValues(alpha: 0.24 + 0.46 * laserBoost)
              : Colors.white.withValues(alpha: 0.24 * pulseFactor));

      final coreColor = isMatchConfirmed
          ? SmartColors.smartGreen
          : (isMajor
              ? Color.lerp(Colors.white, accentColor, 0.55 + 0.45 * laserBoost)!
              : Colors.white);

      circlePaint.color = haloColor;
      canvas.drawCircle(pos, haloRadius, circlePaint);
      circlePaint.color = coreColor;
      canvas.drawCircle(pos, coreRadius, circlePaint);
    }

    // 9. Etiqueta táctica anclada sobre el rostro real (clamp para no tapar el header)
    final textPainter = TextPainter(
      text: TextSpan(
        text: badgeText,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 9.0,
          fontWeight: FontWeight.w800,
          color: accentColor,
          letterSpacing: 0.4,
        ),
      ),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(100.0, size.width - 40.0));

    final pillW = textPainter.width + 16.0;
    final pillH = textPainter.height + 8.0;
    final pillX = (paddedRect.left)
        .clamp(12.0, math.max(12.0, size.width - pillW - 12.0))
        .toDouble();
    final pillY = (paddedRect.top - pillH - 6.0)
        .clamp(58.0, math.max(58.0, size.height - 160.0))
        .toDouble();
    final pillRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(pillX, pillY, pillW, pillH),
      const Radius.circular(6),
    );
    canvas.drawRRect(
      pillRect,
      Paint()..color = SmartColors.deepBlack.withValues(alpha: 0.82),
    );
    canvas.drawRRect(
      pillRect,
      Paint()
        ..color = accentColor.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );
    textPainter.paint(canvas, Offset(pillX + 8.0, pillY + 4.0));
  }

  void _drawCornerBrackets(Canvas canvas, Rect rect, Color color) {
    final len = math.min(22.0, math.min(rect.width, rect.height) * 0.18);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // Top-left
    canvas.drawLine(rect.topLeft, rect.topLeft + Offset(len, 0), paint);
    canvas.drawLine(rect.topLeft, rect.topLeft + Offset(0, len), paint);
    // Top-right
    canvas.drawLine(rect.topRight, rect.topRight + Offset(-len, 0), paint);
    canvas.drawLine(rect.topRight, rect.topRight + Offset(0, len), paint);
    // Bottom-left
    canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(len, 0), paint);
    canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(0, -len), paint);
    // Bottom-right
    canvas.drawLine(rect.bottomRight, rect.bottomRight + Offset(-len, 0), paint);
    canvas.drawLine(rect.bottomRight, rect.bottomRight + Offset(0, -len), paint);
  }

  @override
  bool shouldRepaint(covariant RealFaceMeshOverlayPainter oldDelegate) => true;
}

class _CameraGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.04)
      ..strokeWidth = 0.8;

    const step = 42.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Malla facial anatómica proporcional de respaldo (Web o entorno sin landmarks ML Kit).
class FacialMeshOverlayPainter extends CustomPainter {
  final double pulseFactor;
  final double laserY;
  final double nodeRevealProgress;
  final bool isMatchConfirmed;
  final double stabilityScore;
  final double jitterFactor;

  FacialMeshOverlayPainter({
    required this.pulseFactor,
    this.laserY = 0.5,
    required this.nodeRevealProgress,
    required this.isMatchConfirmed,
    this.stabilityScore = 50.0,
    this.jitterFactor = 0.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final sx = size.width / 290.0;
    final sy = size.height / 360.0;
    final scanningFactor =
        isMatchConfirmed ? 0.0 : (1.0 - (stabilityScore / 100.0).clamp(0.0, 1.0));
    final laserTargetY = (laserY * size.height) - center.dy;

    Offset pt(double dx, double dy) {
      final distY = (dy * sy - laserTargetY).abs();
      final laserWave = math.exp(-math.pow(distY / 42.0, 2));
      final lateralDirection = dx == 0 ? 0.0 : (dx > 0 ? 1.0 : -1.0);
      final morphX = lateralDirection * laserWave * 4.2 * scanningFactor;
      final microJitterX =
          math.sin(jitterFactor * math.pi * 2 + dy * 0.04) * 1.8 * scanningFactor;
      final microJitterY =
          math.cos(jitterFactor * math.pi * 2 + dx * 0.04) * 1.4 * scanningFactor;

      return Offset(
        center.dx + (dx + morphX + microJitterX) * sx,
        center.dy + (dy + microJitterY) * sy,
      );
    }

    // 1. Nariz
    final nasion = pt(0, -44);
    final rhinion = pt(0, -20);
    final noseTip = pt(0, 2);
    final alarL = pt(-24, 2);
    final alarR = pt(24, 2);
    final subnasale = pt(0, 16);

    // 2. Ojos y cejas
    final glabella = pt(0, -68);
    final browMidL = pt(-52, -76);
    final browMidR = pt(52, -76);
    final browTailL = pt(-96, -60);
    final browTailR = pt(96, -60);
    final eyeInnerL = pt(-26, -45);
    final eyeInnerR = pt(26, -45);
    final eyePupilL = pt(-54, -45);
    final eyePupilR = pt(54, -45);
    final eyeOuterL = pt(-82, -45);
    final eyeOuterR = pt(82, -45);

    // 3. Pómulos
    final zygomaL = pt(-110, -2);
    final zygomaR = pt(110, -2);
    final infraorbitalL = pt(-52, -20);
    final infraorbitalR = pt(52, -20);
    final midCheekL = pt(-78, 26);
    final midCheekR = pt(78, 26);

    // 4. Boca
    final cupidDip = pt(0, 34);
    final mouthL = pt(-38, 42);
    final mouthC = pt(0, 44);
    final mouthR = pt(38, 42);
    final lowerLip = pt(0, 58);

    // 5. Contorno craneal y mandíbula
    final foreheadC = pt(0, -112);
    final templeL = pt(-104, -78);
    final templeR = pt(104, -78);
    final jawAngleL = pt(-94, 56);
    final jawAngleR = pt(94, 56);
    final jawMidL = pt(-60, 86);
    final jawMidR = pt(60, 86);
    final chin = pt(0, 108);

    final nodes = <Offset>[
      noseTip,
      rhinion,
      nasion,
      alarL,
      alarR,
      subnasale,
      glabella,
      eyeInnerL,
      eyeInnerR,
      eyePupilL,
      eyePupilR,
      eyeOuterL,
      eyeOuterR,
      browMidL,
      browMidR,
      browTailL,
      browTailR,
      infraorbitalL,
      infraorbitalR,
      zygomaL,
      zygomaR,
      midCheekL,
      midCheekR,
      cupidDip,
      mouthC,
      mouthL,
      mouthR,
      lowerLip,
      foreheadC,
      templeL,
      templeR,
      jawAngleL,
      jawAngleR,
      jawMidL,
      jawMidR,
      chin,
    ];

    final majorNodes = <Offset>{
      noseTip,
      eyePupilL,
      eyePupilR,
      glabella,
      zygomaL,
      zygomaR,
      mouthC,
      chin,
    };

    final connections = <List<Offset>>[
      [nasion, rhinion],
      [rhinion, noseTip],
      [rhinion, alarL],
      [rhinion, alarR],
      [alarL, noseTip],
      [alarR, noseTip],
      [noseTip, subnasale],
      [alarL, subnasale],
      [alarR, subnasale],
      [glabella, nasion],
      [eyeInnerL, nasion],
      [eyeInnerR, nasion],
      [glabella, eyeInnerL],
      [glabella, eyeInnerR],
      [eyeInnerL, eyePupilL],
      [eyePupilL, eyeOuterL],
      [eyeInnerR, eyePupilR],
      [eyePupilR, eyeOuterR],
      [glabella, browMidL],
      [browMidL, browTailL],
      [browMidL, eyePupilL],
      [browTailL, eyeOuterL],
      [glabella, browMidR],
      [browMidR, browTailR],
      [browMidR, eyePupilR],
      [browTailR, eyeOuterR],
      [eyePupilL, infraorbitalL],
      [eyePupilR, infraorbitalR],
      [eyeOuterL, zygomaL],
      [eyeOuterR, zygomaR],
      [browTailL, zygomaL],
      [browTailR, zygomaR],
      [infraorbitalL, alarL],
      [infraorbitalR, alarR],
      [infraorbitalL, zygomaL],
      [infraorbitalR, zygomaR],
      [zygomaL, midCheekL],
      [zygomaR, midCheekR],
      [infraorbitalL, midCheekL],
      [infraorbitalR, midCheekR],
      [alarL, midCheekL],
      [alarR, midCheekR],
      [subnasale, cupidDip],
      [cupidDip, mouthC],
      [cupidDip, mouthL],
      [cupidDip, mouthR],
      [mouthL, mouthC],
      [mouthC, mouthR],
      [mouthC, lowerLip],
      [mouthL, lowerLip],
      [mouthR, lowerLip],
      [midCheekL, mouthL],
      [midCheekR, mouthR],
      [foreheadC, glabella],
      [foreheadC, browMidL],
      [foreheadC, browMidR],
      [foreheadC, templeL],
      [foreheadC, templeR],
      [templeL, browTailL],
      [templeR, browTailR],
      [templeL, zygomaL],
      [templeR, zygomaR],
      [zygomaL, jawAngleL],
      [zygomaR, jawAngleR],
      [midCheekL, jawAngleL],
      [midCheekR, jawAngleR],
      [jawAngleL, jawMidL],
      [jawAngleR, jawMidR],
      [mouthL, jawMidL],
      [mouthR, jawMidR],
      [jawMidL, chin],
      [jawMidR, chin],
      [lowerLip, chin],
    ];

    final laserPixelY = laserY * size.height;
    final exactEdges = connections.length * nodeRevealProgress.clamp(0.0, 1.0);
    final fullEdges = exactEdges.floor().clamp(0, connections.length);
    final partialEdgeFraction = exactEdges - fullEdges;

    for (int i = 0; i < connections.length; i++) {
      if (i > fullEdges) break;
      final p1 = connections[i][0];
      final rawP2 = connections[i][1];
      final p2 = (i == fullEdges && fullEdges < connections.length)
          ? Offset.lerp(p1, rawP2, partialEdgeFraction)!
          : rawP2;

      final midY = (p1.dy + p2.dy) / 2;
      final distToLaser = (midY - laserPixelY).abs();
      final laserGlow =
          isMatchConfirmed ? 0.0 : math.max(0.0, 1.0 - (distToLaser / 36.0));

      final lineColor = isMatchConfirmed
          ? SmartColors.smartGreen.withValues(alpha: 0.52)
          : (laserGlow > 0.05
              ? Color.lerp(
                  Colors.white.withValues(alpha: 0.36),
                  SmartColors.vibrantCyan.withValues(alpha: 0.80),
                  laserGlow,
                )!
              : Colors.white.withValues(alpha: 0.36));

      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = lineColor
          ..strokeWidth = 0.85 + (isMatchConfirmed ? 0.25 : 0.65 * laserGlow)
          ..style = PaintingStyle.stroke,
      );
    }

    final exactNodes = nodes.length * nodeRevealProgress.clamp(0.0, 1.0);
    final visibleNodes = exactNodes.ceil().clamp(0, nodes.length);

    for (int i = 0; i < visibleNodes; i++) {
      final pos = nodes[i];
      final isMajor = majorNodes.contains(pos);
      final popFactor = (exactNodes - i).clamp(0.25, 1.0);
      final distToLaser = (pos.dy - laserPixelY).abs();
      final laserProximity =
          isMatchConfirmed ? 0.0 : math.max(0.0, 1.0 - (distToLaser / 36.0));
      final laserBoost = math.pow(laserProximity, 1.5).toDouble();

      final baseCore = isMajor ? 2.6 : 1.9;
      final coreRadius =
          ((baseCore * (0.92 + 0.14 * pulseFactor)) + (2.0 * laserBoost)) *
              popFactor;
      final haloRadius =
          ((isMajor ? 5.6 : 4.0) * pulseFactor + (6.0 * laserBoost)) *
              popFactor;

      final haloColor = isMatchConfirmed
          ? SmartColors.smartGreen.withValues(alpha: 0.35)
          : (laserProximity > 0.1
              ? SmartColors.vibrantCyan
                  .withValues(alpha: 0.22 + 0.48 * laserBoost)
              : Colors.white.withValues(alpha: 0.22 * pulseFactor));

      final coreColor = isMatchConfirmed
          ? SmartColors.smartGreen
          : (laserProximity > 0.15
              ? Color.lerp(Colors.white, SmartColors.vibrantCyan, laserBoost)!
              : Colors.white);

      canvas.drawCircle(
        pos,
        haloRadius,
        Paint()
          ..color = haloColor
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        pos,
        coreRadius,
        Paint()
          ..color = coreColor
          ..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(covariant FacialMeshOverlayPainter oldDelegate) => true;
}

/// Dibuja la línea vectorial ortogonal que une la tarjeta flotante de identidad al bounding box.
class SurveillanceConnectorPainter extends CustomPainter {
  final Offset start;
  final Offset end;
  final Color color;

  SurveillanceConnectorPainter({
    required this.start,
    required this.end,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = color.withValues(alpha: 0.90)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    final dotPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final path = Path();
    final midX = start.dx + (end.dx - start.dx) * 0.45;
    path.moveTo(start.dx, start.dy);
    path.lineTo(midX, start.dy);
    path.lineTo(midX, end.dy);
    path.lineTo(end.dx, end.dy);

    canvas.drawPath(path, linePaint);
    canvas.drawCircle(start, 3.0, dotPaint);
    canvas.drawCircle(Offset(midX, start.dy), 2.2, dotPaint);
    canvas.drawCircle(Offset(midX, end.dy), 2.2, dotPaint);
    canvas.drawCircle(end, 3.5, dotPaint);
  }

  @override
  bool shouldRepaint(covariant SurveillanceConnectorPainter oldDelegate) =>
      oldDelegate.start != start ||
      oldDelegate.end != end ||
      oldDelegate.color != color;
}

class _NoseAlignmentTargetPainter extends CustomPainter {
  final double pulseFactor;

  _NoseAlignmentTargetPainter({required this.pulseFactor});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final scale = size.width / 100.0;

    canvas.drawCircle(
      center,
      38 * scale * pulseFactor,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.20)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    canvas.drawCircle(
      center,
      22 * scale,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );

    final crossPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.65)
      ..strokeWidth = 1.2;
    canvas.drawLine(
      Offset(center.dx, center.dy - 30 * scale),
      Offset(center.dx, center.dy - 14 * scale),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy + 14 * scale),
      Offset(center.dx, center.dy + 30 * scale),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx - 30 * scale, center.dy),
      Offset(center.dx - 14 * scale, center.dy),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx + 14 * scale, center.dy),
      Offset(center.dx + 30 * scale, center.dy),
      crossPaint,
    );

    canvas.drawCircle(
      center,
      8 * scale * pulseFactor,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.28 * pulseFactor)
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      center,
      4.2 * scale,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(covariant _NoseAlignmentTargetPainter oldDelegate) => true;
}
