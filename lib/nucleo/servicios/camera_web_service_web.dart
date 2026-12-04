import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'facial_camera_types.dart';

export 'facial_camera_types.dart';

@JS('__smartroute_analyze_face')
external JSObject? _jsAnalyzeFace(web.HTMLVideoElement? video);

@JS('__smartroute_capture_face_sample')
external JSString? _jsCaptureFaceSample(web.HTMLVideoElement? video);

extension type _JSAnalysisResult(JSObject _) implements JSObject {
  external bool? get hasFace;
  external bool? get isNoseAligned;
  external num? get confidence;
  external num? get faceX;
  external num? get faceY;
  external num? get faceWidth;
  external num? get faceHeight;
  external num? get imageAspectRatio;
  external num? get boxLeft;
  external num? get boxTop;
  external num? get boxRight;
  external num? get boxBottom;
  external String? get geometryJson;
  external String? get status;
}

/// Gestor real de Cámara Web para Flutter Web usando package:web y HTML5 MediaDevices.
/// Dispara el diálogo nativo del navegador solicitando permisos de cámara y permite
/// extraer muestras compactas de luminancia facial (16x16) desde BlazeFace/Canvas.
class RealCameraManager implements FacialCameraAdapter {
  static int _viewIdCounter = 0;
  static final Set<web.MediaStream> _activeStreams = <web.MediaStream>{};
  web.HTMLVideoElement? _videoElement;
  web.MediaStream? _mediaStream;
  String? _viewType;
  bool _isInitialized = false;
  bool _stopRequested = false;

  String get viewType => _viewType ?? 'camera-video-view';

  @override
  bool get isInitialized => _isInitialized;

  static void _stopStreamTracks(web.MediaStream? stream) {
    if (stream == null) return;
    try {
      final tracks = stream.getTracks().toDart;
      for (final track in tracks) {
        try {
          track.enabled = false;
          track.stop();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Detiene cualquier stream de cámara web activo en la pestaña actual.
  static void stopAllActiveStreams() {
    for (final s in _activeStreams.toList()) {
      _stopStreamTracks(s);
    }
    _activeStreams.clear();
  }

  @override
  Future<bool> requestCameraPermissionAndInit() async {
    try {
      // Cerrar cualquier sesión previa antes de abrir una nueva
      stop();
      _stopRequested = false;

      final mediaDevices = web.window.navigator.mediaDevices;

      web.MediaStream? stream;
      try {
        final videoConstraints = {
          'width': {'ideal': 1280, 'min': 320}.jsify(),
          'height': {'ideal': 720, 'min': 240}.jsify(),
          'frameRate': {'ideal': 30, 'min': 15}.jsify(),
          'facingMode': 'user'.toJS,
        }.jsify();

        final constraints = web.MediaStreamConstraints(
          video: videoConstraints!,
          audio: false.toJS,
        );
        final streamPromise = mediaDevices.getUserMedia(constraints);
        stream = await streamPromise.toDart;
      } catch (constraintErr) {
        debugPrint('Aviso restricciones ideales de cámara web: $constraintErr');
        final fallbackConstraints = web.MediaStreamConstraints(
          video: true.toJS,
          audio: false.toJS,
        );
        final streamPromise = mediaDevices.getUserMedia(fallbackConstraints);
        stream = await streamPromise.toDart;
      }

      // Si el usuario salió del panel mientras esperaba permisos/hardware, apagar de inmediato
      if (_stopRequested) {
        _stopStreamTracks(stream);
        return false;
      }

      _mediaStream = stream;
      _activeStreams.add(stream);

      _viewIdCounter++;
      _viewType = 'real-camera-view-$_viewIdCounter';

      _videoElement = web.HTMLVideoElement()
        ..autoplay = true
        ..muted = true;

      _videoElement!.setAttribute('playsinline', 'true');
      _videoElement!.style.width = '100%';
      _videoElement!.style.height = '100%';
      _videoElement!.style.objectFit = 'cover';
      _videoElement!.style.transform = 'scaleX(-1)';
      _videoElement!.srcObject = stream;

      ui_web.platformViewRegistry.registerViewFactory(
        _viewType!,
        (int viewId) => _videoElement!,
      );

      _isInitialized = true;
      return true;
    } catch (e) {
      debugPrint('Permiso de cámara denegado o error de hardware: $e');
      _isInitialized = false;
      return false;
    }
  }

  /// Analiza los fotogramas del video en tiempo real para determinar si hay un rostro real.
  @override
  RealFaceDetectionResult analyzeCurrentFrame() {
    if (!_isInitialized || _videoElement == null) {
      return RealFaceDetectionResult.noFace('CÁMARA_NO_INICIALIZADA');
    }

    try {
      final rawJs = _jsAnalyzeFace(_videoElement);
      if (rawJs == null) {
        return RealFaceDetectionResult.noFace('DETECTOR_NO_DISPONIBLE');
      }

      final res = _JSAnalysisResult(rawJs);
      final hasFace = res.hasFace ?? false;
      final isNose = res.isNoseAligned ?? false;
      final conf = (res.confidence ?? 0.0).toDouble();
      final fx = (res.faceX ?? 0.5).toDouble();
      final fy = (res.faceY ?? 0.5).toDouble();
      final fw = (res.faceWidth ?? 0.45).toDouble();
      final fh = (res.faceHeight ?? 0.55).toDouble();
      final st = res.status ?? 'UNKNOWN';

      final vW = _videoElement?.videoWidth ?? 0;
      final vH = _videoElement?.videoHeight ?? 0;
      final fallbackAspect = (vW > 0 && vH > 0) ? (vW / vH) : (4.0 / 3.0);
      final imageAspect =
          (res.imageAspectRatio?.toDouble() ?? fallbackAspect).clamp(0.35, 2.5);

      Rect? normBox;
      if (hasFace &&
          res.boxLeft != null &&
          res.boxTop != null &&
          res.boxRight != null &&
          res.boxBottom != null) {
        final l = res.boxLeft!.toDouble().clamp(0.0, 1.0);
        final t = res.boxTop!.toDouble().clamp(0.0, 1.0);
        final r = res.boxRight!.toDouble().clamp(0.0, 1.0);
        final b = res.boxBottom!.toDouble().clamp(0.0, 1.0);
        if (r > l && b > t) {
          normBox = Rect.fromLTRB(l, t, r, b);
        }
      }

      final landmarks = <String, Offset>{};
      final contours = <String, List<Offset>>{};
      final geomRaw = res.geometryJson;
      if (hasFace && geomRaw != null && geomRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(geomRaw);
          if (decoded is Map<String, dynamic>) {
            final rawLm = decoded['landmarks'];
            if (rawLm is Map) {
              rawLm.forEach((key, val) {
                if (val is List && val.length >= 2) {
                  final dx = (val[0] as num?)?.toDouble();
                  final dy = (val[1] as num?)?.toDouble();
                  if (dx != null && dy != null) {
                    landmarks[key.toString()] = Offset(
                      dx.clamp(0.0, 1.0),
                      dy.clamp(0.0, 1.0),
                    );
                  }
                }
              });
            }
            final rawContours = decoded['contours'];
            if (rawContours is Map) {
              rawContours.forEach((key, val) {
                if (val is List) {
                  final pts = <Offset>[];
                  for (final pt in val) {
                    if (pt is List && pt.length >= 2) {
                      final dx = (pt[0] as num?)?.toDouble();
                      final dy = (pt[1] as num?)?.toDouble();
                      if (dx != null && dy != null) {
                        pts.add(Offset(dx.clamp(0.0, 1.0), dy.clamp(0.0, 1.0)));
                      }
                    }
                  }
                  if (pts.isNotEmpty) {
                    contours[key.toString()] = pts;
                  }
                }
              });
            }
          }
        } catch (parseErr) {
          debugPrint('Aviso parseando geometría facial Web: $parseErr');
        }
      }

      return RealFaceDetectionResult(
        hasFace: hasFace,
        isNoseAligned: isNose,
        confidence: conf,
        faceX: fx,
        faceY: fy,
        faceWidth: fw,
        faceHeight: fh,
        status: st,
        normalizedBoundingBox: normBox,
        normalizedLandmarks: landmarks,
        normalizedContours: contours,
        imageAspectRatio: imageAspect,
        isMirrored: true,
      );
    } catch (e) {
      return RealFaceDetectionResult.noFace('ERROR_ANALISIS: $e');
    }
  }

  /// Captura un fotograma real del `<video>` web y extrae una matriz 16x16 de luminancia facial.
  @override
  Future<FacialFrameSample?> captureBiometricSample() async {
    if (!_isInitialized || _videoElement == null) return null;

    try {
      final rawJson = _jsCaptureFaceSample(_videoElement)?.toDart;
      if (rawJson == null || rawJson.isEmpty) return null;

      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;

      final rawLum = decoded['luminance'];
      if (rawLum is! List || rawLum.isEmpty) return null;

      final luminance = rawLum
          .map((e) => (e is num) ? e.toDouble() : double.tryParse(e.toString()) ?? 0.0)
          .toList(growable: false);

      return FacialFrameSample(
        gridWidth: (decoded['gridWidth'] as num?)?.toInt() ?? 16,
        gridHeight: (decoded['gridHeight'] as num?)?.toInt() ?? 16,
        luminanceGrid: luminance,
        hasFace: decoded['hasFace'] == true,
        faceConfidence: (decoded['confidence'] as num?)?.toDouble() ?? 0.0,
        aspectRatio: (decoded['aspectRatio'] as num?)?.toDouble() ?? 0.82,
        eyeDistanceRatio: (decoded['eyeDistanceRatio'] as num?)?.toDouble() ?? 0.36,
        eyeToNoseRatio: (decoded['eyeToNoseRatio'] as num?)?.toDouble() ?? 0.28,
        noseToMouthRatio: (decoded['noseToMouthRatio'] as num?)?.toDouble() ?? 0.24,
        source: decoded['source']?.toString() ?? 'blazeface_canvas',
      );
    } catch (e) {
      debugPrint('Error capturando muestra biométrica en Web: $e');
      return null;
    }
  }

  @override
  Widget buildPreviewWidget({Widget? fallback}) {
    if (!_isInitialized || _viewType == null) {
      return fallback ?? const SizedBox();
    }
    return HtmlElementView(viewType: _viewType!);
  }

  @override
  void stop() {
    _stopRequested = true;
    _isInitialized = false;
    try {
      _stopStreamTracks(_mediaStream);
      stopAllActiveStreams();
      if (_videoElement != null) {
        try {
          _videoElement!.pause();
          _videoElement!.srcObject = null;
          _videoElement!.load();
          _videoElement!.remove();
        } catch (_) {}
      }
      _videoElement = null;
      _mediaStream = null;
    } catch (e) {
      debugPrint('Aviso deteniendo cámara web: $e');
    }
  }
}
