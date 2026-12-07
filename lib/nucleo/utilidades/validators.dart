class Validators {
  // Límites máximos estándar para prevenir desbordamiento de formularios
  static const int maxEmailLength = 30;
  static const int maxPasswordLength = 30;
  static const int maxNameLength = 30;
  static const int maxPhoneInputLength = 20;
  static const int maxBusCodeLength = 12;
  static const int maxPlateLength = 10;
  static const int maxModelLength = 60;
  static const int maxAddressLength = 160;
  static const int maxIncidentTitleLength = 100;
  static const int maxIncidentDescLength = 500;

  /// Valida que el correo no esté vacío, no exceda el límite y tenga formato válido.
  static String? validateEmail(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'El correo es requerido';
    }
    final cleaned = value.trim();
    if (cleaned.length > maxEmailLength) {
      return 'El correo no puede exceder $maxEmailLength caracteres';
    }
    // Expresión regular básica para correos electrónicos
    final RegExp emailRegex = RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$');
    if (!emailRegex.hasMatch(cleaned)) {
      return 'Ingresa un correo electrónico válido';
    }
    return null;
  }

  /// Valida que la contraseña no esté vacía y tenga entre 6 y 64 caracteres.
  static String? validatePassword(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'La contraseña es requerida';
    }
    if (value.length < 6) {
      return 'La contraseña debe tener al menos 6 caracteres';
    }
    if (value.length > maxPasswordLength) {
      return 'La contraseña no puede exceder $maxPasswordLength caracteres';
    }
    return null;
  }

  /// Valida que un campo de texto obligatorio no esté vacío ni exceda maxLength.
  static String? validateRequired(
    String? value, {
    String fieldName = 'Este campo',
    int? maxLength,
  }) {
    if (value == null || value.trim().isEmpty) {
      return '$fieldName es requerido';
    }
    if (maxLength != null && value.trim().length > maxLength) {
      return '$fieldName no puede exceder $maxLength caracteres';
    }
    return null;
  }

  /// Valida el formato de un número telefónico (mínimo 7 dígitos numéricos).
  static String? validatePhone(String? value, {bool required = false}) {
    if (value == null || value.trim().isEmpty) {
      return required ? 'El teléfono es requerido' : null;
    }
    final digitsOnly = value.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.length < 7 || digitsOnly.length > 15) {
      return 'Ingresa un número telefónico válido (7 a 15 dígitos)';
    }
    return null;
  }

  /// Valida que la placa vehicular sea válida (5 a 10 caracteres alfanuméricos).
  static String? validatePlate(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'La placa es obligatoria';
    }
    final cleaned = value.trim();
    if (cleaned.length < 5 || cleaned.length > maxPlateLength) {
      return 'Placa inválida (debe tener entre 5 y $maxPlateLength caracteres)';
    }
    return null;
  }

  /// Valida el código único de una unidad escolar (ej. BUS-01).
  static String? validateBusCode(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'El código es obligatorio';
    }
    final cleaned = value.trim().toUpperCase();
    if (cleaned.length < 3) {
      return 'Ingresa un código de autobús válido (ej. BUS-03)';
    }
    if (cleaned.length > maxBusCodeLength) {
      return 'El código no puede exceder $maxBusCodeLength caracteres';
    }
    return null;
  }

  /// Valida la capacidad de pasajeros de un autobús escolar.
  static String? validateCapacity(String? value, {int maxCapacity = 60}) {
    if (value == null || value.trim().isEmpty) {
      return 'La capacidad es obligatoria';
    }
    final numVal = int.tryParse(value.trim());
    if (numVal == null || numVal <= 0) {
      return 'Ingresa un número válido mayor a 0';
    }
    if (numVal > maxCapacity) {
      return 'La capacidad no puede exceder $maxCapacity asientos';
    }
    return null;
  }
}

