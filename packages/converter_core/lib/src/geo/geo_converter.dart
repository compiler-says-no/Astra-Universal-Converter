import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../formats.dart';

/// GeoJSON / KML / GPX 与表格（CSV / XLSX）互转。
///
/// 点要素完整保留；线与面只保留首个坐标，并在说明中标注原始几何类型。
class GeoConverter {
  static const List<String> columns = [
    'name',
    'latitude',
    'longitude',
    'description',
  ];

  static List<List<String>> parse(Uint8List input, FileFormat format) {
    final text = utf8.decode(input, allowMalformed: true);
    try {
      switch (format) {
        case FileFormat.geojson:
          return _parseGeoJson(text);
        case FileFormat.kml:
          return _parseKml(text);
        case FileFormat.gpx:
          return _parseGpx(text);
        default:
          throw FormatException('${format.label} 不是地理数据格式。');
      }
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('${format.label} 解析失败：$error');
    }
  }

  /// 从 CSV/XLSX 表格中识别经纬度列，整理为标准地理表格。
  static List<List<String>> fromRows(List<List<String>> rows) {
    if (rows.isEmpty) {
      throw const FormatException('表格为空，无法识别经纬度列。');
    }
    final header = rows.first.map((e) => e.trim().toLowerCase()).toList();
    int find(List<String> names) =>
        header.indexWhere((name) => names.contains(name));
    final nameIndex = find(const ['name', '名称', '标题', 'title']);
    final latIndex = find(const ['latitude', 'lat', '纬度']);
    final lonIndex = find(const ['longitude', 'lon', 'lng', '经度']);
    final descIndex = find(const ['description', 'desc', '描述', '备注']);
    if (latIndex < 0 || lonIndex < 0) {
      throw const FormatException(
        '地理转换需要表格包含经纬度列（latitude/longitude 或 纬度/经度）。',
      );
    }
    final result = <List<String>>[columns];
    for (final row in rows.skip(1)) {
      final lat = latIndex < row.length ? row[latIndex].trim() : '';
      final lon = lonIndex < row.length ? row[lonIndex].trim() : '';
      if (lat.isEmpty && lon.isEmpty) continue;
      final latValue = double.tryParse(lat);
      final lonValue = double.tryParse(lon);
      if (latValue == null ||
          lonValue == null ||
          latValue < -90 ||
          latValue > 90 ||
          lonValue < -180 ||
          lonValue > 180) {
        throw FormatException('经纬度无效：$lat, $lon');
      }
      result.add([
        nameIndex >= 0 && nameIndex < row.length ? row[nameIndex] : '',
        latValue.toString(),
        lonValue.toString(),
        descIndex >= 0 && descIndex < row.length ? row[descIndex] : '',
      ]);
    }
    if (result.length == 1) {
      throw const FormatException('表格中没有有效的地理坐标行。');
    }
    return result;
  }

  static String write(List<List<String>> rows, FileFormat target) {
    final points = _points(rows);
    switch (target) {
      case FileFormat.geojson:
        return _writeGeoJson(points);
      case FileFormat.kml:
        return _writeKml(points);
      case FileFormat.gpx:
        return _writeGpx(points);
      case FileFormat.json:
        return const JsonEncoder.withIndent('  ').convert({
          'type': 'FeatureCollection',
          'features': [
            for (final point in points)
              {
                'type': 'Feature',
                'properties': {
                  'name': point.name,
                  'description': point.description,
                },
                'geometry': {
                  'type': 'Point',
                  'coordinates': [point.lon, point.lat],
                },
              },
          ],
        });
      default:
        throw FormatException('${target.label} 不是地理输出格式。');
    }
  }

  static List<_GeoPoint> _points(List<List<String>> rows) {
    final result = <_GeoPoint>[];
    for (final row in rows.skip(1)) {
      if (row.length < 3) continue;
      final lat = double.tryParse(row[1].trim());
      final lon = double.tryParse(row[2].trim());
      if (lat == null || lon == null) continue;
      result.add(
        _GeoPoint(
          row[0],
          lat,
          lon,
          row.length > 3 ? row[3] : '',
        ),
      );
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // 解析
  // ---------------------------------------------------------------------------

  static List<List<String>> _parseGeoJson(String text) {
    final data = jsonDecode(text);
    final features = <dynamic>[];
    if (data is Map) {
      if (data['type'] == 'FeatureCollection' && data['features'] is List) {
        features.addAll(data['features'] as List);
      } else if (data['type'] == 'Feature') {
        features.add(data);
      } else if (data['type'] is String && data['coordinates'] != null) {
        features.add({'type': 'Feature', 'properties': {}, 'geometry': data});
      } else {
        throw const FormatException('GeoJSON 需要 FeatureCollection 或 Feature。');
      }
    } else {
      throw const FormatException('GeoJSON 顶层必须是对象。');
    }
    final rows = <List<String>>[columns];
    for (final feature in features) {
      if (feature is! Map) continue;
      final properties = feature['properties'] is Map
          ? (feature['properties'] as Map)
          : const {};
      final geometry = feature['geometry'];
      if (geometry is! Map) continue;
      final type = geometry['type']?.toString() ?? '';
      final coordinate = _firstCoordinate(geometry['coordinates']);
      if (coordinate == null) continue;
      final name = (properties['name'] ?? properties['title'] ?? '').toString();
      var description =
          (properties['description'] ?? properties['desc'] ?? '').toString();
      if (type != 'Point' && type.isNotEmpty) {
        description = description.isEmpty
            ? '原始几何：$type（仅保留首个坐标）'
            : '$description（原始几何：$type，仅保留首个坐标）';
      }
      rows.add([
        name,
        coordinate.$2.toString(),
        coordinate.$1.toString(),
        description,
      ]);
    }
    if (rows.length == 1) {
      throw const FormatException('GeoJSON 中没有可转换的坐标点。');
    }
    return rows;
  }

  static (double, double)? _firstCoordinate(dynamic coordinates) {
    if (coordinates is List && coordinates.isNotEmpty) {
      final first = coordinates.first;
      if (first is num && coordinates.length >= 2 && coordinates[1] is num) {
        return (first.toDouble(), (coordinates[1] as num).toDouble());
      }
      return _firstCoordinate(first);
    }
    return null;
  }

  static List<List<String>> _parseKml(String text) {
    final document = XmlDocument.parse(text);
    final rows = <List<String>>[columns];
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.local != 'Placemark') continue;
      final name = _childText(element, 'name');
      final description = _childText(element, 'description');
      final coordinatesElement = _descendant(element, 'coordinates');
      if (coordinatesElement == null) continue;
      final coordinate = _firstPair(coordinatesElement.innerText);
      if (coordinate == null) continue;
      rows.add([
        name,
        coordinate.$2.toString(),
        coordinate.$1.toString(),
        description,
      ]);
    }
    if (rows.length == 1) {
      throw const FormatException('KML 中没有可转换的坐标点。');
    }
    return rows;
  }

  static List<List<String>> _parseGpx(String text) {
    final document = XmlDocument.parse(text);
    final rows = <List<String>>[columns];
    for (final element in document.descendants.whereType<XmlElement>()) {
      final name = element.name.local;
      if (name != 'wpt' && name != 'rtept' && name != 'trkpt') continue;
      final lat = double.tryParse(element.getAttribute('lat') ?? '');
      final lon = double.tryParse(element.getAttribute('lon') ?? '');
      if (lat == null || lon == null) continue;
      final title = _childText(element, 'name');
      final description =
          _childText(element, 'desc').isNotEmpty ? _childText(element, 'desc') : _childText(element, 'description');
      rows.add([title, lat.toString(), lon.toString(), description]);
    }
    if (rows.length == 1) {
      throw const FormatException('GPX 中没有可转换的坐标点。');
    }
    return rows;
  }

  static String _childText(XmlElement element, String localName) {
    for (final child in element.childElements) {
      if (child.name.local == localName) return child.innerText.trim();
    }
    return '';
  }

  static XmlElement? _descendant(XmlElement element, String localName) {
    for (final child in element.descendants.whereType<XmlElement>()) {
      if (child.name.local == localName) return child;
    }
    return null;
  }

  static (double, double)? _firstPair(String text) {
    for (final part in text.trim().split(RegExp(r'\s+'))) {
      final values = part.split(',');
      if (values.length >= 2) {
        final lon = double.tryParse(values[0]);
        final lat = double.tryParse(values[1]);
        if (lon != null && lat != null) return (lon, lat);
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 输出
  // ---------------------------------------------------------------------------

  static String _writeGeoJson(List<_GeoPoint> points) {
    return const JsonEncoder.withIndent('  ').convert({
      'type': 'FeatureCollection',
      'features': [
        for (final point in points)
          {
            'type': 'Feature',
            'properties': {
              'name': point.name,
              'description': point.description,
            },
            'geometry': {
              'type': 'Point',
              'coordinates': [point.lon, point.lat],
            },
          },
      ],
    });
  }

  static String _writeKml(List<_GeoPoint> points) {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8"');
    builder.element('kml', nest: () {
      builder.attribute('xmlns', 'http://www.opengis.net/kml/2.2');
      builder.element('Document', nest: () {
        for (final point in points) {
          builder.element('Placemark', nest: () {
            builder.element('name', nest: point.name);
            if (point.description.isNotEmpty) {
              builder.element('description', nest: point.description);
            }
            builder.element('Point', nest: () {
              builder.element(
                'coordinates',
                nest: '${point.lon},${point.lat},0',
              );
            });
          });
        }
      });
    });
    return builder.buildDocument().toXmlString(pretty: true, indent: '  ');
  }

  static String _writeGpx(List<_GeoPoint> points) {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8"');
    builder.element('gpx', nest: () {
      builder.attribute('version', '1.1');
      builder.attribute('creator', 'Astra Universal Converter');
      builder.attribute('xmlns', 'http://www.topografix.com/GPX/1/1');
      for (final point in points) {
        builder.element('wpt', nest: () {
          builder.attribute('lat', point.lat.toString());
          builder.attribute('lon', point.lon.toString());
          if (point.name.isNotEmpty) {
            builder.element('name', nest: point.name);
          }
          if (point.description.isNotEmpty) {
            builder.element('desc', nest: point.description);
          }
        });
      }
    });
    return builder.buildDocument().toXmlString(pretty: true, indent: '  ');
  }
}

class _GeoPoint {
  const _GeoPoint(this.name, this.lat, this.lon, this.description);

  final String name;
  final double lat;
  final double lon;
  final String description;
}
