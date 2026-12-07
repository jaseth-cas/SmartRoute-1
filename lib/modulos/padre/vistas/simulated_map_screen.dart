import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smartroute_flutter/modulos/autenticacion/datos/session_manager.dart';
import 'package:smartroute_flutter/nucleo/constantes/app_constants.dart';
import 'package:smartroute_flutter/nucleo/modelos/models.dart';
import 'package:smartroute_flutter/nucleo/servicios/bus_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/gps_permission_helper.dart';
import 'package:smartroute_flutter/nucleo/servicios/osrm_routing_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/route_optimizer_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/student_service.dart';
import 'package:smartroute_flutter/nucleo/servicios/supabase_client.dart';
import 'package:smartroute_flutter/nucleo/tema/colors.dart';
import 'package:smartroute_flutter/nucleo/widgets/student_bottom_bar.dart';
import 'package:smartroute_flutter/nucleo/widgets/neumorphic_box.dart';

class SimulatedMapScreen extends StatefulWidget {
  final String routeCode;
  final String stopCode;

  const SimulatedMapScreen({
    super.key,
    required this.routeCode,
    required this.stopCode,
  });

  @override
  State<SimulatedMapScreen> createState() => _SimulatedMapScreenState();
}

class _SimulatedMapScreenState extends State<SimulatedMapScreen> {
  String lastUpdate = "Conectando GPS...";
  final MapController _mapController = MapController();
  LatLng? _currentPosition;
  bool _isLoadingLocation = true;
  bool isUpdating = false;
  String _activeTab = 'Tracking'; // 'Tracking', 'Colegios', 'Analytics', 'Detalles'
  bool _showSchools = false; // Solo mostrar el colegio del estudiante por defecto (toggle opcional)
  SchoolLocation? _selectedSchool; // Colegio seleccionado para enfocar o ver ficha

  // Datos del estudiante de la sesión actual + ruta completa del autobús asignado
  StudentPassengerMock? _student;
  LatLng _homePoint = AppConstants.penonomeCenter;
  LatLng _schoolPoint = AppConstants.defaultSchoolPoint;
  List<LatLng> _otherBusHousePoints = const [];
  List<({String name, LatLng point})> _routeSchools = const [];
  List<LatLng> _schoolBusPath = const [
    AppConstants.penonomeCenter,
    AppConstants.defaultSchoolPoint,
  ];
  double _routeDistanceKm = 1.8;
  String _lastBusRouteSignature = '';

  BusMock? _liveBus;
  StreamSubscription? _busSub;
  StreamSubscription<StudentPassengerMock>? _locationSub;
  RealtimeChannel? _studentRealtimeChannel;
  StudentService? _studentService;

  int currentPointIndex = 0;
  Timer? loopTimer;
  double _currentZoom = 15.2;

  @override
  void initState() {
    super.initState();
    _determinePosition();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadIsolatedStudentAndBus();
    });

    // Loop de movimiento del autobús sobre la ruta real Casa -> Colegio cada 2.5 seg
    loopTimer = Timer.periodic(const Duration(milliseconds: 2500), (timer) {
      if (!isUpdating && mounted && _schoolBusPath.isNotEmpty) {
        setState(() {
          currentPointIndex = (currentPointIndex + 1) % _schoolBusPath.length;
        });
      }
    });
  }

  OsrmRoutingService _resolveOsrmService() {
    try {
      return context.read<OsrmRoutingService>();
    } catch (_) {
      return OsrmRoutingService();
    }
  }

  /// Carga los datos aislados del estudiante del Padre autenticado (su casa y su colegio),
  /// traza la ruta real en Penonomé vía OSRM y suscribe actualizaciones en tiempo real.
  Future<void> _loadIsolatedStudentAndBus() async {
    try {
      final session = context.read<SessionManager>().currentSession;
      final studentService = context.read<StudentService>();
      _studentService = studentService;
      final userId =
          SupabaseConfig.client.auth.currentUser?.id ?? session?.userId;

      final student = await studentService.getPrimaryStudent(userId);
      if (!mounted) return;

      await _subscribeToLiveBus(preferredBusCode: student?.busCode);
      if (!mounted) return;
      await _applyStudentContext(student, recenterMap: true);

      _locationSub?.cancel();
      _locationSub = StudentService.locationUpdatesStream.listen((updated) {
        if (!mounted) return;
        if (_student == null || updated.id == _student!.id) {
          unawaited(_applyStudentContext(updated, recenterMap: true));
        }
      });

      _studentRealtimeChannel ??= studentService.subscribeToStudentChanges(
        channelName: 'padre_live_map_${userId ?? 'anon'}',
        onChanged: () {
          if (mounted) {
            unawaited(_refreshStudentOnly());
          }
        },
      );
    } catch (e) {
      debugPrint('Aviso cargando contexto aislado de mapa del Padre: $e');
      await _subscribeToLiveBus();
    }
  }

  Future<void> _refreshStudentOnly() async {
    try {
      final session = context.read<SessionManager>().currentSession;
      final studentService = context.read<StudentService>();
      final userId =
          SupabaseConfig.client.auth.currentUser?.id ?? session?.userId;
      final refreshed = await studentService.getPrimaryStudent(userId);
      if (mounted && refreshed != null) {
        await _applyStudentContext(refreshed, recenterMap: false);
      }
    } catch (e) {
      debugPrint('Aviso refrescando estudiante en mapa En Vivo: $e');
    }
  }

  Future<void> _applyStudentContext(
    StudentPassengerMock? student, {
    required bool recenterMap,
  }) async {
    final studentService = context.read<StudentService>();
    final busService = context.read<BusService>();

    final home = (student?.pickupLatitude != null &&
            student?.pickupLongitude != null)
        ? LatLng(student!.pickupLatitude!, student.pickupLongitude!)
        : AppConstants.penonomeCenter;
    final school = AppConstants.resolveSchoolPoint(student?.schoolName);
    final rawDistKm = const Distance().as(LengthUnit.Kilometer, home, school);

    final rawBusCode = (student?.busCode.trim().isNotEmpty ?? false) &&
            student!.busCode.trim().toUpperCase() != 'SIN ASIGNAR'
        ? student.busCode
        : widget.routeCode;
    final normalizedCode = busService.normalizeBusCode(rawBusCode);
    final effectiveBusCode = normalizedCode.isNotEmpty ? normalizedCode : 'BUS-01';

    // Cargar todos los estudiantes del autobús asignado para trazar el recorrido completo del bus
    // (solo se conservan las coordenadas de otras casas, jamás nombres ni datos personales).
    List<StudentPassengerMock> busStudents = [];
    try {
      busStudents = await studentService.getStudentsByBus(effectiveBusCode);
    } catch (e) {
      debugPrint('Aviso obteniendo paradas del bus $effectiveBusCode: $e');
    }
    if (!mounted) return;

    if (student != null && !busStudents.any((s) => s.id == student.id)) {
      busStudents = [student, ...busStudents];
    }

    final otherHouses = <LatLng>[];
    for (final s in busStudents) {
      final isCurrentStudent = student != null && s.id == student.id;
      if (isCurrentStudent) continue;
      if (s.status == PassengerStatus.absent) continue;
      if (s.pickupLatitude != null && s.pickupLongitude != null) {
        otherHouses.add(LatLng(s.pickupLatitude!, s.pickupLongitude!));
      }
    }

    if (mounted) {
      setState(() {
        _student = student;
        _homePoint = home;
        _schoolPoint = school;
        _otherBusHousePoints = otherHouses;
        if (_schoolBusPath.length < 2) {
          _routeDistanceKm = rawDistKm > 0.05 ? rawDistKm : 0.8;
          _schoolBusPath = [home, school];
          currentPointIndex = 0;
        }
      });
    }

    if (recenterMap && mounted) {
      final midLat = (home.latitude + school.latitude) / 2.0;
      final midLng = (home.longitude + school.longitude) / 2.0;
      try {
        _mapController.move(LatLng(midLat, midLng), _currentZoom);
      } catch (e) {
        debugPrint('Mapa aún inicializando cámara: $e');
      }
    }

    final routeSignature =
        '$effectiveBusCode|${student?.id}|${student?.schoolName}|${home.latitude.toStringAsFixed(4)},${home.longitude.toStringAsFixed(4)}|${otherHouses.map((p) => '${p.latitude.toStringAsFixed(4)},${p.longitude.toStringAsFixed(4)}').join(';')}';
    if (routeSignature == _lastBusRouteSignature && _schoolBusPath.length >= 2) {
      return;
    }
    _lastBusRouteSignature = routeSignature;

    // Trazar la ruta completa del autobús (todas las paradas + colegios) vía Dijkstra + OSRM
    final osrm = _resolveOsrmService();
    final optimizer = RouteOptimizerService(osrmService: osrm);
    final routeBus = _liveBus ??
        BusMock(
          id: 0,
          code: effectiveBusCode,
          plate: '',
          model: 'Autobús Escolar',
          capacity: 20,
          seatsOccupied: busStudents.length,
          status: 'En recorrido',
          driverName: 'Conductor asignado',
          ownerName: 'Operador SmartRoute',
          simulatedGpsActive: true,
          schoolName: student?.schoolName,
          latitude: home.latitude,
          longitude: home.longitude,
        );

    final optimized = await optimizer.buildOptimalRoute(
      bus: routeBus,
      students: busStudents,
    );
    if (!mounted) return;

    final routePoints = optimized.polylinePoints.length >= 2
        ? optimized.polylinePoints
        : await osrm.getDrivingRoute([home, school]);
    if (!mounted) return;

    if (routePoints.length >= 2) {
      double pathKm = 0.0;
      const distCalc = Distance();
      for (int i = 0; i < routePoints.length - 1; i++) {
        pathKm += distCalc.as(
          LengthUnit.Kilometer,
          routePoints[i],
          routePoints[i + 1],
        );
      }
      setState(() {
        _schoolBusPath = routePoints;
        _routeSchools = optimized.orderedSchools;
        if (pathKm > 0.05) {
          _routeDistanceKm = pathKm;
        }
        currentPointIndex = currentPointIndex % _schoolBusPath.length;
      });
    }
  }

  Future<void> _subscribeToLiveBus({String? preferredBusCode}) async {
    try {
      final busService = context.read<BusService>();
      final rawCode = (preferredBusCode != null &&
              preferredBusCode.trim().isNotEmpty &&
              preferredBusCode.trim().toUpperCase() != 'SIN ASIGNAR')
          ? preferredBusCode
          : widget.routeCode;
      final busCode = busService.normalizeBusCode(rawCode);
      final effectiveCode = busCode.isNotEmpty ? busCode : 'BUS-01';

      final fetchedBus = await busService.getBusByCode(effectiveCode);
      if (mounted) {
        setState(() {
          _liveBus = fetchedBus;
          if (fetchedBus != null) {
            lastUpdate = 'Sincronizado (${fetchedBus.code})';
          }
        });
      }

      await _busSub?.cancel();
      _busSub = busService.streamBusByCode(effectiveCode).listen((bus) {
        if (bus != null && mounted) {
          setState(() {
            _liveBus = bus;
            lastUpdate = 'GPS en vivo (${bus.code})';
          });
        }
      });
    } catch (e) {
      debugPrint('Aviso suscribiendo a bus en vivo: $e');
    }
  }

  @override
  void dispose() {
    _busSub?.cancel();
    _locationSub?.cancel();
    _studentService?.unsubscribeChannel(_studentRealtimeChannel);
    loopTimer?.cancel();
    super.dispose();
  }

  Future<void> _determinePosition({bool showPrompt = false}) async {
    try {
      final gpsReady = await GpsPermissionHelper.ensureLocationReady(
        context,
        showPromptIfDisabled: showPrompt,
      );
      if (!gpsReady) {
        if (mounted) setState(() => _isLoadingLocation = false);
        return;
      }

      Position position = await Geolocator.getCurrentPosition();
      if (mounted) {
        setState(() {
          _currentPosition = LatLng(position.latitude, position.longitude);
          _isLoadingLocation = false;
        });
        _mapController.move(_currentPosition!, _currentZoom);
      }
    } catch (e) {
      debugPrint('Aviso obteniendo ubicación en mapa de padre: $e');
      if (mounted) setState(() => _isLoadingLocation = false);
    }
  }

  void _syncData() async {
    final busService = context.read<BusService>();
    setState(() => isUpdating = true);
    try {
      await _refreshStudentOnly();
      if (!mounted) return;
      final rawCode = _student?.busCode ??
          (widget.routeCode.startsWith('BUS') ? widget.routeCode : 'BUS-01');
      final busCode = busService.normalizeBusCode(rawCode);
      final bus = await busService.getBusByCode(busCode.isNotEmpty ? busCode : 'BUS-01');
      if (bus != null && mounted) {
        setState(() {
          _liveBus = bus;
          lastUpdate = 'Actualizado ahora';
        });
        if (bus.latitude != null && bus.longitude != null) {
          _mapController.move(LatLng(bus.latitude!, bus.longitude!), 15.5);
        }
      }
    } catch (e) {
      debugPrint('Error sincronizando bus: $e');
    }
    await _determinePosition(showPrompt: true);
    if (mounted) {
      setState(() => isUpdating = false);
    }
  }

  void _zoomIn() {
    setState(() {
      _currentZoom = math.min(_currentZoom + 1.0, 18.0);
      _mapController.move(_mapController.camera.center, _currentZoom);
    });
  }

  void _zoomOut() {
    setState(() {
      _currentZoom = math.max(_currentZoom - 1.0, 11.0);
      _mapController.move(_mapController.camera.center, _currentZoom);
    });
  }

  void _centerOnBus() {
    final LatLng busPos = (_liveBus?.latitude != null && _liveBus?.longitude != null)
        ? LatLng(_liveBus!.latitude!, _liveBus!.longitude!)
        : (_schoolBusPath.isNotEmpty
            ? _schoolBusPath[currentPointIndex % _schoolBusPath.length]
            : _homePoint);
    _mapController.move(busPos, 16.2);
  }

  void _openBusLiveCameraModal(dynamic bus) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _BusLiveCameraDialog(bus: bus),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bus = _liveBus;

    return PopScope(
      canPop: context.canPop(),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          context.go('/student_home');
        }
      },
      child: Scaffold(
        backgroundColor: SmartColors.neuBackground,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final isDesktop = constraints.maxWidth >= 920;

            if (isDesktop) {
              return Row(
                children: [
                  // Sidebar Telemático Fijo (Estilo Dash de Flotas)
                  SizedBox(
                    width: 420,
                    child: _buildTelematicsPanel(bus, isDesktop: true),
                  ),

                  // Área Principal del Mapa a Pantalla Completa
                  Expanded(
                    child: Stack(
                      children: [
                        _buildMapView(bus),
                        if (_isLoadingLocation)
                          Positioned(
                            top: 24,
                            left: 20,
                            child: NeumorphicBox(
                              isPill: true,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: SmartColors.vibrantCyan),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'CALIBRANDO GPS...',
                                    style: GoogleFonts.jetBrainsMono(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: SmartColors.deepBlue,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        _buildMapFloatingControls(),
                        if (_selectedSchool != null)
                          Positioned(
                            bottom: 24,
                            left: 24,
                            right: 24,
                            child: _buildSelectedSchoolOverlay(),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            } else {
              // Vista Móvil / Tablet: Mapa completo + Panel Telemático Deslizable
              return Stack(
                children: [
                  Positioned.fill(
                    child: _buildMapView(bus),
                  ),
                  Positioned(
                    top: 16,
                    left: 16,
                    child: NeumorphicBox(
                      isPill: true,
                      padding: const EdgeInsets.all(12),
                      onTap: () {
                        if (context.canPop()) {
                          context.pop();
                        } else {
                          context.go('/student_home');
                        }
                      },
                      child: const Icon(Icons.arrow_back_rounded, size: 20, color: SmartColors.deepBlack),
                    ),
                  ),
                  _buildMapFloatingControls(isMobile: true),
                  if (_selectedSchool != null)
                    Positioned(
                      top: 72,
                      left: 16,
                      right: 16,
                      child: _buildSelectedSchoolOverlay(),
                    ),
                  DraggableScrollableSheet(
                    initialChildSize: 0.40,
                    minChildSize: 0.16,
                    maxChildSize: 0.88,
                    builder: (context, scrollController) {
                      return Container(
                        decoration: BoxDecoration(
                          color: SmartColors.neuBackground,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
                          boxShadow: [
                            BoxShadow(
                              color: SmartColors.deepBlack.withValues(alpha: 0.18),
                              blurRadius: 24,
                              offset: const Offset(0, -6),
                            ),
                          ],
                        ),
                        child: SingleChildScrollView(
                          controller: scrollController,
                          child: Column(
                            children: [
                              const SizedBox(height: 10),
                              Container(
                                width: 44,
                                height: 5,
                                decoration: BoxDecoration(
                                  color: SmartColors.smartGray.withValues(alpha: 0.4),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              const SizedBox(height: 10),
                              _buildTelematicsPanelContent(bus, isDesktop: false),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              );
            }
          },
        ),
        bottomNavigationBar: StudentBottomBar(
          currentRoute: '/map',
          onNavigate: (route) => context.go(route),
        ),
      ),
    );
  }

  // Mapa Interactivo con la Ruta Completa del Autobús y Privacidad de Estudiantes:
  // - Otras casas del bus: únicamente el icono de casa (sin nombres).
  // - Casa de la sesión actual del Padre: icono de casa + nombre del estudiante.
  Widget _buildMapView(dynamic bus) {
    final safePath = _schoolBusPath.length >= 2
        ? _schoolBusPath
        : <LatLng>[_homePoint, _schoolPoint];
    final busPos = safePath[currentPointIndex % safePath.length];
    final midRoutePoint = safePath[safePath.length ~/ 2];
    final isMobile = MediaQuery.sizeOf(context).width < 600;
    final sessionName = context.read<SessionManager>().currentSession?.name.trim() ?? '';
    final studentName = (_student?.name.trim().isNotEmpty ?? false)
        ? _student!.name.trim()
        : (sessionName.isNotEmpty ? sessionName : 'Mi Casa');
    final schoolName = (_student?.schoolName.trim().isNotEmpty ?? false)
        ? _student!.schoolName.trim()
        : 'Colegio asignado';
    final activeBusCode = _liveBus?.code ?? _student?.busCode ?? 'BUS-01';
    final speedKmh = _liveBus?.currentSpeedKmH ?? 0;

    final schoolsToShow = _routeSchools.isNotEmpty
        ? _routeSchools
        : <({String name, LatLng point})>[(name: schoolName, point: _schoolPoint)];

    return RepaintBoundary(
      child: FlutterMap(
        mapController: _mapController,
        options: MapOptions(
          initialCenter: LatLng(
            (_homePoint.latitude + _schoolPoint.latitude) / 2.0,
            (_homePoint.longitude + _schoolPoint.longitude) / 2.0,
          ),
          initialZoom: _currentZoom,
          minZoom: 11.0,
          maxZoom: 18.5,
        ),
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.smartroute.smartroute_flutter',
          ),
          // Polilínea completa de la ruta del autobús (todas las paradas + colegios)
          PolylineLayer(
            polylines: [
              Polyline(
                points: safePath,
                color: SmartColors.deepBlue.withValues(alpha: 0.35),
                strokeWidth: 9.0,
              ),
              Polyline(
                points: safePath,
                color: SmartColors.vibrantCyan,
                strokeWidth: 5.5,
              ),
            ],
          ),
          MarkerLayer(
            markers: [
              // Otras casas de la ruta del bus: SOLO icono de casita (sin nombres por privacidad)
              for (final housePoint in _otherBusHousePoints)
                Marker(
                  point: housePoint,
                  width: 30,
                  height: 30,
                  child: _buildAnonymousHousePin(),
                ),

              // Casa del Padre de Familia de la sesión actual: icono + nombre visible
              Marker(
                point: _homePoint,
                width: 150,
                height: 58,
                child: _buildCurrentSessionHomePin(studentName: studentName),
              ),

              // Colegio(s) cubiertos por la ruta completa del autobús
              for (final sch in schoolsToShow)
                Marker(
                  point: sch.point,
                  width: isMobile ? 32 : 210,
                  height: isMobile ? 32 : 76,
                  child: _buildLocationPin(
                    title: sch.name.toUpperCase(),
                    subtitle: 'Colegio destino',
                    icon: Icons.school_rounded,
                    pinColor: SmartColors.smartGreen,
                    isMobile: isMobile,
                  ),
                ),

              // Bus Colegial asignado (Moviéndose en vivo sobre la ruta completa)
              Marker(
                point: busPos,
                width: 84,
                height: 84,
                child: _buildBusMarker(
                  code: activeBusCode,
                  label: speedKmh > 0 ? '$speedKmh km/h' : 'En ruta',
                  isActive: true,
                ),
              ),

              // Chip Flotante en Ruta mostrando unidad y distancia total del recorrido
              Marker(
                point: midRoutePoint,
                width: 184,
                height: 34,
                child: _buildFloatingStatusChip(
                  text: '$activeBusCode • ${_routeDistanceKm.toStringAsFixed(1)} km',
                  icon: Icons.alt_route_rounded,
                  bgColor: SmartColors.deepBlue,
                ),
              ),

              // Marcadores de colegios de Penonomé si el usuario activa la capa de escuelas
              if (_showSchools)
                ...AppConstants.penonomeSchools.map((school) {
                  final isSelected = _selectedSchool?.id == school.id;
                  return Marker(
                    point: LatLng(school.latitude, school.longitude),
                    width: 140,
                    height: 52,
                    child: _buildSchoolRedPointMarker(school, isSelected: isSelected),
                  );
                }),
            ],
          ),
        ],
      ),
    );
  }

  /// Casita anónima para otras paradas del autobús: solo muestra el logo de casa (sin nombres).
  Widget _buildAnonymousHousePin() {
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: SmartColors.deepBlue,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2.0),
        boxShadow: [
          BoxShadow(
            color: SmartColors.deepBlack.withValues(alpha: 0.25),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: const Icon(Icons.home_rounded, size: 15, color: Colors.white),
    );
  }

  /// Pin de la casa del padre autenticado: siempre muestra su nombre y el icono de casita destacado.
  Widget _buildCurrentSessionHomePin({required String studentName}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: SmartColors.deepBlack.withValues(alpha: 0.90),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: SmartColors.primaryCrimson, width: 1.2),
            boxShadow: [
              BoxShadow(
                color: SmartColors.deepBlack.withValues(alpha: 0.28),
                blurRadius: 5,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Text(
            studentName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 3),
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: SmartColors.primaryCrimson,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.2),
            boxShadow: [
              BoxShadow(
                color: SmartColors.primaryCrimson.withValues(alpha: 0.40),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: const Icon(Icons.home_rounded, size: 16, color: Colors.white),
        ),
      ],
    );
  }

  // Controles flotantes sobre el mapa
  Widget _buildMapFloatingControls({bool isMobile = false}) {
    return Positioned(
      top: isMobile ? 70 : 24,
      right: 20,
      child: Column(
        children: [
          NeumorphicBox(
            isPill: true,
            padding: const EdgeInsets.all(12),
            onTap: _zoomIn,
            child: const Icon(Icons.add_rounded, size: 20, color: SmartColors.deepBlack),
          ),
          const SizedBox(height: 10),
          NeumorphicBox(
            isPill: true,
            padding: const EdgeInsets.all(12),
            onTap: _zoomOut,
            child: const Icon(Icons.remove_rounded, size: 20, color: SmartColors.deepBlack),
          ),
          const SizedBox(height: 14),
          NeumorphicBox(
            isPill: true,
            isDark: true,
            padding: const EdgeInsets.all(12),
            onTap: _centerOnBus,
            child: const Icon(Icons.directions_bus_rounded, size: 20, color: SmartColors.vibrantCyan),
          ),
          const SizedBox(height: 10),
          NeumorphicBox(
            isPill: true,
            padding: const EdgeInsets.all(12),
            onTap: () {
              setState(() {
                _showSchools = !_showSchools;
              });
            },
            child: Icon(
              Icons.school_rounded,
              size: 20,
              color: _showSchools ? SmartColors.primaryCrimson : SmartColors.smartGray,
            ),
          ),
          const SizedBox(height: 10),
          NeumorphicBox(
            isPill: true,
            padding: const EdgeInsets.all(12),
            onTap: _syncData,
            child: isUpdating
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: SmartColors.deepBlue),
                  )
                : const Icon(Icons.my_location_rounded, size: 20, color: SmartColors.deepBlue),
          ),
          const SizedBox(height: 10),
          NeumorphicBox(
            isPill: true,
            padding: const EdgeInsets.all(12),
            onTap: () {
              _openBusLiveCameraModal(_liveBus);
            },
            child: const Icon(Icons.videocam_rounded, size: 20, color: SmartColors.primaryCrimson),
          ),
        ],
      ),
    );
  }

  // Panel lateral telemático (Desktop)
  Widget _buildTelematicsPanel(dynamic bus, {required bool isDesktop}) {
    return Container(
      decoration: BoxDecoration(
        color: SmartColors.neuBackground,
        border: Border(
          right: BorderSide(color: SmartColors.neuBorder.withValues(alpha: 0.7), width: 1.5),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          child: _buildTelematicsPanelContent(bus, isDesktop: isDesktop),
        ),
      ),
    );
  }

  // Contenido interno del panel telemático
  Widget _buildTelematicsPanelContent(dynamic bus, {required bool isDesktop}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Barra superior de acciones
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            NeumorphicBox(
              isPill: true,
              padding: const EdgeInsets.all(10),
              onTap: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go('/student_home');
                }
              },
              child: const Icon(Icons.arrow_back_rounded, size: 18, color: SmartColors.deepBlack),
            ),
            NeumorphicBox(
              isPill: true,
              isDark: true,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
                  Text(
                    '${_liveBus?.code ?? _student?.busCode ?? 'BUS-01'} • ${(_liveBus?.status ?? 'EN VIVO').toUpperCase()}',
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                      color: SmartColors.ghostWhite,
                    ),
                  ),
                ],
              ),
            ),
            NeumorphicBox(
              isPill: true,
              padding: const EdgeInsets.all(10),
              onTap: _syncData,
              child: const Icon(Icons.refresh_rounded, size: 18, color: SmartColors.deepBlack),
            ),
          ],
        ),

        const SizedBox(height: 22),

        // Ficha del Conductor & Score Circular (Inspirado en la imagen de referencia)
        NeumorphicBox(
          padding: const EdgeInsets.all(18),
          borderRadius: BorderRadius.circular(24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bus?.driverName ?? 'Conductor asignado',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: SmartColors.deepBlack,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_liveBus?.routeName ?? _student?.busCode ?? 'Ruta Escolar'} • ${_student?.schoolName ?? 'Colegio asignado'}',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: SmartColors.smartGray,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          '${_routeDistanceKm.toStringAsFixed(1)} km',
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: SmartColors.deepBlue,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: SmartColors.smartLightGreen,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '+ 0.28',
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: SmartColors.smartGreen,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // Dial Circular Neumórfico de Driver Score / Puntualidad
              _buildDriverScoreDial(score: "4.85", label: "SCORE"),
            ],
          ),
        ),

        const SizedBox(height: 14),

        // Banner de Alerta / Estado Técnico
        NeumorphicBox(
          isInset: true,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          borderRadius: BorderRadius.circular(16),
          child: Row(
            children: [
              const Icon(Icons.verified_user_rounded, color: SmartColors.smartGreen, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Inspección telemática al día // Enlace GPS 4G',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: SmartColors.deepBlack,
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // Selector de Pestañas: Tracking, Colegios, Analytics, Detalles
        Row(
          children: [
            _buildTabPill('Tracking'),
            const SizedBox(width: 6),
            _buildTabPill('Colegios'),
            const SizedBox(width: 6),
            _buildTabPill('Analytics'),
            const SizedBox(width: 6),
            _buildTabPill('Detalles'),
          ],
        ),

        const SizedBox(height: 18),

        // Contenido según la pestaña seleccionada
        if (_activeTab == 'Tracking') ...[
          // Tarjeta de la Unidad / Bus Escolar
          _buildBusVehicleCard(bus),

          const SizedBox(height: 16),

          // Selector rápido de Colegios de Penonomé
          _buildQuickSchoolsRow(),

          const SizedBox(height: 18),

          // Timeline de Paradas e Incidencias en tiempo real
          Text(
            'LÍNEA DE TIEMPO & EVENTOS',
            style: GoogleFonts.jetBrainsMono(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: SmartColors.smartGray,
            ),
          ),
          const SizedBox(height: 12),
          _buildStopTimeline(),
        ] else if (_activeTab == 'Colegios') ...[
          _buildPenonomeSchoolsView(),
        ] else if (_activeTab == 'Analytics') ...[
          _buildAnalyticsView(bus),
        ] else ...[
          _buildDetailsView(bus),
        ],

        const SizedBox(height: 24),

        // Botón de acción principal
        NeumorphicBox(
          isDark: true,
          borderRadius: BorderRadius.circular(999),
          padding: const EdgeInsets.symmetric(vertical: 16),
          onTap: () => context.push('/eta/${widget.routeCode}/${widget.stopCode}'),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.timer_outlined, color: SmartColors.vibrantCyan, size: 18),
              const SizedBox(width: 10),
              Text(
                'VER TIEMPO ESTIMADO (ETA)',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: SmartColors.ghostWhite,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 36),
      ],
    );
  }

  // Dial Circular de Score (reproduciendo la foto de referencia)
  Widget _buildDriverScoreDial({required String score, required String label}) {
    return Container(
      width: 80,
      height: 80,
      decoration: BoxDecoration(
        color: SmartColors.ghostWhite,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Colors.white,
            offset: const Offset(-3, -3),
            blurRadius: 6,
          ),
          BoxShadow(
            color: SmartColors.deepBlue.withValues(alpha: 0.12),
            offset: const Offset(3, 4),
            blurRadius: 8,
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 72,
            height: 72,
            child: CircularProgressIndicator(
              value: 0.88,
              strokeWidth: 4.5,
              backgroundColor: SmartColors.neuInset,
              valueColor: const AlwaysStoppedAnimation<Color>(SmartColors.vibrantCyan),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                score,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: SmartColors.deepBlack,
                ),
              ),
              Text(
                label,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 8,
                  fontWeight: FontWeight.w700,
                  color: SmartColors.smartGray,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // Píldora de Pestaña
  Widget _buildTabPill(String title) {
    final isSelected = _activeTab == title;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _activeTab = title),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
          decoration: BoxDecoration(
            color: isSelected ? SmartColors.deepBlack : SmartColors.neuInset,
            borderRadius: BorderRadius.circular(14),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: SmartColors.deepBlack.withValues(alpha: 0.2),
                      offset: const Offset(0, 3),
                      blurRadius: 6,
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: Text(
            title,
            style: GoogleFonts.plusJakartaSans(
              fontSize: title == 'Colegios' ? 10.5 : 11,
              fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
              color: isSelected
                  ? (title == 'Colegios' ? SmartColors.primaryCrimson : SmartColors.vibrantCyan)
                  : SmartColors.smartGray,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  // Tarjeta de Centro de Control y Telemetría del Vehículo Escolar (Inspirado en la referencia automotriz)
  Widget _buildBusVehicleCard(dynamic bus) {
    return NeumorphicBox(
      padding: const EdgeInsets.all(18),
      borderRadius: BorderRadius.circular(26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header técnico superior
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: SmartColors.deepBlack,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${_liveBus?.code ?? _student?.busCode ?? 'BUS-01'} // COLEGIAL',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                          color: SmartColors.ghostWhite,
                        ),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'TELEMETRÍA EN VIVO',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 8.5,
                        fontWeight: FontWeight.w700,
                        color: SmartColors.smartGray,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: SmartColors.smartLightGreen,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: SmartColors.smartGreen,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'ACTIVO',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: SmartColors.smartGreen,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Visualización 3D del Vehículo Colegial con Sombra de Contacto
          Center(
            child: SizedBox(
              height: 145,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // Sombra elíptica realista en el piso
                  Positioned(
                    bottom: 4,
                    child: Container(
                      width: 210,
                      height: 18,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(100),
                        boxShadow: [
                          BoxShadow(
                            color: SmartColors.deepBlack.withValues(alpha: 0.28),
                            blurRadius: 16,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Imagen del autobús colegial amarillo
                  Image.asset(
                    'assets/images/colegial_bus.png',
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) {
                      return const Icon(
                        Icons.directions_bus_rounded,
                        size: 80,
                        color: SmartColors.deepBlue,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 10),

          // Ficha del Vehículo y Conductor (Placa | Modelo | Conductor)
          NeumorphicBox(
            isInset: true,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
            borderRadius: BorderRadius.circular(18),
            child: Row(
              children: [
                Expanded(
                  child: _buildMetricCol(
                    label: 'PLACA',
                    subLabel: 'MATRÍCULA',
                    value: bus?.plate ?? 'Sin placa',
                    icon: Icons.confirmation_number_outlined,
                  ),
                ),
                Container(
                  width: 1,
                  height: 32,
                  color: SmartColors.deepBlue.withValues(alpha: 0.12),
                ),
                Expanded(
                  child: _buildMetricCol(
                    label: 'MODELO',
                    subLabel: 'VEHÍCULO',
                    value: bus?.model ?? 'Toyota HiAce',
                    icon: Icons.directions_bus_outlined,
                  ),
                ),
                Container(
                  width: 1,
                  height: 32,
                  color: SmartColors.deepBlue.withValues(alpha: 0.12),
                ),
                Expanded(
                  child: _buildMetricCol(
                    label: 'CONDUCTOR',
                    subLabel: 'OPERADOR',
                    value: bus?.driverName ?? 'Juan Pérez',
                    icon: Icons.person_outline_rounded,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Botón para Transmisión en Vivo de Cámara Interna del Busito
          NeumorphicBox(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
            borderRadius: BorderRadius.circular(18),
            onTap: () => _openBusLiveCameraModal(bus),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: SmartColors.primaryCrimson.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.videocam_rounded,
                    color: SmartColors.primaryCrimson,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'CÁMARA INTERNA',
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                              color: SmartColors.deepBlack,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: SmartColors.primaryCrimson,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 4,
                                  height: 4,
                                  decoration: const BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  'LIVE',
                                  style: GoogleFonts.jetBrainsMono(
                                    fontSize: 7.5,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Ver situación en vivo dentro del busito',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: SmartColors.smartGray,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 13,
                  color: SmartColors.deepBlue,
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Información de la Ruta Escolar del Estudiante
          NeumorphicBox(
            borderRadius: BorderRadius.circular(18),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        'TRAYECTO DEL ESTUDIANTE',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                          color: SmartColors.deepBlue,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: SmartColors.smartLightGreen,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'EN CURSO',
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 8.5,
                          fontWeight: FontWeight.w800,
                          color: SmartColors.smartGreen,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.route_rounded, size: 16, color: SmartColors.vibrantCyan),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Casa de ${_student?.name ?? 'Estudiante'} ➔ ${_student?.schoolName ?? 'Colegio asignado'}',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: SmartColors.deepBlack,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${_liveBus?.seatsOccupied ?? 0} de ${_liveBus?.capacity ?? 16} cupos • ETA aprox. ${AppConstants.calculateEtaMinutes(distanceKm: _routeDistanceKm, speedKmH: _liveBus?.currentSpeedKmH ?? 30)} min',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: SmartColors.smartGray,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Barra de turnos y franja horaria original de la jornada escolar
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildTimelineHour('06:00'),
              _buildTimelineHour('08:00'),
              _buildTimelineHour('10:00'),
              _buildTimelineHour('12:00'),
              _buildTimelineHour('14:00'),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Row(
              children: [
                Expanded(flex: 3, child: Container(height: 7, color: SmartColors.deepBlue)),
                Expanded(flex: 2, child: Container(height: 7, color: SmartColors.vibrantCyan)),
                Expanded(flex: 1, child: Container(height: 7, color: SmartColors.primaryCrimson)),
                Expanded(flex: 4, child: Container(height: 7, color: SmartColors.neuInset)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCol({
    required String label,
    required String subLabel,
    required String value,
    IconData? icon,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 9.5, color: SmartColors.smartGray),
              const SizedBox(width: 3),
            ],
            Text(
              subLabel,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 7.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
                color: SmartColors.smartGray,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: SmartColors.deepBlack,
            ),
          ),
        ),
        const SizedBox(height: 1),
        Text(
          label,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 8,
            fontWeight: FontWeight.w700,
            color: SmartColors.deepBlue.withValues(alpha: 0.8),
          ),
        ),
      ],
    );
  }

  Widget _buildTimelineHour(String label) {
    return Text(
      label,
      style: GoogleFonts.jetBrainsMono(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        color: SmartColors.smartGray,
      ),
    );
  }

  // Timeline de Paradas e Incidencias (como en la foto de referencia)
  Widget _buildStopTimeline() {
    return Column(
      children: [
        _buildTimelineItem(
          time: '06:45',
          title: 'Salida de Terminal Central',
          subtitle: 'Inicio de recorrido matutino',
          badgeText: 'On time',
          badgeColor: SmartColors.smartGreen,
          icon: Icons.check_circle_rounded,
          isCompleted: true,
          isLast: false,
        ),
        _buildTimelineItem(
          time: '07:05',
          title: 'Residencial Las Palmas',
          subtitle: 'Abordaron 4 estudiantes',
          badgeText: 'On time',
          badgeColor: SmartColors.smartGreen,
          icon: Icons.check_circle_rounded,
          isCompleted: true,
          isLast: false,
        ),
        _buildTimelineItem(
          time: '07:18',
          title: 'Cruce Av. Central',
          subtitle: 'Desaceleración preventiva por semáforo',
          badgeText: 'Evento en ruta',
          badgeColor: SmartColors.primaryCrimson,
          icon: Icons.warning_amber_rounded,
          isCompleted: false,
          isLast: false,
        ),
        _buildTimelineItem(
          time: 'Origen',
          title: 'Tu Domicilio: ${(_student?.pickupAddress.trim().isNotEmpty ?? false) ? _student!.pickupAddress : 'Casa de ${_student?.name ?? 'Estudiante'}'}',
          subtitle: 'Punto de recogida de ${_student?.name ?? 'tu hijo(a)'}',
          badgeText: _student?.status.displayName ?? 'En espera',
          badgeColor: SmartColors.vibrantCyan,
          icon: Icons.radio_button_checked_rounded,
          isCurrent: true,
          isCompleted: false,
          isLast: false,
        ),
        _buildTimelineItem(
          time: 'Destino',
          title: '${_student?.schoolName ?? 'Colegio asignado'} (Destino)',
          subtitle: 'Llegada programada a puerta escolar (${_routeDistanceKm.toStringAsFixed(1)} km)',
          badgeText: 'Final',
          badgeColor: SmartColors.deepBlue,
          icon: Icons.school_rounded,
          isCompleted: false,
          isLast: true,
        ),
      ],
    );
  }

  Widget _buildTimelineItem({
    required String time,
    required String title,
    required String subtitle,
    required String badgeText,
    required Color badgeColor,
    required IconData icon,
    bool isCompleted = false,
    bool isCurrent = false,
    bool isLast = false,
  }) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Hora
          SizedBox(
            width: 44,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                time,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: isCurrent ? SmartColors.deepBlack : SmartColors.smartGray,
                ),
              ),
            ),
          ),

          // Eje vertical y nodo
          Column(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: isCurrent
                      ? SmartColors.vibrantCyan
                      : (isCompleted ? SmartColors.ghostWhite : SmartColors.neuInset),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isCurrent ? SmartColors.deepBlack : badgeColor,
                    width: 2,
                  ),
                ),
                child: Icon(
                  icon,
                  size: 12,
                  color: isCurrent ? SmartColors.deepBlack : badgeColor,
                ),
              ),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 2,
                    color: isCompleted ? SmartColors.deepBlue.withValues(alpha: 0.3) : SmartColors.neuBorder,
                  ),
                ),
            ],
          ),

          const SizedBox(width: 12),

          // Tarjeta del evento
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: NeumorphicBox(
                padding: const EdgeInsets.all(12),
                borderRadius: BorderRadius.circular(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 12.5,
                              fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w700,
                              color: SmartColors.deepBlack,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badgeText,
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: badgeColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 11,
                        color: SmartColors.smartGray,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Vista de Analytics
  Widget _buildAnalyticsView(dynamic bus) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _buildMetricTile(
                title: 'VELOCIDAD PROM.',
                value: '42 km/h',
                trend: '+4%',
                icon: Icons.speed_rounded,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildMetricTile(
                title: 'EFICIENCIA',
                value: '96.2%',
                trend: 'Óptima',
                icon: Icons.eco_rounded,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildMetricTile(
                title: 'FRENADAS BRUSCAS',
                value: '1 evento',
                trend: 'Bajo',
                icon: Icons.warning_amber_rounded,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildMetricTile(
                title: 'DISTANCIA RESTANTE',
                value: '4.8 km',
                trend: '14 min',
                icon: Icons.navigation_rounded,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMetricTile({
    required String title,
    required String value,
    required String trend,
    required IconData icon,
  }) {
    return NeumorphicBox(
      padding: const EdgeInsets.all(14),
      borderRadius: BorderRadius.circular(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: SmartColors.smartGray,
                ),
              ),
              Icon(icon, size: 16, color: SmartColors.deepBlue),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: SmartColors.deepBlack,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            trend,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: SmartColors.smartGreen,
            ),
          ),
        ],
      ),
    );
  }

  // Vista de Detalles
  Widget _buildDetailsView(dynamic bus) {
    return NeumorphicBox(
      padding: const EdgeInsets.all(16),
      borderRadius: BorderRadius.circular(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'DATOS DEL SERVICIO ESCOLAR',
            style: GoogleFonts.jetBrainsMono(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: SmartColors.deepBlack,
            ),
          ),
          const SizedBox(height: 12),
          _buildDetailRow('Estudiante:', _student?.name ?? 'Sin asignar'),
          _buildDetailRow(
            'Domicilio:',
            (_student?.pickupAddress.trim().isNotEmpty ?? false)
                ? _student!.pickupAddress
                : 'Sin configurar',
          ),
          _buildDetailRow('Unidad:', bus?.code ?? _student?.busCode ?? 'Sin asignar'),
          _buildDetailRow('Capacidad:', '${bus?.capacity ?? 16} plazas escolares'),
          _buildDetailRow('Colegio destino:', _student?.schoolName ?? 'Sin asignar'),
        ],
      ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 12,
              color: SmartColors.smartGray,
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: SmartColors.deepBlack,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Marcador de Bus sobre el Mapa
  Widget _buildBusMarker({required String code, required String label, required bool isActive}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: SmartColors.deepBlack,
            borderRadius: BorderRadius.circular(999),
            boxShadow: [
              BoxShadow(
                color: SmartColors.deepBlack.withValues(alpha: 0.35),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: isActive ? SmartColors.vibrantCyan : SmartColors.smartGray,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                code,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  color: SmartColors.ghostWhite,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 2),
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: isActive ? SmartColors.deepBlue : SmartColors.smartGray,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: SmartColors.deepBlack.withValues(alpha: 0.3),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: const Icon(
            Icons.directions_bus_rounded,
            color: SmartColors.vibrantCyan,
            size: 20,
          ),
        ),
      ],
    );
  }

  // Pin de Ubicación Estilizado para Casa, Parada y Escuela
  Widget _buildLocationPin({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color pinColor,
    bool isMobile = false,
  }) {
    if (isMobile) {
      return Tooltip(
        message: '$title • $subtitle',
        triggerMode: TooltipTriggerMode.tap,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: pinColor,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.2),
            boxShadow: [
              BoxShadow(
                color: SmartColors.deepBlack.withValues(alpha: 0.25),
                blurRadius: 5,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Icon(icon, size: 15, color: Colors.white),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: SmartColors.ghostWhite,
            borderRadius: BorderRadius.circular(8),
            boxShadow: [
              BoxShadow(
                color: SmartColors.deepBlack.withValues(alpha: 0.18),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
            border: Border.all(color: pinColor.withValues(alpha: 0.4), width: 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                  color: SmartColors.deepBlack,
                ),
              ),
              Text(
                subtitle,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 7.5,
                  fontWeight: FontWeight.w600,
                  color: SmartColors.smartGray,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 2),
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: pinColor,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: [
              BoxShadow(
                color: SmartColors.deepBlack.withValues(alpha: 0.25),
                blurRadius: 4,
              ),
            ],
          ),
          child: Icon(icon, size: 12, color: Colors.white),
        ),
      ],
    );
  }

  // Marcador con Punto Rojo y etiqueta para los Colegios de Penonomé
  Widget _buildSchoolRedPointMarker(SchoolLocation school, {bool isSelected = false}) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedSchool = school;
        });
        _mapController.move(LatLng(school.latitude, school.longitude), 16.8);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Píldora identificadora con el nombre del colegio
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
            decoration: BoxDecoration(
              color: isSelected ? SmartColors.deepBlack : Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: SmartColors.primaryCrimson,
                width: isSelected ? 1.8 : 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: SmartColors.primaryCrimson.withValues(alpha: isSelected ? 0.35 : 0.20),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 5.5,
                  height: 5.5,
                  decoration: const BoxDecoration(
                    color: SmartColors.primaryCrimson,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    school.shortName,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      color: isSelected ? Colors.white : const Color(0xFF0F172A),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          // Punto Rojo (con halo translúcido y relieve blanco)
          Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: SmartColors.primaryCrimson.withValues(alpha: 0.25),
                ),
              ),
              Container(
                width: 13,
                height: 13,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: SmartColors.primaryCrimson,
                  border: Border.all(color: Colors.white, width: 2.0),
                  boxShadow: [
                    BoxShadow(
                      color: SmartColors.primaryCrimson.withValues(alpha: 0.65),
                      blurRadius: 5,
                      spreadRadius: 1,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // Ficha flotante sobre el mapa cuando un colegio está seleccionado
  Widget _buildSelectedSchoolOverlay() {
    final school = _selectedSchool!;
    return NeumorphicBox(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      borderRadius: BorderRadius.circular(20),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: SmartColors.primaryCrimson.withValues(alpha: 0.12),
              shape: BoxShape.circle,
              border: Border.all(color: SmartColors.primaryCrimson, width: 1.5),
            ),
            child: const Center(
              child: Icon(Icons.school_rounded, color: SmartColors.primaryCrimson, size: 18),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: SmartColors.primaryCrimson,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'PUNTO ROJO // PENONOMÉ',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: SmartColors.primaryCrimson,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  school.name,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: SmartColors.deepBlack,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  school.address,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 11,
                    color: SmartColors.smartGray,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: () {
              _mapController.move(LatLng(school.latitude, school.longitude), 17.2);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: SmartColors.deepBlack,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.my_location_rounded, size: 14, color: SmartColors.vibrantCyan),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () => setState(() => _selectedSchool = null),
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: SmartColors.neuInset,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.close_rounded, size: 16, color: SmartColors.smartGray),
            ),
          ),
        ],
      ),
    );
  }

  // Fila de chips rápidos para los 9 Colegios de Penonomé (Pestaña Tracking)
  Widget _buildQuickSchoolsRow() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'COLEGIOS DE PENONOMÉ (9)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: SmartColors.smartGray,
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => setState(() => _activeTab = 'Colegios'),
              child: Text(
                'VER LISTA >',
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: SmartColors.primaryCrimson,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: AppConstants.penonomeSchools.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final school = AppConstants.penonomeSchools[index];
              final isSelected = _selectedSchool?.id == school.id;
              return GestureDetector(
                onTap: () {
                  setState(() => _selectedSchool = school);
                  _mapController.move(LatLng(school.latitude, school.longitude), 16.8);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: isSelected ? SmartColors.deepBlack : Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected ? SmartColors.primaryCrimson : const Color(0xFFE2E8F0),
                      width: isSelected ? 1.5 : 1.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.04),
                        blurRadius: 4,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: SmartColors.primaryCrimson,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        school.shortName,
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: isSelected ? Colors.white : const Color(0xFF1E293B),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // Vista completa de los 9 Colegios de Penonomé en el Panel Telemático
  Widget _buildPenonomeSchoolsView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'COLEGIOS DE PENONOMÉ',
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                    color: SmartColors.smartGray,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '9 instituciones mapeadas',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: SmartColors.deepBlack,
                  ),
                ),
              ],
            ),
            GestureDetector(
              onTap: () {
                _mapController.move(const LatLng(8.5135, -80.3530), 14.3);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: SmartColors.deepBlack,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.zoom_out_map_rounded, size: 14, color: SmartColors.vibrantCyan),
                    const SizedBox(width: 6),
                    Text(
                      'VER TODOS',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: SmartColors.ghostWhite,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Lista de instituciones
        ...AppConstants.penonomeSchools.map((school) {
          final isSelected = _selectedSchool?.id == school.id;
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GestureDetector(
              onTap: () {
                setState(() => _selectedSchool = school);
                _mapController.move(LatLng(school.latitude, school.longitude), 16.8);
              },
              child: NeumorphicBox(
                padding: const EdgeInsets.all(14),
                borderRadius: BorderRadius.circular(18),
                isInset: isSelected,
                child: Row(
                  children: [
                    // Punto rojo identificador con halo
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: SmartColors.primaryCrimson,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [
                          BoxShadow(
                            color: SmartColors.primaryCrimson.withValues(alpha: 0.5),
                            blurRadius: 4,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            school.name,
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: SmartColors.deepBlack,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            school.address,
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: SmartColors.smartGray,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: SmartColors.neuInset,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              school.type,
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: SmartColors.deepBlue,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: isSelected ? SmartColors.primaryCrimson : SmartColors.ghostWhite,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isSelected
                              ? SmartColors.primaryCrimson
                              : SmartColors.neuDarkShadow.withValues(alpha: 0.1),
                        ),
                      ),
                      child: Icon(
                        Icons.my_location_rounded,
                        size: 15,
                        color: isSelected ? Colors.white : SmartColors.deepBlack,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
      ],
    );
  }

  // Chip Flotante de Estado en Ruta (como en la foto de referencia)
  Widget _buildFloatingStatusChip({
    required String text,
    required IconData icon,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: bgColor.withValues(alpha: 0.4),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Diálogo Modal de Conexión y Visualización de Cámara Interna del Autobús Colegial
class _BusLiveCameraDialog extends StatefulWidget {
  final dynamic bus;

  const _BusLiveCameraDialog({required this.bus});

  @override
  State<_BusLiveCameraDialog> createState() => _BusLiveCameraDialogState();
}

class _BusLiveCameraDialogState extends State<_BusLiveCameraDialog> {
  bool _isConnecting = true;
  double _connectionProgress = 0.25;
  String _statusText = 'Iniciando enlace satelital 4G con el busito...';
  String _stepText = 'Paso 1 de 3: Calibrando telemetría remota';
  int _activeCamIndex = 0;
  bool _isMuted = false;
  Timer? _clockTimer;
  String _liveClock = '';

  final List<String> _cameraAngles = [
    'CAM-01 [PASILLO CENTRAL]',
    'CAM-02 [PUERTA DE ACCESO]',
    'CAM-03 [CABINA CONDUCTOR]',
  ];

  @override
  void initState() {
    super.initState();
    _updateClock();
    _startSimulatedConnection();
  }

  void _updateClock() {
    final now = DateTime.now();
    _liveClock =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
  }

  void _startSimulatedConnection() {
    // Paso 1: Enlace en progreso
    Future.delayed(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      setState(() {
        _connectionProgress = 0.60;
        _statusText = 'Verificando túnel de video seguro y permisos telemáticos...';
        _stepText = 'Paso 2 de 3: Autenticando canal cifrado';
      });
    });

    // Paso 2: Sincronizando streaming
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      setState(() {
        _connectionProgress = 0.90;
        _statusText = 'Sincronizando transmisión en directo con la cabina escolar...';
        _stepText = 'Paso 3 de 3: Conexión establecida con éxito';
      });
    });

    // Paso 3: Conectado a la cámara interior
    Future.delayed(const Duration(milliseconds: 2300), () {
      if (!mounted) return;
      setState(() {
        _connectionProgress = 1.0;
        _isConnecting = false;
      });

      _clockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() => _updateClock());
      });
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isConnecting) {
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: NeumorphicBox(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          borderRadius: BorderRadius.circular(26),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header badge telemático
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: SmartColors.deepBlack,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: SmartColors.vibrantCyan,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'SMARTROUTE EYE // TELEMETRÍA',
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                          color: SmartColors.ghostWhite,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 24),

                // Radar animado con ícono de cámara y progreso
                Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 90,
                      height: 90,
                      child: CircularProgressIndicator(
                        value: _connectionProgress,
                        strokeWidth: 4.5,
                        backgroundColor: SmartColors.neuInset,
                        valueColor: const AlwaysStoppedAnimation<Color>(SmartColors.vibrantCyan),
                      ),
                    ),
                    Container(
                      width: 68,
                      height: 68,
                      decoration: BoxDecoration(
                        color: SmartColors.deepBlue.withValues(alpha: 0.08),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.videocam_rounded,
                        size: 32,
                        color: SmartColors.primaryCrimson,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 22),

                Text(
                  'Conectando con el bus ${widget.bus?.code ?? 'BUS-01'}...',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: SmartColors.deepBlack,
                  ),
                ),

                const SizedBox(height: 8),

                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: SmartColors.neuInset,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    'PLACA: ${widget.bus?.plate ?? '--'}  •  MODELO: ${widget.bus?.model ?? 'Unidad escolar'}  •  CONDUCTOR: ${widget.bus?.driverName ?? 'Sin asignar'}',
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: SmartColors.deepBlue,
                    ),
                  ),
                ),

                const SizedBox(height: 18),

                Text(
                  _statusText,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: SmartColors.smartGray,
                  ),
                ),

                const SizedBox(height: 14),

                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: _connectionProgress,
                    minHeight: 6,
                    backgroundColor: SmartColors.neuInset,
                    valueColor: const AlwaysStoppedAnimation<Color>(SmartColors.vibrantCyan),
                  ),
                ),

                const SizedBox(height: 8),

                Text(
                  _stepText,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: SmartColors.smartGray,
                  ),
                ),

                const SizedBox(height: 20),

                NeumorphicBox(
                  isPill: true,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  onTap: () => Navigator.of(context).pop(),
                  child: Text(
                    'Cancelar enlace',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: SmartColors.primaryCrimson,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Vista Conectada: Transmisión en Tiempo Real de la Cámara Interior
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: NeumorphicBox(
        padding: const EdgeInsets.all(18),
        borderRadius: BorderRadius.circular(26),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Barra superior: Estado en vivo, Identificación y Botón de cierre
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: SmartColors.primaryCrimson,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'EN VIVO',
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.8,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '${widget.bus?.code ?? 'SIN BUS'} • ${widget.bus?.model ?? 'Unidad Escolar'} [${widget.bus?.plate ?? '--'}]',
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: SmartColors.deepBlack,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: SmartColors.neuInset,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.access_time_rounded, size: 12, color: SmartColors.deepBlue),
                            const SizedBox(width: 4),
                            Text(
                              _liveClock,
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: SmartColors.deepBlack,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      NeumorphicBox(
                        isPill: true,
                        padding: const EdgeInsets.all(8),
                        onTap: () => Navigator.of(context).pop(),
                        child: const Icon(Icons.close_rounded, size: 18, color: SmartColors.deepBlack),
                      ),
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 14),

              // Monitor de Video CCTV Interior del Autobús
              ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  color: Colors.black,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Imagen de seguridad interior realista
                        Image.asset(
                          'assets/images/bus_interior_cctv.jpg',
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) {
                            return Container(
                              color: SmartColors.deepBlack,
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.videocam_rounded, color: SmartColors.vibrantCyan, size: 48),
                                    const SizedBox(height: 8),
                                    Text(
                                      'Transmisión en directo en línea',
                                      style: GoogleFonts.plusJakartaSans(color: Colors.white, fontSize: 13),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),

                        // Gradiente de contraste para datos HUD
                        Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.65),
                                Colors.transparent,
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.75),
                              ],
                              stops: const [0.0, 0.22, 0.78, 1.0],
                            ),
                          ),
                        ),

                        // HUD Superior de Grabación y Cámara
                        Positioned(
                          top: 12,
                          left: 14,
                          right: 14,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: const BoxDecoration(
                                      color: Colors.red,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'REC [HD 1080p 30fps]',
                                    style: GoogleFonts.jetBrainsMono(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                      shadows: const [Shadow(blurRadius: 4, color: Colors.black)],
                                    ),
                                  ),
                                ],
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.6),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: Colors.white24, width: 0.8),
                                ),
                                child: Text(
                                  _cameraAngles[_activeCamIndex],
                                  style: GoogleFonts.jetBrainsMono(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: SmartColors.vibrantCyan,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // HUD Inferior con Conductor, Velocidad y Estado
                        Positioned(
                          bottom: 12,
                          left: 14,
                          right: 14,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'COND: ${widget.bus?.driverName ?? 'Juan Pérez'} // CABINA SEGURA',
                                    style: GoogleFonts.jetBrainsMono(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                      shadows: const [Shadow(blurRadius: 4, color: Colors.black)],
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'ESTUDIANTES: ${widget.bus?.seatsOccupied ?? 8} / ${widget.bus?.capacity ?? 14}  •  VELOCIDAD: 38 KM/H',
                                    style: GoogleFonts.jetBrainsMono(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w600,
                                      color: SmartColors.vibrantCyan,
                                      shadows: const [Shadow(blurRadius: 4, color: Colors.black)],
                                    ),
                                  ),
                                ],
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: SmartColors.smartGreen.withValues(alpha: 0.9),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.check_circle_outline_rounded, size: 12, color: Colors.white),
                                    const SizedBox(width: 4),
                                    Text(
                                      'SITUACIÓN NORMAL',
                                      style: GoogleFonts.jetBrainsMono(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // Controles: Conmutador de ángulos de cámara y audio
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: List.generate(_cameraAngles.length, (index) {
                        final isSelected = _activeCamIndex == index;
                        return GestureDetector(
                          onTap: () {
                            setState(() => _activeCamIndex = index);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Conmutando a ${_cameraAngles[index]}',
                                  style: GoogleFonts.plusJakartaSans(fontWeight: FontWeight.w600),
                                ),
                                duration: const Duration(seconds: 1),
                                behavior: SnackBarBehavior.floating,
                                backgroundColor: SmartColors.deepBlack,
                              ),
                            );
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: isSelected ? SmartColors.deepBlack : SmartColors.neuInset,
                              borderRadius: BorderRadius.circular(10),
                              border: isSelected
                                  ? Border.all(color: SmartColors.vibrantCyan, width: 1.2)
                                  : null,
                            ),
                            child: Text(
                              _cameraAngles[index].replaceAll(RegExp(r'\[.*\]'), '').trim(),
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 10,
                                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                                color: isSelected ? SmartColors.vibrantCyan : SmartColors.deepBlack,
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),

                  const SizedBox(width: 10),

                  NeumorphicBox(
                    isPill: true,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    onTap: () {
                      setState(() => _isMuted = !_isMuted);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            _isMuted ? 'Micrófono de cabina silenciado' : 'Micrófono de cabina en vivo activado',
                            style: GoogleFonts.plusJakartaSans(fontWeight: FontWeight.w600),
                          ),
                          duration: const Duration(seconds: 1),
                          behavior: SnackBarBehavior.floating,
                          backgroundColor: SmartColors.deepBlack,
                        ),
                      );
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                          size: 16,
                          color: _isMuted ? SmartColors.primaryCrimson : SmartColors.deepBlue,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _isMuted ? 'MUTE' : 'AUDIO',
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: SmartColors.deepBlack,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
