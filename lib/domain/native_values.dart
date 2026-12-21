Map<Object?, Object?> mapValue(Object? value) {
  if (value is Map<Object?, Object?>) return value;
  if (value is Map) return Map<Object?, Object?>.from(value);
  return const {};
}

int numberValue(Object? value) =>
    value is num ? value.round() : int.tryParse('$value') ?? 0;
