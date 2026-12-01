import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_camera_types.dart';
import 'package:smartroute_flutter/nucleo/servicios/student_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';

/// Descriptor biométrico facial compacto y normalizado (sin imágenes crudas).
class FacialDescriptor {
  final int version;
  final List<double> vector;
  final String hash;
  final double quality;
  final double brightness;
  final double contrast;
  final String source;

  const FacialDescriptor({
    this.version = 1,
    required this.vector,
    required this.hash,
    required this.quality,
    required this.brightness,
    required this.contrast,
    this.source = 'camera_frame',
  });

  int get dimensions => vector.length;

  Map<String, dynamic> toJson() {
    return {
      'version': version,
      'dimensions': vector.length,
      'vector': vector,
      'hash': hash,
      'quality': double.parse(quality.toStringAsFixed(3)),
      'brightness': double.parse(brightness.toStringAsFixed(2)),
      'contrast': double.parse(contrast.toStringAsFixed(2)),
      'source': source,
    };
  }

  static FacialDescriptor? tryFromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return null;
    final rawVector = json['vector'];
    if (rawVector is! List || rawVector.isEmpty) return null;

    final parsedVector = <double>[];
    for (final item in rawVector) {
      final value = item is num ? item.toDouble() : double.tryParse(item.toString());
      if (value == null || !value.isFinite) return null;
      parsedVector.add(value);
    }

    if (parsedVector.isEmpty) return null;

    return FacialDescriptor(
      version: (json['version'] as num?)?.toInt() ?? 1,
      vector: parsedVector,
      hash: json['hash']?.toString() ?? '',
      quality: (json['quality'] as num?)?.toDouble() ?? 0.85,
      brightness: (json['brightness'] as num?)?.toDouble() ?? 128.0,
      contrast: (json['contrast'] as num?)?.toDouble() ?? 32.0,
      source: json['source']?.toString() ?? 'camera_frame',
    );
  }
}

/// Resultado de la extracción de descriptor desde una captura de cámara.
class FacialDescriptorExtractionResult {
  final FacialDescriptor? descriptor;
  final bool isUsable;
  final bool isLowLight;
  final double brightness;
  final double contrast;
  final String? issueMessage;

  const FacialDescriptorExtractionResult({
    this.descriptor,
    required this.isUsable,
    this.isLowLight = false,
    required this.brightness,
    required this.contrast,
    this.issueMessage,
  });
}

/// Estado biométrico persistido en Supabase para un estudiante.
class StudentBiometricStatus {
  final int estudianteId;
  final bool active;
  final bool consentGranted;
  final DateTime? registeredAt;
  final FacialDescriptor? descriptor;

  const StudentBiometricStatus({
    required this.estudianteId,
    required this.active,
    required this.consentGranted,
    this.registeredAt,
    this.descriptor,
  });

  bool get isReadyForVerification => active && descriptor != null && descriptor!.vector.isNotEmpty;
}

enum FacialVerificationStatus {
  approved,
  mismatch,
  lowLight,
  noFaceDetected,
  notEnrolled,
  error,
}

/// Resultado real de verificación facial comparando captura en vivo vs descriptor de Supabase.
class FacialVerificationResult {
  final FacialVerificationStatus status;
  final double similarity;
  final double threshold;
  final String message;
  final bool recommendsManualFallback;
  final FacialDescriptor? extractedDescriptor;
  final DateTime? registeredAt;

  const FacialVerificationResult({
    required this.status,
    required this.similarity,
    required this.threshold,
    required this.message,
    this.recommendsManualFallback = false,
    this.extractedDescriptor,
    this.registeredAt,
  });

  bool get isApproved => status == FacialVerificationStatus.approved;
}

/// Servicio real de biometría facial determinística conectado a PostgreSQL / Supabase.
/// Extrae un descriptor numérico compacto de 36 dimensiones (L2-normalizado + firma SHA-256),
/// lo persiste en `public.estudiantes_pasajeros` y verifica rostros en ruta con umbral explícito.
class FacialBiometricService {
  static const double defaultApprovalThreshold = 0.78;
  static const double minLuminance = 30.0;
  static const double maxLuminance = 242.0;
  static const double minContrast = 8.0;

  static const String _biometricColumns =
      'id, nombre, padre_nombre, padre_telefono, padre_id, colegio, '
      'direccion_recogida, autobus_codigo, orden, cuota_mensual, estado_pago, '
      'latitud_recogida, longitud_recogida, biometria_facial_activa, '
      'descriptor_facial, biometria_registrada_en, biometria_consentimiento_tutor';

  final SupabaseClient? _injectedClient;

  FacialBiometricService({SupabaseClient? supabaseClient})
      : _injectedClient = supabaseClient;

  SupabaseClient get _supabase => _injectedClient ?? SupabaseConfig.client;

  /// Extrae un descriptor facial determinístico (36-D L2-normalizado) a partir de una muestra de cámara.
  /// Valida presencia de rostro e iluminación para detectar condiciones deficientes.
  FacialDescriptorExtractionResult extractDescriptorFromFrame(
    FacialFrameSample sample,
  ) {
    final expectedLen = sample.gridWidth * sample.gridHeight;
    if (!sample.hasFace ||
        sample.gridWidth < 4 ||
        sample.gridHeight < 4 ||
        sample.luminanceGrid.length < expectedLen) {
      return const FacialDescriptorExtractionResult(
        isUsable: false,
        isLowLight: false,
        brightness: 0.0,
        contrast: 0.0,
        issueMessage: 'No se detectó un rostro válido en el encuadre de la cámara.',
      );
    }

    final grid = _resampleTo16x16(
      sample.luminanceGrid,
      sample.gridWidth,
      sample.gridHeight,
    );

    // 1. Estadísticas globales de iluminación y contraste
    double sum = 0.0;
    for (final v in grid) {
      sum += v;
    }
    final mean = sum / grid.length;

    double varianceSum = 0.0;
    for (final v in grid) {
      final diff = v - mean;
      varianceSum += diff * diff;
    }
    final stdDev = math.sqrt(varianceSum / grid.length);

    if (mean < minLuminance || mean > maxLuminance || stdDev < minContrast) {
      final reason = mean < minLuminance
          ? 'Iluminación insuficiente (brillo ${mean.toStringAsFixed(0)}/255). Mejore la luz o use check-in manual.'
          : mean > maxLuminance
              ? 'Exceso de contraluz/sobreexposición. Ajuste el ángulo o use check-in manual.'
              : 'Contraste demasiado bajo en la captura. Limpie el lente o use check-in manual.';
      return FacialDescriptorExtractionResult(
        isUsable: false,
        isLowLight: true,
        brightness: mean,
        contrast: stdDev,
        issueMessage: reason,
      );
    }

    final features = <double>[];
    final safeStd = stdDev < 1.0 ? 1.0 : stdDev;

    // 2. Bloque A (16 dims): Luminancia regional normalizada (4x4 celdas) -> invariante a brillo/contraste global
    for (int cy = 0; cy < 4; cy++) {
      for (int cx = 0; cx < 4; cx++) {
        double cellSum = 0.0;
        for (int dy = 0; dy < 4; dy++) {
          for (int dx = 0; dx < 4; dx++) {
            final idx = (cy * 4 + dy) * 16 + (cx * 4 + dx);
            cellSum += grid[idx];
          }
        }
        final cellMean = cellSum / 16.0;
        features.add((cellMean - mean) / safeStd);
      }
    }

    // 3. Bloque B (16 dims): Energía de gradiente estructural por celda 4x4 (bordes de ojos, nariz, boca)
    final gradCells = List<double>.filled(16, 0.0);
    double gradSum = 0.0;
    for (int cy = 0; cy < 4; cy++) {
      for (int cx = 0; cx < 4; cx++) {
        double cellGrad = 0.0;
        for (int dy = 0; dy < 4; dy++) {
          final y = cy * 4 + dy;
          final yPrev = math.max(0, y - 1);
          final yNext = math.min(15, y + 1);
          for (int dx = 0; dx < 4; dx++) {
            final x = cx * 4 + dx;
            final xPrev = math.max(0, x - 1);
            final xNext = math.min(15, x + 1);
            final gx = grid[y * 16 + xNext] - grid[y * 16 + xPrev];
            final gy = grid[yNext * 16 + x] - grid[yPrev * 16 + x];
            cellGrad += math.sqrt(gx * gx + gy * gy);
          }
        }
        final avgGrad = cellGrad / 16.0;
        gradCells[cy * 4 + cx] = avgGrad;
        gradSum += avgGrad;
      }
    }
    final gradMean = gradSum / 16.0;
    double gradVar = 0.0;
    for (final g in gradCells) {
      final d = g - gradMean;
      gradVar += d * d;
    }
    final gradStd = math.max(1.0, math.sqrt(gradVar / 16.0));
    for (final g in gradCells) {
      features.add((g - gradMean) / gradStd);
    }

    // 4. Bloque C (4 dims): Simetría bilateral y proporciones craneofaciales
    double symmetryDiff = 0.0;
    for (int y = 0; y < 16; y++) {
      for (int x = 0; x < 8; x++) {
        final left = grid[y * 16 + x];
        final right = grid[y * 16 + (15 - x)];
        symmetryDiff += (left - right).abs();
      }
    }
    final symmetryScore = (1.0 - (symmetryDiff / (128.0 * safeStd * 2.5))).clamp(-1.0, 1.0);

    double upperSum = 0.0;
    double lowerSum = 0.0;
    for (int y = 0; y < 8; y++) {
      for (int x = 0; x < 16; x++) {
        upperSum += grid[y * 16 + x];
        lowerSum += grid[(y + 8) * 16 + x];
      }
    }
    final upperLowerRatio = ((upperSum - lowerSum) / (128.0 * safeStd)).clamp(-2.0, 2.0);
    final aspectFeature = ((sample.aspectRatio - 0.82) * 2.0).clamp(-1.5, 1.5);
    final landmarkComposite =
        (((sample.eyeDistanceRatio * 1.4) + sample.eyeToNoseRatio - sample.noseToMouthRatio) -
                0.55)
            .clamp(-1.5, 1.5);

    features.addAll([
      symmetryScore,
      upperLowerRatio,
      aspectFeature,
      landmarkComposite,
    ]);

    // 5. Normalización L2 para comparación coseno/euclidiana estable
    double normSq = 0.0;
    for (final f in features) {
      normSq += f * f;
    }
    final norm = math.sqrt(normSq);
    if (norm < 1e-6) {
      return FacialDescriptorExtractionResult(
        isUsable: false,
        isLowLight: true,
        brightness: mean,
        contrast: stdDev,
        issueMessage: 'Captura uniforme sin rasgos faciales distinguibles.',
      );
    }

    final normalizedVector = features
        .map((f) => double.parse((f / norm).toStringAsFixed(4)))
        .toList(growable: false);

    final quality = _computeQualityScore(
      brightness: mean,
      contrast: stdDev,
      faceConfidence: sample.faceConfidence,
    );
    final hash = _computeDescriptorHash(normalizedVector);

    return FacialDescriptorExtractionResult(
      descriptor: FacialDescriptor(
        version: 1,
        vector: normalizedVector,
        hash: hash,
        quality: quality,
        brightness: mean,
        contrast: stdDev,
        source: sample.source,
      ),
      isUsable: true,
      isLowLight: false,
      brightness: mean,
      contrast: stdDev,
    );
  }

  /// Conveniencia para extraer descriptor directamente desde bytes RGBA de cámara nativa.
  FacialDescriptorExtractionResult extractDescriptorFromRgbaBytes({
    required Uint8List rgbaBytes,
    required int width,
    required int height,
    bool hasFace = true,
    double faceConfidence = 0.92,
  }) {
    final sample = FacialFrameSample.fromRgbaBytes(
      rgbaBytes: rgbaBytes,
      imageWidth: width,
      imageHeight: height,
      hasFace: hasFace,
      faceConfidence: faceConfidence,
    );
    return extractDescriptorFromFrame(sample);
  }

  /// Calcula la similitud normalizada [0.0..1.0] entre dos descriptores faciales
  /// combinando similitud coseno (75%) y proximidad euclidiana (25%).
  double compararDescriptores(FacialDescriptor a, FacialDescriptor b) {
    if (a.vector.isEmpty || b.vector.isEmpty || a.vector.length != b.vector.length) {
      return 0.0;
    }

    double dot = 0.0;
    double normASq = 0.0;
    double normBSq = 0.0;
    double distSq = 0.0;

    for (int i = 0; i < a.vector.length; i++) {
      final va = a.vector[i];
      final vb = b.vector[i];
      dot += va * vb;
      normASq += va * va;
      normBSq += vb * vb;
      final diff = va - vb;
      distSq += diff * diff;
    }

    final denom = math.sqrt(normASq) * math.sqrt(normBSq);
    if (denom <= 1e-9) return 0.0;

    final cosine = (dot / denom).clamp(-1.0, 1.0);
    final cosineScore = cosine <= 0.0 ? 0.0 : cosine;
    final euclideanDist = math.sqrt(distSq);
    final euclideanScore = (1.0 - (euclideanDist / 2.0)).clamp(0.0, 1.0);

    final combined = (0.75 * cosineScore) + (0.25 * euclideanScore);
    return double.parse(combined.clamp(0.0, 1.0).toStringAsFixed(4));
  }

  /// Registra o actualiza la huella facial de un estudiante en Supabase (`public.estudiantes_pasajeros`).
  /// Requiere consentimiento explícito del Padre/Tutor.
  Future<StudentBiometricStatus> registrarBiometriaEstudiante({
    required int estudianteId,
    required FacialDescriptor descriptor,
    required bool consentimientoTutor,
  }) async {
    if (estudianteId <= 0) {
      throw ArgumentError('El identificador del estudiante es inválido.');
    }
    if (!consentimientoTutor) {
      throw StateError(
        'Se requiere el consentimiento explícito del padre/tutor antes de registrar la biometría facial.',
      );
    }
    if (descriptor.vector.isEmpty) {
      throw ArgumentError('El descriptor facial no puede estar vacío.');
    }

    final nowUtc = DateTime.now().toUtc();
    final payload = {
      'biometria_facial_activa': true,
      'descriptor_facial': descriptor.toJson(),
      'biometria_registrada_en': nowUtc.toIso8601String(),
      'biometria_consentimiento_tutor': true,
    };

    try {
      final updated = await _supabase
          .from('estudiantes_pasajeros')
          .update(payload)
          .eq('id', estudianteId)
          .select(_biometricColumns)
          .maybeSingle()
          .timeout(const Duration(seconds: 5));

      if (updated == null) {
        throw StateError(
          'No se pudo actualizar la biometría facial del estudiante #$estudianteId. Verifica permisos RLS o existencia del registro.',
        );
      }

      final row = Map<String, dynamic>.from(updated);
      final updatedStudent = StudentPassengerMock.fromMap(row);
      StudentService.notifyStudentUpdated(updatedStudent);

      return StudentBiometricStatus(
        estudianteId: estudianteId,
        active: row['biometria_facial_activa'] == true,
        consentGranted: row['biometria_consentimiento_tutor'] == true,
        registeredAt: DateTime.tryParse(row['biometria_registrada_en']?.toString() ?? '') ?? nowUtc,
        descriptor: FacialDescriptor.tryFromJson(
          row['descriptor_facial'] is Map
              ? Map<String, dynamic>.from(row['descriptor_facial'] as Map)
              : null,
        ) ?? descriptor,
      );
    } on PostgrestException catch (e) {
      debugPrint('Error PostgREST en registrarBiometriaEstudiante($estudianteId) [${e.code}]: ${e.message}');
      throw StateError('No se pudo guardar la biometría en Supabase: ${e.message}');
    }
  }

  /// Revoca y elimina la huella facial persistida del estudiante en Supabase.
  Future<StudentBiometricStatus> eliminarBiometriaEstudiante({
    required int estudianteId,
  }) async {
    if (estudianteId <= 0) {
      throw ArgumentError('El identificador del estudiante es inválido.');
    }

    final payload = {
      'biometria_facial_activa': false,
      'descriptor_facial': null,
      'biometria_registrada_en': null,
      'biometria_consentimiento_tutor': false,
    };

    try {
      final updated = await _supabase
          .from('estudiantes_pasajeros')
          .update(payload)
          .eq('id', estudianteId)
          .select(_biometricColumns)
          .maybeSingle()
          .timeout(const Duration(seconds: 5));

      if (updated == null) {
        throw StateError(
          'No se pudo revocar la biometría del estudiante #$estudianteId. Verifica permisos RLS.',
        );
      }

      final row = Map<String, dynamic>.from(updated);
      final updatedStudent = StudentPassengerMock.fromMap(row);
      StudentService.notifyStudentUpdated(updatedStudent);

      return StudentBiometricStatus(
        estudianteId: estudianteId,
        active: false,
        consentGranted: false,
        registeredAt: null,
        descriptor: null,
      );
    } on PostgrestException catch (e) {
      debugPrint('Error PostgREST en eliminarBiometriaEstudiante($estudianteId) [${e.code}]: ${e.message}');
      throw StateError('No se pudo eliminar la biometría en Supabase: ${e.message}');
    }
  }

  /// Consulta el estado real y descriptor biométrico de un estudiante desde Supabase.
  Future<StudentBiometricStatus?> obtenerEstadoBiometriaEstudiante(
    int estudianteId,
  ) async {
    if (estudianteId <= 0) return null;
    try {
      final row = await _supabase
          .from('estudiantes_pasajeros')
          .select(
            'id, biometria_facial_activa, descriptor_facial, '
            'biometria_registrada_en, biometria_consentimiento_tutor',
          )
          .eq('id', estudianteId)
          .maybeSingle()
          .timeout(const Duration(seconds: 4));

      if (row == null) return null;
      final map = Map<String, dynamic>.from(row);
      final rawDesc = map['descriptor_facial'];
      final descriptor = rawDesc is Map
          ? FacialDescriptor.tryFromJson(Map<String, dynamic>.from(rawDesc))
          : null;

      return StudentBiometricStatus(
        estudianteId: estudianteId,
        active: map['biometria_facial_activa'] == true && descriptor != null,
        consentGranted: map['biometria_consentimiento_tutor'] == true,
        registeredAt: DateTime.tryParse(map['biometria_registrada_en']?.toString() ?? ''),
        descriptor: descriptor,
      );
    } on PostgrestException catch (e) {
      debugPrint('Error PostgREST en obtenerEstadoBiometriaEstudiante($estudianteId) [${e.code}]: ${e.message}');
      return null;
    } catch (e) {
      debugPrint('Error en obtenerEstadoBiometriaEstudiante($estudianteId): $e');
      return null;
    }
  }

  /// Verifica una captura de cámara en vivo contra el `descriptor_facial` persistido en Supabase
  /// para el estudiante indicado.
  Future<FacialVerificationResult> verificarRostroContraEstudiante({
    required int estudianteId,
    required FacialFrameSample captura,
    FacialDescriptor? descriptorPersistido,
    double umbralAprobacion = defaultApprovalThreshold,
  }) async {
    final extraction = extractDescriptorFromFrame(captura);
    if (!extraction.isUsable || extraction.descriptor == null) {
      return FacialVerificationResult(
        status: extraction.isLowLight
            ? FacialVerificationStatus.lowLight
            : FacialVerificationStatus.noFaceDetected,
        similarity: 0.0,
        threshold: umbralAprobacion,
        message: extraction.issueMessage ??
            'No fue posible extraer la firma facial de la captura actual.',
        recommendsManualFallback: true,
      );
    }

    FacialDescriptor? storedDescriptor;
    DateTime? registeredAt;

    // Prioriza consulta fresca a Supabase; usa el descriptor ya cargado solo si se inyectó como respaldo.
    final remoteStatus = await obtenerEstadoBiometriaEstudiante(estudianteId);
    if (remoteStatus != null) {
      storedDescriptor = remoteStatus.active ? remoteStatus.descriptor : null;
      registeredAt = remoteStatus.registeredAt;
    } else if (descriptorPersistido != null) {
      storedDescriptor = descriptorPersistido;
    }

    if (storedDescriptor == null || storedDescriptor.vector.isEmpty) {
      return FacialVerificationResult(
        status: FacialVerificationStatus.notEnrolled,
        similarity: 0.0,
        threshold: umbralAprobacion,
        message:
            'El estudiante aún no tiene una huella facial activa registrada por su padre/tutor.',
        recommendsManualFallback: true,
        extractedDescriptor: extraction.descriptor,
      );
    }

    double bestSimilarity =
        compararDescriptores(extraction.descriptor!, storedDescriptor);
    FacialDescriptor bestDescriptor = extraction.descriptor!;

    // Si la captura incluye recortes multi-escala (±10% alrededor del bounding box ML Kit),
    // evalúa también esas alineaciones para tolerar variaciones de distancia sin perder precisión.
    for (final candidateGrid in captura.candidateLuminanceGrids) {
      final candidateSample = FacialFrameSample(
        gridWidth: captura.gridWidth,
        gridHeight: captura.gridHeight,
        luminanceGrid: candidateGrid,
        hasFace: captura.hasFace,
        faceConfidence: captura.faceConfidence,
        aspectRatio: captura.aspectRatio,
        eyeDistanceRatio: captura.eyeDistanceRatio,
        eyeToNoseRatio: captura.eyeToNoseRatio,
        noseToMouthRatio: captura.noseToMouthRatio,
        source: captura.source,
      );
      final candidateExt = extractDescriptorFromFrame(candidateSample);
      if (candidateExt.isUsable && candidateExt.descriptor != null) {
        final candidateSim =
            compararDescriptores(candidateExt.descriptor!, storedDescriptor);
        if (candidateSim > bestSimilarity) {
          bestSimilarity = candidateSim;
          bestDescriptor = candidateExt.descriptor!;
        }
      }
    }

    final similarity = bestSimilarity;
    final pct = (similarity * 100).toStringAsFixed(1);
    final thresholdPct = (umbralAprobacion * 100).toStringAsFixed(0);

    if (similarity >= umbralAprobacion) {
      return FacialVerificationResult(
        status: FacialVerificationStatus.approved,
        similarity: similarity,
        threshold: umbralAprobacion,
        message: 'Identidad verificada con $pct% de similitud (umbral $thresholdPct%).',
        recommendsManualFallback: false,
        extractedDescriptor: bestDescriptor,
        registeredAt: registeredAt,
      );
    }

    return FacialVerificationResult(
      status: FacialVerificationStatus.mismatch,
      similarity: similarity,
      threshold: umbralAprobacion,
      message:
          'Rostro no coincide ($pct% < $thresholdPct%). Reintenta con mejor encuadre o registra abordaje manual justificado.',
      recommendsManualFallback: true,
      extractedDescriptor: bestDescriptor,
      registeredAt: registeredAt,
    );
  }

  List<double> _resampleTo16x16(List<double> source, int srcW, int srcH) {
    if (srcW == 16 && srcH == 16 && source.length >= 256) {
      return source.sublist(0, 256);
    }
    final result = List<double>.filled(256, 0.0);
    for (int y = 0; y < 16; y++) {
      final sy = ((y * srcH) / 16.0).floor().clamp(0, srcH - 1);
      for (int x = 0; x < 16; x++) {
        final sx = ((x * srcW) / 16.0).floor().clamp(0, srcW - 1);
        result[y * 16 + x] = source[sy * srcW + sx];
      }
    }
    return result;
  }

  double _computeQualityScore({
    required double brightness,
    required double contrast,
    required double faceConfidence,
  }) {
    final brightnessBalance = (1.0 - ((brightness - 132.0).abs() / 132.0)).clamp(0.0, 1.0);
    final contrastScore = (contrast / 55.0).clamp(0.0, 1.0);
    final conf = faceConfidence.clamp(0.0, 1.0);
    return (0.40 * brightnessBalance + 0.30 * contrastScore + 0.30 * conf).clamp(0.0, 1.0);
  }

  String _computeDescriptorHash(List<double> vector) {
    final serialized = vector.map((v) => v.toStringAsFixed(4)).join(',');
    return _sha256Hex(utf8.encode('smartroute-bio-v1:$serialized'));
  }

  /// Implementación estándar SHA-256 en Dart puro (sin dependencias adicionales)
  /// para generar una firma verificable del descriptor biométrico.
  static String _sha256Hex(List<int> input) {
    const k = <int>[
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];

    int h0 = 0x6a09e667;
    int h1 = 0xbb67ae85;
    int h2 = 0x3c6ef372;
    int h3 = 0xa54ff53a;
    int h4 = 0x510e527f;
    int h5 = 0x9b05688c;
    int h6 = 0x1f83d9ab;
    int h7 = 0x5be0cd19;

    final bitLen = input.length * 8;
    final bytes = List<int>.from(input)..add(0x80);
    while ((bytes.length % 64) != 56) {
      bytes.add(0x00);
    }
    final hi = (bitLen / 4294967296).floor();
    final lo = bitLen & 0xffffffff;
    bytes.addAll([
      (hi >>> 24) & 0xff,
      (hi >>> 16) & 0xff,
      (hi >>> 8) & 0xff,
      hi & 0xff,
      (lo >>> 24) & 0xff,
      (lo >>> 16) & 0xff,
      (lo >>> 8) & 0xff,
      lo & 0xff,
    ]);

    int rotr(int value, int bits) => ((value >>> bits) | (value << (32 - bits))) & 0xffffffff;

    final w = List<int>.filled(64, 0);
    for (int offset = 0; offset < bytes.length; offset += 64) {
      for (int i = 0; i < 16; i++) {
        final j = offset + i * 4;
        w[i] = ((bytes[j] << 24) |
                (bytes[j + 1] << 16) |
                (bytes[j + 2] << 8) |
                bytes[j + 3]) &
            0xffffffff;
      }
      for (int i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      int a = h0;
      int b = h1;
      int c = h2;
      int d = h3;
      int e = h4;
      int f = h5;
      int g = h6;
      int h = h7;

      for (int i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    String toHex32(int value) => value.toRadixString(16).padLeft(8, '0');
    return '${toHex32(h0)}${toHex32(h1)}${toHex32(h2)}${toHex32(h3)}'
        '${toHex32(h4)}${toHex32(h5)}${toHex32(h6)}${toHex32(h7)}';
  }
}
