import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:smartroute_flutter/modulos/autenticacion/datos/session_manager.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/navegacion/app_router.dart';
import 'package:smartroute_flutter/nucleo/servicios/auth_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/bus_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/student_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/attendance_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/facial_biometric_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/incident_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/osrm_routing_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';
import 'package:smartroute_flutter/nucleo/tema/theme.dart';

/// Restaura la sesión persistida de Supabase en [SessionManager] al recargar (F5 / Ctrl+Shift+R).
Future<void> _restorePersistedSession(
  SessionManager sessionManager,
  AuthService authService,
) async {
  try {
    final supabaseSession = SupabaseConfig.client.auth.currentSession;
    final user = SupabaseConfig.client.auth.currentUser;
    if (supabaseSession == null || user == null) {
      sessionManager.logout();
      return;
    }

    Map<String, dynamic>? profile;
    try {
      profile = await authService
          .fetchUserProfile(user.id)
          .timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('Aviso restaurando perfil desde Supabase: $e');
    }

    final email = user.email ?? profile?['email']?.toString() ?? '';
    final nombre = profile?['nombre']?.toString() ??
        user.userMetadata?['nombre']?.toString() ??
        (email.contains('@') ? email.split('@').first : 'Usuario');
    final rolStr = profile?['rol']?.toString() ??
        user.userMetadata?['rol']?.toString() ??
        UserRole.student.name;

    final matchedRole = UserRole.values.firstWhere(
      (r) => r.name == rolStr,
      orElse: () => UserRole.student,
    );

    sessionManager.loginWithSupabase(
      userId: user.id,
      name: nombre,
      email: email,
      role: matchedRole,
      token: supabaseSession.accessToken,
    );
  } catch (e) {
    debugPrint('Aviso restaurando sesión persistida: $e');
    sessionManager.logout();
  }
}

/// Punto de entrada principal de la aplicación SmartRoute.
void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final sessionManager = SessionManager();
  final authService = AuthService();

  // Inicializa la conexión con el servidor local de Supabase (Docker)
  try {
    await SupabaseConfig.initialize();
    await _restorePersistedSession(sessionManager, authService);
  } catch (e) {
    debugPrint('Aviso: Inicialización de Supabase: $e');
    sessionManager.logout();
  }

  runApp(
    // MultiProvider permite inyectar manejadores de estado (Providers) y servicios
    // en toda la aplicación de manera global.
    MultiProvider(
      providers: [
        // SessionManager maneja el inicio de sesión y los datos del usuario activo.
        ChangeNotifierProvider.value(value: sessionManager),
        Provider.value(value: authService),
        Provider(create: (_) => BusService()),
        Provider(create: (_) => StudentService()),
        Provider(create: (_) => AttendanceService()),
        Provider(create: (_) => FacialBiometricService()),
        Provider(create: (_) => IncidentService()),
        Provider(create: (_) => OsrmRoutingService()),
      ],
      child: const SmartRouteApp(),
    ),
  );
}

/// Widget principal de la aplicación.
class SmartRouteApp extends StatefulWidget {
  const SmartRouteApp({super.key});

  @override
  State<SmartRouteApp> createState() => _SmartRouteAppState();
}

class _SmartRouteAppState extends State<SmartRouteApp> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    final sessionManager = context.read<SessionManager>();
    _router = AppRouter.createRouter(sessionManager);
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'SmartRoute',
      // Aplica el tema claro global (definido en theme.dart)
      theme: SmartTheme.lightTheme,
      routerConfig: _router,
      // Oculta la etiqueta de "DEBUG" en la esquina superior derecha
      debugShowCheckedModeBanner: false,
    );
  }
}
