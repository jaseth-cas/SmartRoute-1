import 'package:flutter/foundation.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';

/// Encapsula la sesión autenticada de un usuario verificado por Supabase Auth.
class JwtSession {
  final String token;
  final String userId;
  final String name;
  final String email;
  final UserRole role;
  final int issuedAt;
  final int expiresAt;

  JwtSession({
    required this.token,
    required this.userId,
    required this.name,
    required this.email,
    required this.role,
    required this.issuedAt,
    required this.expiresAt,
  });
}

/// Gestor de estado global de la sesión autenticada con Supabase.
/// Inicia sin sesión activa (`null`) hasta que se autentica o restaura una sesión real.
class SessionManager extends ChangeNotifier {
  JwtSession? _currentSession;

  /// Obtiene la sesión actual, o `null` si no hay sesión iniciada.
  JwtSession? get currentSession => _currentSession;

  /// Inicia sesión con credenciales reales verificadas de Supabase.
  void loginWithSupabase({
    required String userId,
    required String name,
    required String email,
    required UserRole role,
    required String token,
    int? expiresAtMs,
  }) {
    final issuedAt = DateTime.now().millisecondsSinceEpoch;
    final expiresAt = expiresAtMs ?? (issuedAt + 3600000);
    _currentSession = JwtSession(
      token: token,
      userId: userId,
      name: name,
      email: email,
      role: role,
      issuedAt: issuedAt,
      expiresAt: expiresAt,
    );
    notifyListeners();
  }

  /// Cierra la sesión activa y borra los datos en memoria.
  void logout() {
    _currentSession = null;
    notifyListeners();
  }

  /// Actualiza los datos básicos del usuario en la sesión activa sin perder el token ni el rol.
  void updateUserInfo({String? name, String? email}) {
    if (_currentSession == null) return;
    _currentSession = JwtSession(
      token: _currentSession!.token,
      userId: _currentSession!.userId,
      name: (name != null && name.trim().isNotEmpty) ? name.trim() : _currentSession!.name,
      email: (email != null && email.trim().isNotEmpty) ? email.trim() : _currentSession!.email,
      role: _currentSession!.role,
      issuedAt: _currentSession!.issuedAt,
      expiresAt: _currentSession!.expiresAt,
    );
    notifyListeners();
  }

  /// Retorna `true` si hay un usuario autenticado actualmente.
  bool get isLoggedIn => _currentSession != null;

  /// Obtiene el rol del usuario actual.
  UserRole? get currentRole => _currentSession?.role;

  /// Obtiene el nombre del usuario actual.
  String get currentUserName => _currentSession?.name ?? 'Invitado';

  /// Obtiene el token JWT real de Supabase del usuario actual.
  String? get currentToken => _currentSession?.token;

  /// Verifica si la sesión actual ha expirado.
  bool get isSessionExpired {
    if (_currentSession == null) return true;
    return DateTime.now().millisecondsSinceEpoch > _currentSession!.expiresAt;
  }
}
