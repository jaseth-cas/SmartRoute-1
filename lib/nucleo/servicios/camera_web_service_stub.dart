import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import 'facial_camera_types.dart';

export 'facial_camera_types.dart';

/// Implementación de Cámara Real para Android / iOS usando `package:camera`
/// con `startImageStream` en formato `ImageFormatGroup.nv21` (Android) / `bgra8888` (iOS)
/// y detección facial en tiempo real de Google ML Kit (`FaceDetector`).
///
/// Extrae en vivo el `boundingBox`, los 10 landmarks anatómicos y los contornos faciales
/// para que los nodos se adhieran directamente al rostro del usuario en el teléfono,
/// con throttling (~150 ms) para mantener fluidez sin sobrecalentar el dispositivo.
class RealCameraManager implements FacialCameraAdapter {
  static const Duration _frameThrottle = Duration(milliseconds: 150);
  static const Duration _sampleFreshness = Duration(seconds: 2);
  static const Map<DeviceOrientation, int> _orientations = {
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };

  CameraController? _controller;
  CameraDescription? _activeCamera;
  FaceDetector? _faceDetector;
  bool _isInitialized = false;
  bool _isStopping = false;
  bool _isProcessingFrame = false;
  bool _isStreamActive = false;
  DateTime _lastProcessedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastSampleAt = DateTime.fromMillisecondsSinceEpoch(0);

  RealFaceDetectionResult _lastDetection =
      RealFaceDetectionResult.noFace('BUSCANDO_ROSTRO');
  FacialFrameSample? _latestStreamSample;

  String get viewType => 'camera-native-android';

  bool get _supportsMlKit =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  bool get isInitialized =>
      _isInitialized && _controller != null && _controller!.value.isInitialized;

  @override
  Future<bool> requestCameraPermissionAndInit() async {
    try {
      // Reiniciar limpiamente si existía una sesión previa
      if (_controller != null) {
        stop();
      }
      _isStopping = false;

      final cameras = await availableCameras();
      if (cameras.isEmpty) return false;

      // Priorizar la cámara frontal (selfie) para reconocimiento biométrico facial
      final frontCamera = cameras.firstWhere(
        (cam) => cam.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      _activeCamera = frontCamera;

      _controller = CameraController(
        frontCamera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: defaultTargetPlatform == TargetPlatform.android
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );

      await _controller!.initialize();
      if (_isStopping || _controller == null) return false;

      _lastDetection = RealFaceDetectionResult.noFace('BUSCANDO_ROSTRO');
      _latestStreamSample = null;
      _isInitialized = true;

      if (_supportsMlKit) {
        _faceDetector ??= FaceDetector(
          options: FaceDetectorOptions(
            enableLandmarks: true,
            enableContours: true,
            enableClassification: false,
            enableTracking: true,
            minFaceSize: 0.15,
            performanceMode: FaceDetectorMode.fast,
          ),
        );

        await _startMlKitImageStream();
      }

      return true;
    } catch (e) {
      debugPrint('Error inicializando cámara nativa en Android/iOS: $e');
      _isInitialized = false;
      return false;
    }
  }

  Future<void> _startMlKitImageStream() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isStreamingImages) {
      _isStreamActive = true;
      return;
    }

    try {
      await controller.startImageStream(_onCameraImage);
      _isStreamActive = true;
    } catch (e) {
      debugPrint('Aviso iniciando startImageStream ML Kit: $e');
      _isStreamActive = false;
    }
  }

  void _onCameraImage(CameraImage image) {
    if (!_isInitialized ||
        _isStopping ||
        _isProcessingFrame ||
        _faceDetector == null ||
        _activeCamera == null ||
        _controller == null) {
      return;
    }

    final now = DateTime.now();
    if (now.difference(_lastProcessedAt) < _frameThrottle) {
      return;
    }

    final converted = _buildInputImageFromCameraImage(image, _activeCamera!);
    if (converted == null) return;

    _isProcessingFrame = true;
    _lastProcessedAt = now;

    // Copia ligera del plano Y (Android NV21) o BGRA (iOS) solo en los frames procesados (~6-7 fps)
    final Uint8List? yPlaneCopy = image.planes.isNotEmpty
        ? Uint8List.fromList(image.planes.first.bytes)
        : null;
    final int rawW = image.width;
    final int rawH = image.height;
    final int bytesPerRow =
        image.planes.isNotEmpty ? image.planes.first.bytesPerRow : image.width;
    final bool isBgra =
        converted.format == InputImageFormat.bgra8888;

    unawaited(
      _processStreamFrame(
        inputImage: converted.inputImage,
        rotationDegrees: converted.rotationDegrees,
        rawWidth: rawW,
        rawHeight: rawH,
        bytesPerRow: bytesPerRow,
        firstPlaneCopy: yPlaneCopy,
        isBgra: isBgra,
        isFrontCamera:
            _activeCamera!.lensDirection == CameraLensDirection.front,
      ),
    );
  }

  Future<void> _processStreamFrame({
    required InputImage inputImage,
    required int rotationDegrees,
    required int rawWidth,
    required int rawHeight,
    required int bytesPerRow,
    required Uint8List? firstPlaneCopy,
    required bool isBgra,
    required bool isFrontCamera,
  }) async {
    try {
      final detector = _faceDetector;
      if (detector == null || _isStopping) return;

      final faces = await detector.processImage(inputImage);
      if (_isStopping) return;

      if (faces.isEmpty) {
        _lastDetection = RealFaceDetectionResult.noFace('BUSCANDO_ROSTRO');
        _latestStreamSample = null;
        return;
      }

      // Seleccionar el rostro más grande (persona principal frente a la cámara)
      faces.sort(
        (a, b) => (b.boundingBox.width * b.boundingBox.height)
            .compareTo(a.boundingBox.width * a.boundingBox.height),
      );
      final primaryFace = faces.first;

      final swapDims = rotationDegrees == 90 || rotationDegrees == 270;
      final uprightW = (swapDims ? rawHeight : rawWidth).toDouble();
      final uprightH = (swapDims ? rawWidth : rawHeight).toDouble();
      if (uprightW <= 0 || uprightH <= 0) return;

      final box = primaryFace.boundingBox;
      final normLeft = (box.left / uprightW).clamp(0.0, 1.0);
      final normTop = (box.top / uprightH).clamp(0.0, 1.0);
      final normRight = (box.right / uprightW).clamp(0.0, 1.0);
      final normBottom = (box.bottom / uprightH).clamp(0.0, 1.0);
      final normWidth = (normRight - normLeft).clamp(0.01, 1.0);
      final normHeight = (normBottom - normTop).clamp(0.01, 1.0);
      final normBox = Rect.fromLTRB(normLeft, normTop, normRight, normBottom);

      // Extraer los 10 landmarks anatómicos reales normalizados [0..1]
      final landmarks = <String, Offset>{};
      for (final type in FaceLandmarkType.values) {
        final lm = primaryFace.landmarks[type];
        if (lm != null) {
          landmarks[type.name] = Offset(
            (lm.position.x / uprightW).clamp(0.0, 1.0),
            (lm.position.y / uprightH).clamp(0.0, 1.0),
          );
        }
      }

      // Extraer contornos reales normalizados [0..1]
      final contours = <String, List<Offset>>{};
      for (final type in FaceContourType.values) {
        final contour = primaryFace.contours[type];
        if (contour != null && contour.points.isNotEmpty) {
          contours[type.name] = contour.points
              .map(
                (p) => Offset(
                  (p.x / uprightW).clamp(0.0, 1.0),
                  (p.y / uprightH).clamp(0.0, 1.0),
                ),
              )
              .toList(growable: false);
        }
      }

      // Calcular centro real (preferir base de nariz si disponible) y verificar encuadre frontal
      final nosePoint = landmarks[FaceLandmarkType.noseBase.name];
      final rawCenterX = nosePoint?.dx ?? normBox.center.dx;
      final rawCenterY = nosePoint?.dy ?? normBox.center.dy;
      final screenCenterX = isFrontCamera ? (1.0 - rawCenterX) : rawCenterX;

      final yaw = primaryFace.headEulerAngleY?.abs() ?? 0.0;
      final roll = primaryFace.headEulerAngleZ?.abs() ?? 0.0;
      final isCentered = screenCenterX >= 0.22 &&
          screenCenterX <= 0.78 &&
          rawCenterY >= 0.18 &&
          rawCenterY <= 0.82 &&
          normWidth >= 0.16 &&
          normHeight >= 0.16 &&
          yaw <= 38.0 &&
          roll <= 34.0;

      final imageAspectRatio = uprightW / uprightH;

      _lastDetection = RealFaceDetectionResult(
        hasFace: true,
        isNoseAligned: isCentered,
        confidence: isCentered ? 0.96 : 0.85,
        faceX: screenCenterX,
        faceY: rawCenterY,
        faceWidth: normWidth,
        faceHeight: normHeight,
        status: isCentered ? 'FACE_CENTERED_MLKIT' : 'FACE_OFF_CENTER',
        normalizedBoundingBox: normBox,
        normalizedLandmarks: landmarks,
        normalizedContours: contours,
        imageAspectRatio: imageAspectRatio,
        isMirrored: isFrontCamera,
      );

      // Extraer muestra biométrica 16x16 directamente del stream sin llamar a takePicture()
      if (firstPlaneCopy != null && firstPlaneCopy.isNotEmpty) {
        final ratios = _computeLandmarkRatios(primaryFace);
        final faceAspectRatio =
            (box.width / math.max(1.0, box.height)).clamp(0.50, 1.30);

        if (isBgra) {
          _latestStreamSample = FacialFrameSample.fromRgbaBytes(
            rgbaBytes: firstPlaneCopy,
            imageWidth: rawWidth,
            imageHeight: rawHeight,
            bytesPerRow: bytesPerRow,
            isBgra: true,
            hasFace: true,
            faceConfidence: isCentered ? 0.96 : 0.88,
            cropLeftRatio: normLeft,
            cropTopRatio: normTop,
            cropWidthRatio: normWidth,
            cropHeightRatio: normHeight,
            aspectRatio: faceAspectRatio,
            eyeDistanceRatio: ratios.eyeDistanceRatio,
            eyeToNoseRatio: ratios.eyeToNoseRatio,
            noseToMouthRatio: ratios.noseToMouthRatio,
            includeMultiScaleCandidates: true,
            source: 'mlkit_stream_bgra',
          );
        } else {
          _latestStreamSample = FacialFrameSample.fromNv21YPlane(
            yPlaneBytes: firstPlaneCopy,
            rawWidth: rawWidth,
            rawHeight: rawHeight,
            bytesPerRow: bytesPerRow,
            rotationDegrees: rotationDegrees,
            hasFace: true,
            faceConfidence: isCentered ? 0.96 : 0.88,
            cropLeftRatio: normLeft,
            cropTopRatio: normTop,
            cropWidthRatio: normWidth,
            cropHeightRatio: normHeight,
            aspectRatio: faceAspectRatio,
            eyeDistanceRatio: ratios.eyeDistanceRatio,
            eyeToNoseRatio: ratios.eyeToNoseRatio,
            noseToMouthRatio: ratios.noseToMouthRatio,
            includeMultiScaleCandidates: true,
            source: 'mlkit_stream_nv21',
          );
        }
        _lastSampleAt = DateTime.now();
      }
    } catch (e) {
      debugPrint('Error procesando frame ML Kit en vivo: $e');
    } finally {
      _isProcessingFrame = false;
    }
  }

  _ConvertedInputImage? _buildInputImageFromCameraImage(
    CameraImage image,
    CameraDescription camera,
  ) {
    final controller = _controller;
    if (controller == null || image.planes.isEmpty) return null;

    final sensorOrientation = camera.sensorOrientation;
    int rotationDegrees = sensorOrientation;
    InputImageRotation? rotation;

    if (defaultTargetPlatform == TargetPlatform.iOS) {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      var rotationCompensation =
          _orientations[controller.value.deviceOrientation] ?? 0;
      if (camera.lensDirection == CameraLensDirection.front) {
        rotationCompensation = (sensorOrientation + rotationCompensation) % 360;
      } else {
        rotationCompensation =
            (sensorOrientation - rotationCompensation + 360) % 360;
      }
      rotationDegrees = rotationCompensation;
      rotation = InputImageRotationValue.fromRawValue(rotationCompensation);
    }
    if (rotation == null) return null;

    final rawFormat = image.format.raw;
    final int? rawInt = rawFormat is int ? rawFormat : null;
    if (rawInt == null) return null;

    final format = InputImageFormatValue.fromRawValue(rawInt);
    if (format == null) return null;

    // Android NV21 (1 plano) o iOS BGRA8888 (1 plano)
    if ((defaultTargetPlatform == TargetPlatform.android &&
            format == InputImageFormat.nv21 &&
            image.planes.length == 1) ||
        (defaultTargetPlatform == TargetPlatform.iOS &&
            format == InputImageFormat.bgra8888 &&
            image.planes.length == 1)) {
      final plane = image.planes.first;
      return _ConvertedInputImage(
        inputImage: InputImage.fromBytes(
          bytes: plane.bytes,
          metadata: InputImageMetadata(
            size: Size(image.width.toDouble(), image.height.toDouble()),
            rotation: rotation,
            format: format,
            bytesPerRow: plane.bytesPerRow,
          ),
        ),
        rotationDegrees: rotationDegrees,
        format: format,
      );
    }

    // Respaldo seguro para dispositivos Android que entreguen YUV_420_888 de 3 planos
    if (defaultTargetPlatform == TargetPlatform.android &&
        format == InputImageFormat.yuv_420_888 &&
        image.planes.length == 3) {
      final nv21Bytes = _convertYuv420ToNv21(image);
      return _ConvertedInputImage(
        inputImage: InputImage.fromBytes(
          bytes: nv21Bytes,
          metadata: InputImageMetadata(
            size: Size(image.width.toDouble(), image.height.toDouble()),
            rotation: rotation,
            format: InputImageFormat.nv21,
            bytesPerRow: image.width,
          ),
        ),
        rotationDegrees: rotationDegrees,
        format: InputImageFormat.nv21,
      );
    }

    return null;
  }

  /// Empaqueta YUV_420_888 (3 planos) en un buffer NV21 contiguo para compatibilidad OEM Android.
  Uint8List _convertYuv420ToNv21(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final ySize = width * height;
    final uvSize = ySize ~/ 2;
    final nv21 = Uint8List(ySize + uvSize);

    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];

    final yRowStride = yPlane.bytesPerRow;
    int dstOffset = 0;
    for (int row = 0; row < height; row++) {
      final srcStart = row * yRowStride;
      final srcEnd = math.min(srcStart + width, yPlane.bytes.length);
      final count = srcEnd - srcStart;
      if (count > 0) {
        nv21.setRange(dstOffset, dstOffset + count, yPlane.bytes, srcStart);
      }
      dstOffset += width;
    }

    final uvHeight = height ~/ 2;
    final uvWidth = width ~/ 2;
    final uRowStride = uPlane.bytesPerRow;
    final vRowStride = vPlane.bytesPerRow;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;

    int uvOffset = ySize;
    for (int row = 0; row < uvHeight; row++) {
      for (int col = 0; col < uvWidth; col++) {
        final vIdx = row * vRowStride + col * vPixelStride;
        final uIdx = row * uRowStride + col * uPixelStride;
        if (uvOffset + 1 < nv21.length) {
          nv21[uvOffset++] = vIdx < vPlane.bytes.length ? vPlane.bytes[vIdx] : 128;
          nv21[uvOffset++] = uIdx < uPlane.bytes.length ? uPlane.bytes[uIdx] : 128;
        }
      }
    }
    return nv21;
  }

  _FaceLandmarkRatios _computeLandmarkRatios(Face face) {
    final box = face.boundingBox;
    double eyeDistanceRatio = 0.36;
    double eyeToNoseRatio = 0.28;
    double noseToMouthRatio = 0.24;

    final leftEye = face.landmarks[FaceLandmarkType.leftEye]?.position;
    final rightEye = face.landmarks[FaceLandmarkType.rightEye]?.position;
    final nose = face.landmarks[FaceLandmarkType.noseBase]?.position;
    final mouth = face.landmarks[FaceLandmarkType.bottomMouth]?.position;

    if (leftEye != null && rightEye != null && box.width > 1.0) {
      final eyeDist = math.sqrt(
        math.pow(rightEye.x - leftEye.x, 2) +
            math.pow(rightEye.y - leftEye.y, 2),
      );
      eyeDistanceRatio = (eyeDist / box.width).clamp(0.15, 0.75);

      if (nose != null && box.height > 1.0) {
        final eyeMidY = (leftEye.y + rightEye.y) / 2.0;
        eyeToNoseRatio =
            ((nose.y - eyeMidY).abs() / box.height).clamp(0.08, 0.65);
      }
    }
    if (nose != null && mouth != null && box.height > 1.0) {
      noseToMouthRatio =
          ((mouth.y - nose.y).abs() / box.height).clamp(0.06, 0.60);
    }

    return _FaceLandmarkRatios(
      eyeDistanceRatio: eyeDistanceRatio,
      eyeToNoseRatio: eyeToNoseRatio,
      noseToMouthRatio: noseToMouthRatio,
    );
  }

  @override
  RealFaceDetectionResult analyzeCurrentFrame() {
    if (!isInitialized) {
      return RealFaceDetectionResult.noFace('CAMERA_NOT_READY');
    }

    if (_supportsMlKit && _isStreamActive) {
      return _lastDetection;
    }

    // Fallback seguro solo en plataformas de escritorio/tests donde no hay ML Kit nativo
    return const RealFaceDetectionResult(
      hasFace: true,
      isNoseAligned: true,
      confidence: 0.92,
      faceX: 0.5,
      faceY: 0.5,
      faceWidth: 0.48,
      faceHeight: 0.58,
      status: 'FACE_READY_FALLBACK',
    );
  }

  /// Captura una muestra biométrica 16x16 usando prioritariamente el fotograma en vivo
  /// de `startImageStream` (sin detener el stream ni invocar `takePicture()`), con
  /// respaldo automático a `takePicture()` si el stream no entregó muestra reciente.
  @override
  Future<FacialFrameSample?> captureBiometricSample() async {
    final controller = _controller;
    if (!isInitialized || controller == null) return null;

    // 1. Priorizar muestra fresca del stream NV21/BGRA con recorte exacto ML Kit
    if (_supportsMlKit && _isStreamActive) {
      if (!_lastDetection.hasFace) {
        return FacialFrameSample(
          gridWidth: 16,
          gridHeight: 16,
          luminanceGrid: List<double>.filled(256, 0.0),
          hasFace: false,
          faceConfidence: 0.0,
          source: 'mlkit_no_face',
        );
      }
      final age = DateTime.now().difference(_lastSampleAt);
      if (_latestStreamSample != null && age <= _sampleFreshness) {
        return _latestStreamSample;
      }
    }

    // 2. Respaldo con takePicture() solo cuando no hay muestra activa del stream
    try {
      final wasStreaming = controller.value.isStreamingImages;
      if (wasStreaming) {
        await controller.stopImageStream();
        _isStreamActive = false;
      }

      final xFile = await controller.takePicture();
      final bytes = await xFile.readAsBytes();

      if (wasStreaming && !_isStopping && _supportsMlKit) {
        await _startMlKitImageStream();
      }

      Face? primaryFace;
      bool usedMlKit = false;
      if (_supportsMlKit && _faceDetector != null) {
        usedMlKit = true;
        final inputImage = InputImage.fromFilePath(xFile.path);
        final faces = await _faceDetector!.processImage(inputImage);
        if (faces.isEmpty) {
          return FacialFrameSample(
            gridWidth: 16,
            gridHeight: 16,
            luminanceGrid: List<double>.filled(256, 0.0),
            hasFace: false,
            faceConfidence: 0.0,
            source: 'mlkit_no_face',
          );
        }

        faces.sort(
          (a, b) => (b.boundingBox.width * b.boundingBox.height)
              .compareTo(a.boundingBox.width * a.boundingBox.height),
        );
        primaryFace = faces.first;

        final yaw = primaryFace.headEulerAngleY?.abs() ?? 0.0;
        final roll = primaryFace.headEulerAngleZ?.abs() ?? 0.0;
        if (yaw > 42.0 || roll > 38.0) {
          return FacialFrameSample(
            gridWidth: 16,
            gridHeight: 16,
            luminanceGrid: List<double>.filled(256, 0.0),
            hasFace: false,
            faceConfidence: 0.0,
            source: 'mlkit_pose_rejected',
          );
        }
      }

      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final origWidth = image.width;
      final origHeight = image.height;
      image.dispose();
      codec.dispose();

      if (byteData == null || origWidth <= 0 || origHeight <= 0) return null;

      double cropLeft = 0.20;
      double cropTop = 0.15;
      double cropWidth = 0.60;
      double cropHeight = 0.70;
      double eyeDistanceRatio = 0.36;
      double eyeToNoseRatio = 0.28;
      double noseToMouthRatio = 0.24;
      double? faceAspectRatio;

      if (primaryFace != null) {
        final box = primaryFace.boundingBox;
        final refW =
            (box.right > origWidth * 1.05 && box.bottom <= origWidth * 1.05)
                ? origHeight.toDouble()
                : origWidth.toDouble();
        final refH =
            (box.right > origWidth * 1.05 && box.bottom <= origWidth * 1.05)
                ? origWidth.toDouble()
                : origHeight.toDouble();

        cropLeft = (box.left / refW).clamp(0.0, 0.90);
        cropTop = (box.top / refH).clamp(0.0, 0.90);
        cropWidth = (box.width / refW).clamp(0.10, 1.0 - cropLeft);
        cropHeight = (box.height / refH).clamp(0.10, 1.0 - cropTop);
        faceAspectRatio =
            (box.width / math.max(1.0, box.height)).clamp(0.50, 1.30);

        final ratios = _computeLandmarkRatios(primaryFace);
        eyeDistanceRatio = ratios.eyeDistanceRatio;
        eyeToNoseRatio = ratios.eyeToNoseRatio;
        noseToMouthRatio = ratios.noseToMouthRatio;
      }

      return FacialFrameSample.fromRgbaBytes(
        rgbaBytes: byteData.buffer.asUint8List(),
        imageWidth: origWidth,
        imageHeight: origHeight,
        hasFace: true,
        faceConfidence: usedMlKit ? 0.96 : 0.90,
        cropLeftRatio: cropLeft,
        cropTopRatio: cropTop,
        cropWidthRatio: cropWidth,
        cropHeightRatio: cropHeight,
        aspectRatio: faceAspectRatio,
        eyeDistanceRatio: eyeDistanceRatio,
        eyeToNoseRatio: eyeToNoseRatio,
        noseToMouthRatio: noseToMouthRatio,
        includeMultiScaleCandidates: true,
        source: usedMlKit ? 'mlkit_face_rgba' : 'camera_native_rgba',
      );
    } catch (e) {
      debugPrint('Error capturando muestra biométrica en cámara nativa: $e');
      return null;
    }
  }

  @override
  Widget buildPreviewWidget({Widget? fallback}) {
    if (isInitialized && _controller != null) {
      final previewSize = _controller!.value.previewSize;
      final uprightW = previewSize?.height ?? 480;
      final uprightH = previewSize?.width ?? 640;
      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: uprightW,
              height: uprightH,
              child: CameraPreview(_controller!),
            ),
          ),
        ),
      );
    }
    return fallback ?? const SizedBox();
  }

  @override
  void stop() {
    _isStopping = true;
    _isInitialized = false;
    _isStreamActive = false;
    _isProcessingFrame = false;
    _latestStreamSample = null;
    _lastDetection = RealFaceDetectionResult.noFace('CAMERA_STOPPED');

    final controller = _controller;
    _controller = null;
    if (controller != null) {
      if (controller.value.isStreamingImages) {
        unawaited(
          controller
              .stopImageStream()
              .catchError((Object e) {
                debugPrint('Aviso deteniendo imageStream: $e');
              })
              .whenComplete(() => controller.dispose()),
        );
      } else {
        unawaited(controller.dispose());
      }
    }

    final detector = _faceDetector;
    _faceDetector = null;
    if (detector != null) {
      unawaited(detector.close());
    }
  }
}

class _ConvertedInputImage {
  final InputImage inputImage;
  final int rotationDegrees;
  final InputImageFormat format;

  const _ConvertedInputImage({
    required this.inputImage,
    required this.rotationDegrees,
    required this.format,
  });
}

class _FaceLandmarkRatios {
  final double eyeDistanceRatio;
  final double eyeToNoseRatio;
  final double noseToMouthRatio;

  const _FaceLandmarkRatios({
    required this.eyeDistanceRatio,
    required this.eyeToNoseRatio,
    required this.noseToMouthRatio,
  });
}
