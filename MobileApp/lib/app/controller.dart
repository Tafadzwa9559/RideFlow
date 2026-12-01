import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api_error.dart';
import '../core/config.dart';
import '../core/realtime.dart';
import '../core/repository.dart';
import '../shared/models.dart';

final appProvider = Provider<AppController>((ref) {
  final controller = AppController(ApiRepository());
  ref.onDispose(controller.dispose);
  return controller;
});

class AppController extends ChangeNotifier {
  AppController(this.repository);
  final TriviaRepository repository;
  bool ready = false,
      onboarded = false,
      busy = false,
      driverMode = false,
      online = false;
  String? error;
  String? errorCode;
  String? paymentMethod = 'cash-usd';
  String? paymentLabel = 'Cash';
  String currency = 'USD';
  Session? session;
  Ride? ride;
  int dataRevision = 0;
  String? historyNext;
  List<DriverOffer> offers = [];
  List<Ride> history = [];
  List<SavedAddress> savedAddresses = [];
  List<Place> recent = [];
  Ride? rebookDraft;

  void rebook(Ride previous) {
    if (driverMode || ride?.active == true) return;
    ride = null;
    rebookDraft = previous;
    notifyListeners();
  }

  String distanceLabel(int metres) {
    final miles = distanceUnit == 'mi';
    return '${(metres / (miles ? 1609.344 : 1000)).toStringAsFixed(1)} ${miles ? 'mi' : 'km'}';
  }

  Realtime? realtime;
  StreamSubscription<void>? _expiration;
  Timer? _poll, _gpsHeartbeat;
  bool _locationUploading = false;
  DateTime? _lastLocationUpload;
  StreamSubscription<Position>? _positions;
  Future<void>? _syncInFlight;
  bool _syncRequested = false;
  bool _paused = false;
  bool initializationFailed = false;
  SharedPreferences? _prefs;
  bool _disposed = false;
  ThemeMode themeMode = ThemeMode.system;
  String distanceUnit = 'km';
  String language = 'English';
  bool locationSharing = true;

  static ThemeMode _themeModeFromString(String? raw) {
    switch (raw) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      case 'system':
      default:
        return ThemeMode.system;
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  Future<bool> perform(Future<void> Function() action) async {
    if (busy) {
      return false;
    }
    busy = true;
    error = null;
    errorCode = null;
    notifyListeners();
    try {
      await action();
      return true;
    } catch (e) {
      error = apiErrorMessage(e);
      errorCode = apiErrorCode(e);
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> initialize() async {
    initializationFailed = false;
    final ok = await perform(() async {
      AppConfig.validate();
      _prefs = await SharedPreferences.getInstance();
      onboarded = _prefs!.getBool('trivia_onboarded') ?? false;
      currency = 'USD';
      themeMode = _themeModeFromString(_prefs!.getString('trivia_theme_mode'));
      distanceUnit = _prefs!.getString('trivia_distance_unit') ?? 'km';
      language = _prefs!.getString('trivia_language') ?? 'English';
      locationSharing = _prefs!.getBool('trivia_location_sharing') ?? true;
      session = await repository.restore();
      if (repository is ApiRepository) {
        _expiration = (repository as ApiRepository).expired.stream.listen((_) {
          session = null;
          ride = null;
          online = false;
          driverMode = false;
          _stopSync();
          unawaited(_stopLocationUpdates());
          savedAddresses = [];
          recent = [];
          rebookDraft = null;
          offers = [];
          history = [];
          notifyListeners();
        });
      }
      if (session != null) {
        driverMode = session?.driverStatus == DriverStatus.approved;
      }
    });
    initializationFailed = !ok;
    ready = true;
    notifyListeners();

    if (ok && session != null) {
      startSync();
      unawaited(
        sync().catchError((Object _) {
          if (session == null) return;
          error = 'Connection interrupted. Pull to refresh or retry.';
          notifyListeners();
        }),
      );
    }
  }

  Future<void> finishOnboarding() async {
    await _prefs?.setBool('trivia_onboarded', true);
    onboarded = true;
    notifyListeners();
  }

  Future<bool> login(LoginContact contact, String password) =>
      perform(() async {
        session = await repository.login(contact, password);
        driverMode = session?.driverStatus == DriverStatus.approved;
        startSync();
        unawaited(
          sync().catchError((Object _) {
            if (session == null) return;
            error = 'Connection interrupted. Pull to refresh or retry.';
            notifyListeners();
          }),
        );
      });

  Future<bool> sendOtp(String phone) =>
      perform(() => repository.requestOtp(phone));
  Future<bool> verify(
    String phone,
    String code, {
    Map<String, dynamic>? legalAcknowledgement,
  }) => perform(() async {
    session = await repository.verifyOtp(
      phone,
      code,
      legalAcknowledgement: legalAcknowledgement,
    );
    await sync();
    startSync();
  });
  Future<bool> updateProfile(String first, String last, String email) =>
      perform(() async {
        session = await repository.profile(first, last, email);
      });
  Future<void> sync() {
    if (session == null || _disposed) return Future.value();
    _syncRequested = true;
    return _syncInFlight ??= _drainSync();
  }

  Future<void> _drainSync() async {
    try {
      while (_syncRequested && session != null && !_disposed) {
        _syncRequested = false;
        await _syncOnce();
      }
    } finally {
      _syncInFlight = null;
    }
  }

  Future<void> _syncOnce() async {
    final identity = session;
    final previousRide = ride;
    final results = await Future.wait([
      repository.restore(),
      repository.activeRide(),
      repository.history(),
    ]);
    final refreshed = results[0] as Session?;
    final current = results[1] as Ride?;
    final records = results[2] as List<Ride>;
    final asDriver = switch (current?.viewerRole) {
      'driver' => true,
      'passenger' => false,
      _ => driverMode,
    };
    final bidsFuture = !asDriver && current?.status == RideStatus.searching
        ? repository.offers(current!.id)
        : Future.value(<DriverOffer>[]);
    final currentSession = refreshed ?? identity;
    final isApproved = currentSession?.driverStatus == DriverStatus.approved;
    final availabilityFuture = repository is ApiRepository && isApproved
        ? repository.read('drivers/me/availability')
        : Future.value(<String, dynamic>{});
    final placesFuture = repository.read('users/me/saved-places');
    final secondary = await Future.wait([
      bidsFuture,
      availabilityFuture,
      placesFuture,
    ]);
    final bids = secondary[0] as List<DriverOffer>;
    final availability = secondary[1] as Map<String, dynamic>;
    final places = secondary[2] as Map<String, dynamic>;
    if (!identical(session, identity) || _disposed) {
      return;
    }
    if (online && !isApproved) {
      try {
        await repository.availability(false);
      } catch (_) {}
    }
    if (!identical(session, identity) || _disposed) return;
    session = currentSession;
    online =
        !_paused &&
        isApproved &&
        (availability.isEmpty
            ? online
            : {
                'online',
                'assigned',
                'arriving',
                'onTrip',
              }.contains(availability['status']));
    if (!online) {
      unawaited(_stopLocationUpdates());
    } else if (repository is ApiRepository) {
      _startLocationUpdates();
    }
    if (identical(ride, previousRide)) {
      ride = current != null
          ? current.id == previousRide?.id && current.driver == null
                ? current.copy(driver: previousRide?.driver)
                : current
          : records
                    .where(
                      (item) => item.id == previousRide?.id && !item.active,
                    )
                    .firstOrNull ??
                (previousRide?.active == false ? previousRide : null);
      driverMode = asDriver;
      offers = bids;
    }
    history = records;
    if (repository is ApiRepository) {
      historyNext = (repository as ApiRepository).historyNext;
    }
    savedAddresses = ((places['results'] as List?) ?? [])
        .map(
          (item) =>
              SavedAddress.fromJson(Map<String, dynamic>.from(item as Map)),
        )
        .toList();
    dataRevision++;
    notifyListeners();
  }

  void startSync() {
    _stopSync();
    if (repository is ApiRepository && AppConfig.websocket.isNotEmpty) {
      realtime = Realtime(
        url: AppConfig.websocket,
        ticket: () async => (repository as ApiRepository).accessToken(),
        reconcile: sync,
      )..addListener(notifyListeners);
      realtime!.connect();
    }
    if (repository is ApiRepository) {
      _poll = Timer.periodic(const Duration(seconds: 15), (_) async {
        try {
          await sync();
        } catch (_) {
          error = 'Connection interrupted. Pull to refresh or retry.';
          notifyListeners();
        }
      });
    }
  }

  void _stopSync() {
    _poll?.cancel();
    realtime?.dispose();
    realtime = null;
  }

  Future<bool> book(
    Place a,
    Place b,
    String category,
    int cents, {
    String? quoteId,
    String? requestKey,
    String? offeredCurrency,
    String? methodId,
    String? paymentPreference,
    String? passengerNote,
    int? passengerCount,
    String? luggage,
    DateTime? departureAt,
    Map<String, dynamic>? parcel,
    List<Place> stops = const [],
  }) => perform(() async {
    if ((methodId ?? paymentMethod) == null) {
      throw StateError('Choose an enabled payment method before booking.');
    }
    ride = await repository.request(
      a,
      b,
      category,
      cents,
      paymentMethod: methodId ?? paymentMethod,
      currency: offeredCurrency ?? currency,
      quoteId: quoteId,
      requestKey: requestKey,
      paymentPreference: paymentPreference,
      passengerNote: passengerNote,
      passengerCount: passengerCount,
      luggage: luggage,
      departureAt: departureAt,
      parcel: parcel,
      stops: stops,
    );
    if (category != 'Courier') {
      recent = [b, ...recent.where((p) => p.name != b.name)].take(8).toList();
    }
    await _refreshAfterRideChange();
  });
  Future<bool> accept(DriverOffer offer) => perform(() async {
    final current = ride;
    if (current == null || current.status != RideStatus.searching) {
      throw StateError('This ride no longer accepts driver offers.');
    }
    ride = (await repository.accept(
      current.id,
      offer.id,
      expectedFare: offer.cents,
    )).copy(driver: offer);
    offers = [];
    await _refreshAfterRideChange();
  });
  Future<bool> respondToRideRequest(
    Ride request, {
    required bool counter,
    int? cents,
  }) => perform(() async {
    if (request.status != RideStatus.searching) {
      throw StateError('This ride request is no longer available.');
    }
    if (counter) {
      if (cents == null) {
        throw StateError('Enter a valid counteroffer fare.');
      }
      await repository.counteroffer(request.id, cents);
    } else {
      await repository.acceptFare(request.id);
    }
    await _refreshAfterRideChange();
  });
  Future<bool> transition(RideStatus status) => perform(() async {
    ride = await repository.transition(ride!.id, status);
    await _refreshAfterRideChange();
  });

  Future<void> _refreshAfterRideChange() async {
    try {
      await sync();
    } catch (_) {
      error = 'Ride updated. Live details will refresh when the connection returns.';
    }
  }

  Future<bool> goOnline(bool value) => perform(() async {
    if (session?.driverStatus != DriverStatus.approved) {
      throw StateError('Driver approval is required.');
    }
    if (value) {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('Turn on location services before going online.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        throw StateError(
          'Location access is needed to go online. Enable it in device settings.',
        );
      }
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          timeLimit: Duration(seconds: 15),
        ),
      );
      await _uploadLocation(p);
    }
    await repository.availability(value);
    final confirmed = await repository.read('drivers/me/availability');
    online =
        confirmed['status'] == 'online' ||
        confirmed['availability'] == 'online';
    if (online && !_paused) {
      _startLocationUpdates();
    } else {
      await _stopLocationUpdates();
    }
  });

  Future<void> _stopLocationUpdates() async {
    _gpsHeartbeat?.cancel();
    _gpsHeartbeat = null;
    final positions = _positions;
    _positions = null;
    await positions?.cancel();
  }

  void _startLocationUpdates() {
    if (_positions != null) return;
    _positions =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 30,
          ),
        ).listen(
          (p) async {
            try {
              await publishPosition(p);
            } catch (_) {
              error = 'Location upload interrupted. Check your connection.';
              notifyListeners();
            }
          },
          onError: (_) {
            error = 'GPS interrupted. Check location access.';
            notifyListeners();
          },
        );
    _gpsHeartbeat = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (!online || _paused || _disposed) return;
      try {
        final p = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 10),
          ),
        );
        await publishPosition(p);
      } catch (_) {
        error = 'Fresh GPS unavailable. Driver eligibility expires without fresh locations.';
        notifyListeners();
      }
    });
  }

  Future<void> publishPosition(Position p) async {
    if (!online ||
        _paused ||
        _disposed ||
        _locationUploading ||
        session == null) {
      return;
    }
    final now = DateTime.now().toUtc();
    if (now.difference(p.timestamp.toUtc()).inSeconds > 30 ||
        (_lastLocationUpload != null &&
            now.difference(_lastLocationUpload!).inSeconds < 3)) {
      return;
    }
    _locationUploading = true;
    try {
      await _uploadLocation(p);
      _lastLocationUpload = now;
    } finally {
      _locationUploading = false;
    }
  }

  Future<void> _uploadLocation(Position position) async {
    await repository.write('drivers/me/location', {
      'latitude': position.latitude.toStringAsFixed(6),
      'longitude': position.longitude.toStringAsFixed(6),
    });
  }

  Future<bool> switchMode() => perform(() async {
    if (ride?.active == true) {
      throw StateError(
        'Complete or cancel your current trip before switching modes.',
      );
    }
    if (online) {
      await repository.availability(false);
      online = false;
      await _stopLocationUpdates();
    }
    driverMode = !driverMode;
  });
  Future<bool> logout() => perform(() async {
    await _stopLocationUpdates();
    try {
      if (online) {
        try {
          await repository.availability(false);
        } catch (_) {
          /* Local logout must still clear credentials. */
        }
      }
      await repository.logout();
    } finally {
      await _clearAccountState();
    }
  });

  Future<bool> changePassword(
    String current,
    String password,
    String confirmation,
  ) => perform(() async {
    await repository.changePassword(current, password, confirmation);
    await _clearAccountState();
  });

  Future<void> _clearAccountState() async {
    _stopSync();
    await _stopLocationUpdates();
    session = null;
    ride = null;
    history = [];
    offers = [];
    savedAddresses = [];
    recent = [];
    rebookDraft = null;
    paymentMethod = 'cash-usd';
    paymentLabel = 'Cash';
    driverMode = false;
    online = false;
  }

  void selectCurrency(String value) {
    currency = value;
    _prefs?.setString('trivia_currency', value);
    notifyListeners();
  }

  void selectPayment(String id, String label) {
    paymentMethod = id;
    paymentLabel = label;
    notifyListeners();
  }

  Future<bool> savePlace(Place place, {String? label, String? id}) =>
      perform(() async {
        await repository.write(
          id == null ? 'users/me/saved-places' : 'users/me/saved-places/$id',
          {'label': label ?? place.name, 'place': place.toJson()},
        );
        await sync();
      });

  Future<bool> removeSavedPlace(String id) => perform(() async {
    await repository.delete('users/me/saved-places/$id');
    await sync();
  });

  Future<void> moreHistory() async {
    if (historyNext == null) return;
    await perform(() async {
      final page = await repository.read(historyNext!);
      final rows = (page['results'] as List).map(
        (j) => Ride.fromJson(Map<String, dynamic>.from(j as Map)),
      );
      history = [
        ...history,
        ...rows.where((r) => !history.any((old) => old.id == r.id)),
      ];
      historyNext = page['next'] as String?;
    });
  }

  Future<void> pause() async {
    _paused = true;
    _stopSync();
    await _stopLocationUpdates();
    if (online) {
      if (ride?.active != true) {
        try {
          await repository.availability(false);
        } catch (_) {
          error = 'Could not confirm offline status. Availability must expire server-side.';
        }
      }
      online = false;
      notifyListeners();
    }
  }

  Future<void> resume() async {
    _paused = false;
    if (session != null) {
      try {
        await sync();
      } catch (_) {}
      startSync();
    }
  }

  Future<void> updateThemeMode(ThemeMode mode) async {
    themeMode = mode;
    await _prefs?.setString('trivia_theme_mode', mode.name);
    notifyListeners();
  }

  Future<void> updateDistanceUnit(String unit) async {
    distanceUnit = unit;
    await _prefs?.setString('trivia_distance_unit', unit);
    notifyListeners();
  }

  Future<void> updateLanguage(String value) async {
    language = value;
    await _prefs?.setString('trivia_language', value);
    notifyListeners();
  }

  Future<void> updateLocationSharing(bool enabled) async {
    locationSharing = enabled;
    await _prefs?.setBool('trivia_location_sharing', enabled);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopSync();
    unawaited(_stopLocationUpdates());
    _expiration?.cancel();
    if (repository is ApiRepository) {
      (repository as ApiRepository).dispose();
    }
    super.dispose();
  }
}
