import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';

/// Servicio para el control y sincronización de asistencia diaria, ausencias y abordaje biométrico.
class AttendanceService {
  static const String methodFacialBiometric = 'biometrico_facial';
  static const String methodManualJustified = 'manual_justificado';

  final SupabaseClient? _injectedClient;

  AttendanceService({SupabaseClient? supabaseClient}) : _injectedClient = supabaseClient;

  SupabaseClient get _supabase => _injectedClient ?? SupabaseConfig.client;

  String get _todayDate => DateTime.now().toIso8601String().split('T')[0];

  String _formatCurrentTime() {
    final now = DateTime.now();
    final hour = now.hour > 12 ? now.hour - 12 : (now.hour == 0 ? 12 : now.hour);
    final minute = now.minute.toString().padLeft(2, '0');
    final period = now.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  /// Filtra el manifiesto del día devolviendo únicamente las paradas activas (excluyendo ausentes - RF-11)
  List<StudentPassengerMock> getActiveManifest(List<StudentPassengerMock> passengers) {
    final active = passengers.where((p) => p.status != PassengerStatus.absent).toList();
    active.sort((a, b) => a.order.compareTo(b.order));
    return active;
  }

  /// Calcula el ahorro estimado de tiempo y recorrido por paradas omitidas debido a inasistencias (RF-11)
  Map<String, num> calculateRouteSavings(List<StudentPassengerMock> passengers) {
    final absentCount = passengers.where((p) => p.status == PassengerStatus.absent).length;
    return {
      'omittedStops': absentCount,
      'savedMinutes': absentCount * 4,
      'savedKilometers': double.parse((absentCount * 1.2).toStringAsFixed(1)),
    };
  }

  Future<Map<String, String>> _fetchStudentNotificationMeta(int studentId) async {
    try {
      final row = await _supabase
          .from('estudiantes_pasajeros')
          .select('nombre, autobus_codigo, colegio')
          .eq('id', studentId)
          .maybeSingle()
          .timeout(const Duration(seconds: 3));
      if (row != null) {
        return {
          'name': row['nombre']?.toString() ?? 'Estudiante #$studentId',
          'busCode': row['autobus_codigo']?.toString() ?? 'BUS-01',
          'schoolName': row['colegio']?.toString() ?? 'el colegio',
        };
      }
    } catch (e) {
      debugPrint('Aviso obteniendo metadatos de estudiante($studentId): $e');
    }
    return {
      'name': 'Estudiante #$studentId',
      'busCode': 'BUS-01',
      'schoolName': 'el colegio',
    };
  }

  /// Registra el abordaje del estudiante en el autobús (`biometrico_facial` o `manual_justificado`)
  /// y envía notificación push inmediata de Prueba de Vida al padre (RF-09, RF-10, RF-15).
  Future<void> checkInPassenger({
    required int studentId,
    String method = methodFacialBiometric,
    String jornada = 'manana',
    double? biometricSimilarity,
    String? justification,
  }) async {
    final timeStr = _formatCurrentTime();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final cleanedJustification = justification?.trim();

    try {
      await _supabase.from('asistencia_diaria').upsert(
        {
          'estudiante_id': studentId,
          'fecha': _todayDate,
          'jornada': jornada,
          'estado': 'onboard',
          'hora_abordaje': timeStr,
          'metodo_abordaje': method,
          'actualizado_en': nowIso,
          if (biometricSimilarity != null)
            'similitud_biometrica': double.parse(biometricSimilarity.toStringAsFixed(4)),
          if (cleanedJustification != null && cleanedJustification.isNotEmpty)
            'observacion_abordaje': cleanedJustification,
        },
        onConflict: 'estudiante_id,fecha,jornada',
      ).timeout(const Duration(seconds: 4));

      final meta = await _fetchStudentNotificationMeta(studentId);
      final studentName = meta['name']!;
      final busCode = meta['busCode']!;
      final methodLabel = method == methodFacialBiometric
          ? 'Biometría Facial'
          : method == methodManualJustified
              ? 'Manual Justificado'
              : method;
      final detailSuffix = (cleanedJustification != null && cleanedJustification.isNotEmpty)
          ? ' Motivo: $cleanedJustification.'
          : (biometricSimilarity != null
              ? ' Coincidencia: ${(biometricSimilarity * 100).toStringAsFixed(1)}%.'
              : '');

      // RF-15: Disparar notificación push inmediata de confirmación de abordaje
      await _supabase.from('notificaciones').insert({
        'autobus_codigo': busCode,
        'titulo': 'Abordaje Confirmado ($methodLabel)',
        'mensaje': '$studentName abordó el autobús $busCode de forma segura a las $timeStr.$detailSuffix',
        'tipo': 'system',
        'leida': false,
      }).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error en checkInPassenger: $e');
      rethrow;
    }
  }

  /// Marca que el estudiante ha sido entregado en el colegio o destino final
  /// y notifica automáticamente al padre de familia (RF-15).
  Future<void> checkOutPassenger({
    required int studentId,
    String jornada = 'manana',
    String? method,
    double? biometricSimilarity,
    String? justification,
  }) async {
    final timeStr = _formatCurrentTime();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final cleanedJustification = justification?.trim();

    try {
      await _supabase.from('asistencia_diaria').upsert(
        {
          'estudiante_id': studentId,
          'fecha': _todayDate,
          'jornada': jornada,
          'estado': 'delivered',
          'hora_abordaje': timeStr,
          'actualizado_en': nowIso,
          if (method != null && method.trim().isNotEmpty) 'metodo_abordaje': method.trim(),
          if (biometricSimilarity != null)
            'similitud_biometrica': double.parse(biometricSimilarity.toStringAsFixed(4)),
          if (cleanedJustification != null && cleanedJustification.isNotEmpty)
            'observacion_abordaje': cleanedJustification,
        },
        onConflict: 'estudiante_id,fecha,jornada',
      ).timeout(const Duration(seconds: 4));

      final meta = await _fetchStudentNotificationMeta(studentId);
      final studentName = meta['name']!;
      final busCode = meta['busCode']!;
      final schoolName = meta['schoolName']!;
      final methodLabel = method == methodFacialBiometric
          ? ' (Biometría Facial)'
          : method == methodManualJustified
              ? ' (Manual Justificado)'
              : '';

      // RF-15: Disparar notificación push de llegada segura al colegio
      await _supabase.from('notificaciones').insert({
        'autobus_codigo': busCode,
        'titulo': 'Llegada Segura al Colegio$methodLabel',
        'mensaje': '$studentName ingresó a $schoolName a las $timeStr.',
        'tipo': 'info',
        'leida': false,
      }).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error en checkOutPassenger: $e');
      rethrow;
    }
  }

  /// Declara o cancela la inasistencia del estudiante reportada por el padre de familia
  Future<void> reportAbsence({
    required int studentId,
    required bool isAbsent,
    String jornada = 'manana',
  }) async {
    final newState = isAbsent ? 'absent' : 'waiting';

    try {
      await _supabase.from('asistencia_diaria').upsert(
        {
          'estudiante_id': studentId,
          'fecha': _todayDate,
          'jornada': jornada,
          'estado': newState,
          if (isAbsent) 'hora_abordaje': null,
          if (isAbsent) 'metodo_abordaje': null,
        },
        onConflict: 'estudiante_id,fecha,jornada',
      );
    } catch (e) {
      debugPrint('Error en reportAbsence: $e');
      rethrow;
    }
  }

  /// Stream en tiempo real de todos los eventos de asistencia del día (WebSockets)
  Stream<List<Map<String, dynamic>>> streamTodayAttendance() {
    if (SupabaseConfig.hasCheckedReachability && !SupabaseConfig.isReachable) {
      return const Stream.empty();
    }
    return _supabase
        .from('asistencia_diaria')
        .stream(primaryKey: ['id'])
        .eq('fecha', _todayDate)
        .handleError((e) {
          debugPrint('Aviso stream asistencia: $e');
        });
  }

  /// Obtiene los registros de asistencia del día actual para una lista de estudiantes
  Future<Map<int, Map<String, dynamic>>> getTodayAttendanceForStudents(
    List<int> studentIds,
  ) async {
    if (studentIds.isEmpty) return {};

    try {
      final response = await _supabase
          .from('asistencia_diaria')
          .select('estudiante_id, fecha, jornada, estado, hora_abordaje, metodo_abordaje')
          .filter('estudiante_id', 'in', studentIds)
          .eq('fecha', _todayDate)
          .timeout(SupabaseConfig.defaultTimeout);

      final map = <int, Map<String, dynamic>>{};
      for (final row in (response as List)) {
        final id = row['estudiante_id'] is int
            ? row['estudiante_id']
            : int.tryParse(row['estudiante_id'].toString()) ?? 0;
        map[id] = row as Map<String, dynamic>;
      }
      return map;
    } on PostgrestException catch (e) {
      debugPrint('Error PostgREST en getTodayAttendanceForStudents [${e.code}]: ${e.message}');
      return {};
    } catch (e) {
      debugPrint('Aviso getTodayAttendanceForStudents (usando fallback local): $e');
      return {};
    }
  }
}
