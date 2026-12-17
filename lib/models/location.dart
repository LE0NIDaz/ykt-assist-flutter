import 'dart:math' as math;

import '../core/errors.dart';

/// 位置签到状态（A15）。
class LocationState {
  LocationState({
    this.needLocationSignIn,
    this.signed,
    this.mode,
    this.checkInTimeMs,
    this.address,
    this.centerLat,
    this.centerLng,
    this.startMs,
    this.endMs,
    this.hasVerifiableTarget = false,
  });

  final bool? needLocationSignIn;
  final bool? signed;
  final String? mode;
  final int? checkInTimeMs;
  final String? address;
  final double? centerLat;
  final double? centerLng;
  final int? startMs;
  final int? endMs;

  /// 拿到完整、成对的坐标才算可以提交。
  final bool hasVerifiableTarget;

  bool get canSubmit => signed != true && hasVerifiableTarget;

  static LocationState? fromJson(Map<String, dynamic> raw) {
    final data = raw['data'] is Map ? Map<String, dynamic>.from(raw['data'] as Map) : raw;
    final session = data['session'] is Map
        ? Map<String, dynamic>.from(data['session'] as Map)
        : const <String, dynamic>{};

    // 坐标必须来自同一来源且成对完整。
    double? lat;
    double? lng;
    bool hasTarget = false;

    final sessionLat = asFiniteDouble(session['centerLat']);
    final sessionLng = asFiniteDouble(session['centerLng']);
    if (sessionLat != null && sessionLng != null) {
      lat = sessionLat;
      lng = sessionLng;
      hasTarget = true;
    } else {
      final latTop = asFiniteDouble(data['lat']);
      final lngTop = asFiniteDouble(data['lng']);
      if (latTop != null && lngTop != null) {
        lat = latTop;
        lng = lngTop;
        hasTarget = true;
      }
    }

    if (lat != null && lng != null && (!isValidLatitude(lat) || !isValidLongitude(lng))) {
      lat = null;
      lng = null;
      hasTarget = false;
    }

    final signedRaw = data['signed'];
    bool? signed;
    if (signedRaw is bool) {
      signed = signedRaw;
    } else if (signedRaw is num) {
      signed = signedRaw != 0;
    } else if (signedRaw is String) {
      final text = signedRaw.toLowerCase();
      if (text == 'true') signed = true;
      if (text == 'false') signed = false;
    }

    final needRaw = data['needLocationSignIn'];
    bool? need;
    if (needRaw is bool) need = needRaw;

    return LocationState(
      needLocationSignIn: need,
      signed: signed,
      mode: data['mode']?.toString(),
      checkInTimeMs: normalizeEpochMs(data['checkInTime']),
      address: data['address']?.toString(),
      centerLat: lat,
      centerLng: lng,
      startMs: normalizeEpochMs(data['startMs'] ?? session['startMs']),
      endMs: normalizeEpochMs(data['endedAt'] ?? data['endMs']),
      hasVerifiableTarget: hasTarget,
    );
  }
}

bool isValidLatitude(double value) => value >= -90 && value <= 90;

bool isValidLongitude(double value) => value >= -180 && value <= 180;

bool isFiniteCoordinate(double lat, double lng) =>
    lat.isFinite && lng.isFinite && isValidLatitude(lat) && isValidLongitude(lng);

/// 以中心点为圆心、radius 米为半径的圆盘内取随机点（球面距离）。
({double lat, double lng}) randomPointWithin(double lat, double lng, double radiusMeters) {
  final radius = radiusMeters.clamp(1.0, 10000.0);
  // 用圆盘均匀分布：r = R * sqrt(u)。
  final random = math.Random();
  final distance = radius * math.sqrt(random.nextDouble());
  final bearing = random.nextDouble() * 2 * math.pi;

  const earthRadius = 6378137.0;
  final angular = distance / earthRadius;
  final latRad = lat * math.pi / 180;
  final lngRad = lng * math.pi / 180;

  final newLat = math.asin(
    math.sin(latRad) * math.cos(angular) + math.cos(latRad) * math.sin(angular) * math.cos(bearing),
  );
  final newLng = lngRad +
      math.atan2(
        math.sin(bearing) * math.sin(angular) * math.cos(latRad),
        math.cos(angular) - math.sin(latRad) * math.sin(newLat),
      );

  return (lat: newLat * 180 / math.pi, lng: _normalizeLongitude(newLng * 180 / math.pi));
}

/// 距离（米），用于确认随机点仍在半径内。
double distanceInMeters(double lat1, double lng1, double lat2, double lng2) {
  const earthRadius = 6378137.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLng = (lng2 - lng1) * math.pi / 180;
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLng / 2) *
          math.sin(dLng / 2);
  return 2 * earthRadius * math.asin(math.min(1, math.sqrt(a)));
}

double _normalizeLongitude(double value) {
  var result = value;
  while (result > 180) {
    result -= 360;
  }
  while (result < -180) {
    result += 360;
  }
  return result;
}

/// 坐标输入校验，返回错误文案。
String? validateCoordinateInput(String latText, String lngText) {
  final lat = double.tryParse(latText.trim());
  final lng = double.tryParse(lngText.trim());
  if (lat == null) return '纬度必须是数字';
  if (lng == null) return '经度必须是数字';
  if (!isFiniteCoordinate(lat, lng)) return '纬度需在 -90~90，经度需在 -180~180';
  return null;
}
