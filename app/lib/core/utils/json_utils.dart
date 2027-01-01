/// Small, allocation-light parsers for API JSON. All of them are null safe
/// and never throw on a missing key or a wrong scalar.
int asIntOr(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

int? asIntOrNull(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

double asDoubleOr(dynamic value, [double fallback = 0]) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? fallback;
  return fallback;
}

String asStringOr(dynamic value, [String fallback = '']) {
  if (value is String) return value;
  return fallback;
}

String? asStringOrNull(dynamic value) {
  if (value is String) return value;
  return null;
}

bool asBoolOr(dynamic value, [bool fallback = false]) {
  if (value is bool) return value;
  return fallback;
}

DateTime? asDateOrNull(dynamic value) {
  if (value is String && value.isNotEmpty) return DateTime.tryParse(value)?.toUtc();
  return null;
}

Map<String, dynamic> asMapOrEmpty(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return const <String, dynamic>{};
}

List<dynamic> asListOrEmpty(dynamic value) {
  if (value is List) return value;
  return const <dynamic>[];
}
