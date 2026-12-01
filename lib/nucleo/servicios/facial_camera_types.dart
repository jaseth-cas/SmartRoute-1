import 'dart:typed_data';
import 'package:flutter/widgets.dart';

/// Resultado del análisis en vivo de alineación y geometría facial desde cámara Web o nativa.
class RealFaceDetectionResult {
  final bool hasFace;
  final bool isNoseAligned;
  final double confidence;
  final double faceX;
  final double faceY;
  final double faceWidth;
  final double faceHeight;
  final String status;

  /// Bounding box real del rostro normalizado `[0..1]` en coordenadas verticales de cámara.
  final Rect? normalizedBoundingBox;

  /// Landmarks anatómicos reales (ojos, nariz, boca, mejillas, orejas) normalizados `[0..1]`.
  final Map<String, Offset> normalizedLandmarks;

  /// Contornos faciales reales de Google ML Kit normalizados `[0..1]` (óvalo, cejas, ojos, nariz, labios).
  final Map<String, List<Offset>> normalizedContours;

  /// Relación de aspecto (`width / height`) del fotograma vertical de la cámara para mapear `BoxFit.cover`.
  final double imageAspectRatio;

  /// Indica si el preview de cámara está espejado horizontalmente (cámara frontal selfie).
  final bool isMirrored;

  const RealFaceDetectionResult({
    required this.hasFace,
    this.isNoseAligned = false,
    required this.confidence,
    required this.faceX,
    required this.faceY,
    required this.faceWidth,
    required this.faceHeight,
    required this.status,
    this.normalizedBoundingBox,
    this.normalizedLandmarks = const {},
    this.normalizedContours = const {},
    this.imageAspectRatio = 0.75,
    this.isMirrored = true,
  });

  /// Indica si el resultado cuenta con coordenadas reales de ML Kit / detector para anclar la malla.
  bool get hasRealGeometry =>
      hasFace &&
      (normalizedBoundingBox != null ||
          normalizedLandmarks.isNotEmpty ||
          normalizedContours.isNotEmpty);

  factory RealFaceDetectionResult.noFace([String reason = 'BUSCANDO_ROSTRO']) {
    return RealFaceDetectionResult(
      hasFace: false,
      isNoseAligned: false,
      confidence: 0.0,
      faceX: 0.5,
      faceY: 0.5,
      faceWidth: 0.0,
      faceHeight: 0.0,
      status: reason,
    );
  }
}

/// Muestra biométrica compacta extraída del sensor óptico (matriz de luminancia en escala de grises
/// del recorte facial + proporciones geométricas). Nunca almacena fotos crudas.
class FacialFrameSample {
  final int gridWidth;
  final int gridHeight;

  /// Valores de luminancia en escala de grises [0..255] de longitud `gridWidth * gridHeight`.
  final List<double> luminanceGrid;

  /// Cuadrículas candidatas opcionales (p. ej. recortes ±10% alrededor del bounding box ML Kit)
  /// para mantener estabilidad cuando el estudiante se acerca o aleja de la cámara.
  final List<List<double>> candidateLuminanceGrids;
  final bool hasFace;
  final double faceConfidence;
  final double aspectRatio;
  final double eyeDistanceRatio;
  final double eyeToNoseRatio;
  final double noseToMouthRatio;
  final String source;

  const FacialFrameSample({
    required this.gridWidth,
    required this.gridHeight,
    required this.luminanceGrid,
    this.candidateLuminanceGrids = const [],
    this.hasFace = true,
    this.faceConfidence = 0.95,
    this.aspectRatio = 0.82,
    this.eyeDistanceRatio = 0.36,
    this.eyeToNoseRatio = 0.28,
    this.noseToMouthRatio = 0.24,
    this.source = 'camera_frame',
  });

  /// Construye una muestra 16x16 determinística directamente desde el plano de luminancia Y
  /// de un fotograma NV21 / YUV420 de Android (`startImageStream`), rotando según
  /// `rotationDegrees` (0, 90, 180, 270) y recortando el bounding box exacto de ML Kit.
  factory FacialFrameSample.fromNv21YPlane({
    required Uint8List yPlaneBytes,
    required int rawWidth,
    required int rawHeight,
    required int bytesPerRow,
    int rotationDegrees = 270,
    int targetGridSize = 16,
    bool hasFace = true,
    double faceConfidence = 0.96,
    double cropLeftRatio = 0.20,
    double cropTopRatio = 0.15,
    double cropWidthRatio = 0.60,
    double cropHeightRatio = 0.70,
    double? aspectRatio,
    double eyeDistanceRatio = 0.36,
    double eyeToNoseRatio = 0.28,
    double noseToMouthRatio = 0.24,
    bool includeMultiScaleCandidates = true,
    String source = 'mlkit_stream_nv21',
  }) {
    final safeStride = bytesPerRow >= rawWidth ? bytesPerRow : rawWidth;
    if (rawWidth <= 0 ||
        rawHeight <= 0 ||
        yPlaneBytes.length < (rawHeight - 1) * safeStride + rawWidth) {
      return FacialFrameSample(
        gridWidth: targetGridSize,
        gridHeight: targetGridSize,
        luminanceGrid: List<double>.filled(targetGridSize * targetGridSize, 0.0),
        hasFace: false,
        faceConfidence: 0.0,
        source: source,
      );
    }

    final normRot = ((rotationDegrees % 360) + 360) % 360;
    final swapDims = normRot == 90 || normRot == 270;
    final uprightW = swapDims ? rawHeight : rawWidth;
    final uprightH = swapDims ? rawWidth : rawHeight;

    int sampleUprightLuma(int ux, int uy) {
      int rx;
      int ry;
      switch (normRot) {
        case 90:
          rx = uy;
          ry = rawHeight - 1 - ux;
          break;
        case 180:
          rx = rawWidth - 1 - ux;
          ry = rawHeight - 1 - uy;
          break;
        case 270:
          rx = rawWidth - 1 - uy;
          ry = ux;
          break;
        default:
          rx = ux;
          ry = uy;
          break;
      }
      final clampedX = rx.clamp(0, rawWidth - 1);
      final clampedY = ry.clamp(0, rawHeight - 1);
      final idx = clampedY * safeStride + clampedX;
      return idx < yPlaneBytes.length ? yPlaneBytes[idx] : 0;
    }

    List<double> sampleCrop(
      double leftR,
      double topR,
      double widthR,
      double heightR,
    ) {
      final safeLeft = leftR.clamp(0.0, 0.95);
      final safeTop = topR.clamp(0.0, 0.95);
      final safeWidth = widthR.clamp(0.05, 1.0 - safeLeft);
      final safeHeight = heightR.clamp(0.05, 1.0 - safeTop);

      final roiX = (uprightW * safeLeft).floor().clamp(0, uprightW - 1);
      final roiY = (uprightH * safeTop).floor().clamp(0, uprightH - 1);
      final roiW = (uprightW * safeWidth).floor().clamp(1, uprightW - roiX);
      final roiH = (uprightH * safeHeight).floor().clamp(1, uprightH - roiY);

      final grid = List<double>.filled(targetGridSize * targetGridSize, 0.0);

      for (int gy = 0; gy < targetGridSize; gy++) {
        final yStart = roiY + ((gy * roiH) ~/ targetGridSize);
        final yEnd = (roiY + (((gy + 1) * roiH) ~/ targetGridSize))
            .clamp(yStart + 1, uprightH);
        final stepY = ((yEnd - yStart) > 4) ? ((yEnd - yStart) ~/ 4) : 1;

        for (int gx = 0; gx < targetGridSize; gx++) {
          final xStart = roiX + ((gx * roiW) ~/ targetGridSize);
          final xEnd = (roiX + (((gx + 1) * roiW) ~/ targetGridSize))
              .clamp(xStart + 1, uprightW);
          final stepX = ((xEnd - xStart) > 4) ? ((xEnd - xStart) ~/ 4) : 1;

          double sum = 0.0;
          int count = 0;
          for (int uy = yStart; uy < yEnd; uy += stepY) {
            for (int ux = xStart; ux < xEnd; ux += stepX) {
              sum += sampleUprightLuma(ux, uy);
              count++;
            }
          }
          grid[gy * targetGridSize + gx] = count > 0 ? sum / count : 0.0;
        }
      }
      return grid;
    }

    final primaryGrid = sampleCrop(
      cropLeftRatio,
      cropTopRatio,
      cropWidthRatio,
      cropHeightRatio,
    );

    final candidates = <List<double>>[];
    if (includeMultiScaleCandidates && hasFace) {
      final centerX = cropLeftRatio + (cropWidthRatio / 2.0);
      final centerY = cropTopRatio + (cropHeightRatio / 2.0);
      for (final scale in const [0.90, 1.10]) {
        final scaledW = (cropWidthRatio * scale).clamp(0.08, 1.0);
        final scaledH = (cropHeightRatio * scale).clamp(0.08, 1.0);
        final scaledL = (centerX - scaledW / 2.0).clamp(0.0, 1.0 - scaledW);
        final scaledT = (centerY - scaledH / 2.0).clamp(0.0, 1.0 - scaledH);
        candidates.add(sampleCrop(scaledL, scaledT, scaledW, scaledH));
      }
    }

    final roiW = (uprightW * cropWidthRatio).clamp(1.0, uprightW.toDouble());
    final roiH = (uprightH * cropHeightRatio).clamp(1.0, uprightH.toDouble());
    final resolvedAspect = aspectRatio ?? (roiW / roiH).clamp(0.45, 1.35);

    return FacialFrameSample(
      gridWidth: targetGridSize,
      gridHeight: targetGridSize,
      luminanceGrid: primaryGrid,
      candidateLuminanceGrids: candidates,
      hasFace: hasFace,
      faceConfidence: faceConfidence,
      aspectRatio: resolvedAspect,
      eyeDistanceRatio: eyeDistanceRatio,
      eyeToNoseRatio: eyeToNoseRatio,
      noseToMouthRatio: noseToMouthRatio,
      source: source,
    );
  }

  /// Construye una muestra 16x16 determinística a partir de un buffer RGBA o BGRA crudo.
  /// Cuando [includeMultiScaleCandidates] es `true`, genera recortes adicionales (±10%)
  /// centrados en el rostro para tolerar variaciones de distancia.
  factory FacialFrameSample.fromRgbaBytes({
    required Uint8List rgbaBytes,
    required int imageWidth,
    required int imageHeight,
    int? bytesPerRow,
    bool isBgra = false,
    int targetGridSize = 16,
    bool hasFace = true,
    double faceConfidence = 0.92,
    double cropLeftRatio = 0.20,
    double cropTopRatio = 0.15,
    double cropWidthRatio = 0.60,
    double cropHeightRatio = 0.70,
    double? aspectRatio,
    double eyeDistanceRatio = 0.36,
    double eyeToNoseRatio = 0.28,
    double noseToMouthRatio = 0.24,
    bool includeMultiScaleCandidates = false,
    String source = 'camera_native_rgba',
  }) {
    final safeStride =
        (bytesPerRow != null && bytesPerRow >= imageWidth * 4)
            ? bytesPerRow
            : imageWidth * 4;
    if (imageWidth <= 0 ||
        imageHeight <= 0 ||
        rgbaBytes.length < (imageHeight - 1) * safeStride + imageWidth * 4) {
      return FacialFrameSample(
        gridWidth: targetGridSize,
        gridHeight: targetGridSize,
        luminanceGrid: List<double>.filled(targetGridSize * targetGridSize, 0.0),
        hasFace: false,
        faceConfidence: 0.0,
        source: source,
      );
    }

    List<double> sampleCrop(double leftR, double topR, double widthR, double heightR) {
      final safeLeft = leftR.clamp(0.0, 0.95);
      final safeTop = topR.clamp(0.0, 0.95);
      final safeWidth = widthR.clamp(0.05, 1.0 - safeLeft);
      final safeHeight = heightR.clamp(0.05, 1.0 - safeTop);

      final roiX = (imageWidth * safeLeft).floor().clamp(0, imageWidth - 1);
      final roiY = (imageHeight * safeTop).floor().clamp(0, imageHeight - 1);
      final roiW = (imageWidth * safeWidth).floor().clamp(1, imageWidth - roiX);
      final roiH = (imageHeight * safeHeight).floor().clamp(1, imageHeight - roiY);

      final grid = List<double>.filled(targetGridSize * targetGridSize, 0.0);

      for (int gy = 0; gy < targetGridSize; gy++) {
        final yStart = roiY + ((gy * roiH) ~/ targetGridSize);
        final yEnd = (roiY + (((gy + 1) * roiH) ~/ targetGridSize)).clamp(yStart + 1, imageHeight);

        for (int gx = 0; gx < targetGridSize; gx++) {
          final xStart = roiX + ((gx * roiW) ~/ targetGridSize);
          final xEnd = (roiX + (((gx + 1) * roiW) ~/ targetGridSize)).clamp(xStart + 1, imageWidth);

          double sum = 0.0;
          int count = 0;
          for (int y = yStart; y < yEnd; y++) {
            final rowBase = y * safeStride;
            for (int x = xStart; x < xEnd; x++) {
              final offset = rowBase + x * 4;
              final r = isBgra ? rgbaBytes[offset + 2] : rgbaBytes[offset];
              final g = rgbaBytes[offset + 1];
              final b = isBgra ? rgbaBytes[offset] : rgbaBytes[offset + 2];
              sum += (0.299 * r) + (0.587 * g) + (0.114 * b);
              count++;
            }
          }
          grid[gy * targetGridSize + gx] = count > 0 ? sum / count : 0.0;
        }
      }
      return grid;
    }

    final primaryGrid = sampleCrop(cropLeftRatio, cropTopRatio, cropWidthRatio, cropHeightRatio);

    final candidates = <List<double>>[];
    if (includeMultiScaleCandidates && hasFace) {
      final centerX = cropLeftRatio + (cropWidthRatio / 2.0);
      final centerY = cropTopRatio + (cropHeightRatio / 2.0);
      for (final scale in const [0.90, 1.10]) {
        final scaledW = (cropWidthRatio * scale).clamp(0.08, 1.0);
        final scaledH = (cropHeightRatio * scale).clamp(0.08, 1.0);
        final scaledL = (centerX - scaledW / 2.0).clamp(0.0, 1.0 - scaledW);
        final scaledT = (centerY - scaledH / 2.0).clamp(0.0, 1.0 - scaledH);
        candidates.add(sampleCrop(scaledL, scaledT, scaledW, scaledH));
      }
    }

    final roiW = (imageWidth * cropWidthRatio).clamp(1.0, imageWidth.toDouble());
    final roiH = (imageHeight * cropHeightRatio).clamp(1.0, imageHeight.toDouble());
    final resolvedAspect = aspectRatio ?? (roiW / roiH).clamp(0.45, 1.35);

    return FacialFrameSample(
      gridWidth: targetGridSize,
      gridHeight: targetGridSize,
      luminanceGrid: primaryGrid,
      candidateLuminanceGrids: candidates,
      hasFace: hasFace,
      faceConfidence: faceConfidence,
      aspectRatio: resolvedAspect,
      eyeDistanceRatio: eyeDistanceRatio,
      eyeToNoseRatio: eyeToNoseRatio,
      noseToMouthRatio: noseToMouthRatio,
      source: source,
    );
  }
}

/// Contrato desacoplado de cámara biométrica para Web, Android/iOS y pruebas unitarias/widget.
abstract class FacialCameraAdapter {
  bool get isInitialized;
  Future<bool> requestCameraPermissionAndInit();
  RealFaceDetectionResult analyzeCurrentFrame();
  Future<FacialFrameSample?> captureBiometricSample();
  Widget buildPreviewWidget({Widget? fallback});
  void stop();
}
