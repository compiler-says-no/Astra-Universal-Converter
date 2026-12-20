import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../formats.dart';

/// STL / OBJ / GLB 之间的 3D 网格互转（纯 Dart）。
///
/// 只处理三角网格顶点：材质、纹理、UV、骨骼、动画与节点变换不保留；
/// 输出 GLB 使用无索引三角面。
class MeshConverter {
  static Uint8List convert(
    Uint8List input,
    FileFormat source,
    FileFormat target,
  ) {
    final mesh = switch (source) {
      FileFormat.stl => _parseStl(input),
      FileFormat.obj => _parseObj(input),
      FileFormat.glb => _parseGlb(input),
      _ => throw FormatException('${source.label} 不是 3D 网格格式。'),
    };
    if (mesh.isEmpty) {
      throw const FormatException('文件中没有可转换的三角网格。');
    }
    return switch (target) {
      FileFormat.stl => _writeStl(mesh),
      FileFormat.obj => _writeObj(mesh),
      FileFormat.glb => _writeGlb(mesh),
      _ => throw FormatException('${target.label} 不是 3D 网格格式。'),
    };
  }

  static bool isEmpty(Uint8List input, FileFormat source) {
    try {
      final mesh = switch (source) {
        FileFormat.stl => _parseStl(input),
        FileFormat.obj => _parseObj(input),
        FileFormat.glb => _parseGlb(input),
        _ => null,
      };
      return mesh == null || mesh.isEmpty;
    } catch (_) {
      return true;
    }
  }

  // ---------------------------------------------------------------------------
  // 解析
  // ---------------------------------------------------------------------------

  static List<List<_Vec3>> _parseStl(Uint8List input) {
    if (input.length >= 84) {
      final header = ByteData.sublistView(input);
      final count = header.getUint32(80, Endian.little);
      if (count > 0 && 84 + count * 50 == input.length) {
        final triangles = <List<_Vec3>>[];
        var offset = 84;
        for (var i = 0; i < count; i++) {
          offset += 12; // normal
          final triangle = <_Vec3>[];
          for (var v = 0; v < 3; v++) {
            triangle.add(
              _Vec3(
                header.getFloat32(offset, Endian.little),
                header.getFloat32(offset + 4, Endian.little),
                header.getFloat32(offset + 8, Endian.little),
              ),
            );
            offset += 12;
          }
          offset += 2; // attribute byte count
          triangles.add(triangle);
        }
        return triangles;
      }
    }
    final text = utf8.decode(input, allowMalformed: true);
    final vertices = <_Vec3>[];
    final triangles = <List<_Vec3>>[];
    for (final line in const LineSplitter().convert(text)) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('vertex ')) continue;
      final parts = trimmed.split(RegExp(r'\s+'));
      if (parts.length < 4) continue;
      final x = double.tryParse(parts[1]);
      final y = double.tryParse(parts[2]);
      final z = double.tryParse(parts[3]);
      if (x == null || y == null || z == null) continue;
      vertices.add(_Vec3(x, y, z));
      if (vertices.length == 3) {
        triangles.add(List.of(vertices));
        vertices.clear();
      }
    }
    return triangles;
  }

  static List<List<_Vec3>> _parseObj(Uint8List input) {
    final text = utf8.decode(input, allowMalformed: true);
    final vertices = <_Vec3>[];
    final triangles = <List<_Vec3>>[];
    for (final line in const LineSplitter().convert(text)) {
      final trimmed = line.trim();
      if (trimmed.startsWith('v ')) {
        final parts = trimmed.split(RegExp(r'\s+'));
        if (parts.length < 4) continue;
        final x = double.tryParse(parts[1]);
        final y = double.tryParse(parts[2]);
        final z = double.tryParse(parts[3]);
        if (x != null && y != null && z != null) {
          vertices.add(_Vec3(x, y, z));
        }
      } else if (trimmed.startsWith('f ')) {
        final parts = trimmed.split(RegExp(r'\s+')).skip(1).toList();
        final indices = <int>[];
        for (final part in parts) {
          final token = part.split('/').first;
          var index = int.tryParse(token);
          if (index == null || index == 0) continue;
          if (index < 0) index = vertices.length + index + 1;
          if (index >= 1 && index <= vertices.length) indices.add(index - 1);
        }
        for (var i = 1; i + 1 < indices.length; i++) {
          triangles.add([
            vertices[indices[0]],
            vertices[indices[i]],
            vertices[indices[i + 1]],
          ]);
        }
      }
    }
    return triangles;
  }

  static List<List<_Vec3>> _parseGlb(Uint8List input) {
    final data = ByteData.sublistView(input);
    if (input.length < 20) {
      throw const FormatException('GLB 文件过短或已损坏。');
    }
    if (String.fromCharCodes(input.sublist(0, 4)) != 'glTF') {
      throw const FormatException('不是有效的 GLB 文件。');
    }
    final version = data.getUint32(4, Endian.little);
    if (version != 2) {
      throw FormatException('仅支持 glTF 2.0 的 GLB（当前版本 $version）。');
    }
    var offset = 12;
    String? jsonText;
    Uint8List? binary;
    while (offset + 8 <= input.length) {
      final chunkLength = data.getUint32(offset, Endian.little);
      final chunkType = data.getUint32(offset + 4, Endian.little);
      final start = offset + 8;
      final end = start + chunkLength;
      if (end > input.length) {
        throw const FormatException('GLB 数据块长度越界，文件可能已损坏。');
      }
      final chunk = Uint8List.sublistView(input, start, end);
      if (chunkType == 0x4E4F534A) {
        jsonText = utf8.decode(chunk, allowMalformed: true);
      } else if (chunkType == 0x004E4942) {
        binary = chunk;
      }
      offset = end + ((4 - chunkLength % 4) % 4);
    }
    if (jsonText == null || binary == null) {
      throw const FormatException('GLB 缺少 JSON 或二进制数据块。');
    }
    final root = jsonDecode(jsonText);
    if (root is! Map) throw const FormatException('GLB 的 JSON 结构无效。');
    final meshes = root['meshes'];
    final accessors = root['accessors'];
    final bufferViews = root['bufferViews'];
    if (meshes is! List || accessors is! List || bufferViews is! List) {
      throw const FormatException('GLB 中没有可读取的网格数据。');
    }
    final triangles = <List<_Vec3>>[];
    for (final mesh in meshes) {
      if (mesh is! Map) continue;
      final primitives = mesh['primitives'];
      if (primitives is! List) continue;
      for (final primitive in primitives) {
        if (primitive is! Map) continue;
        final attributes = primitive['attributes'];
        if (attributes is! Map) continue;
        final positionIndex = attributes['POSITION'];
        if (positionIndex is! num) continue;
        final positions = _readAccessor(
          accessors,
          bufferViews,
          binary,
          positionIndex.toInt(),
          vectors: 3,
        );
        final vertices = <_Vec3>[
          for (var i = 0; i + 2 < positions.length; i += 3)
            _Vec3(positions[i], positions[i + 1], positions[i + 2]),
        ];
        final indexAccessor = primitive['indices'];
        if (indexAccessor is num) {
          final indices = _readAccessor(
            accessors,
            bufferViews,
            binary,
            indexAccessor.toInt(),
            vectors: 1,
          );
          for (var i = 0; i + 2 < indices.length; i += 3) {
            final a = indices[i].toInt();
            final b = indices[i + 1].toInt();
            final c = indices[i + 2].toInt();
            if (a >= 0 &&
                b >= 0 &&
                c >= 0 &&
                a < vertices.length &&
                b < vertices.length &&
                c < vertices.length) {
              triangles.add([vertices[a], vertices[b], vertices[c]]);
            }
          }
        } else {
          for (var i = 0; i + 2 < vertices.length; i += 3) {
            triangles.add([vertices[i], vertices[i + 1], vertices[i + 2]]);
          }
        }
      }
    }
    return triangles;
  }

  /// 读取 accessor 的数值列表；支持 float32 / uint8 / uint16 / uint32。
  static List<double> _readAccessor(
    List<dynamic> accessors,
    List<dynamic> bufferViews,
    Uint8List binary,
    int index, {
    required int vectors,
  }) {
    if (index < 0 || index >= accessors.length) {
      throw const FormatException('GLB accessor 索引无效。');
    }
    final accessor = accessors[index];
    if (accessor is! Map) throw const FormatException('GLB accessor 无效。');
    final bufferViewIndex = accessor['bufferView'];
    if (bufferViewIndex is! num) return const [];
    final viewIndex = bufferViewIndex.toInt();
    if (viewIndex < 0 || viewIndex >= bufferViews.length) {
      throw const FormatException('GLB bufferView 索引无效。');
    }
    final view = bufferViews[viewIndex];
    if (view is! Map) throw const FormatException('GLB bufferView 无效。');
    final count = (accessor['count'] as num?)?.toInt() ?? 0;
    final componentType = (accessor['componentType'] as num?)?.toInt() ?? 5126;
    final componentSize = switch (componentType) {
      5120 || 5121 => 1,
      5122 || 5123 => 2,
      5125 || 5126 => 4,
      _ => throw FormatException('不支持的 GLB 分量类型：$componentType'),
    };
    final elementSize = componentSize * vectors;
    final stride = (view['byteStride'] as num?)?.toInt() ?? elementSize;
    final viewOffset = (view['byteOffset'] as num?)?.toInt() ?? 0;
    final accessorOffset = (accessor['byteOffset'] as num?)?.toInt() ?? 0;
    final start = viewOffset + accessorOffset;
    final data = ByteData.sublistView(binary);
    final result = <double>[];
    for (var i = 0; i < count; i++) {
      final base = start + i * stride;
      for (var v = 0; v < vectors; v++) {
        final at = base + v * componentSize;
        if (at + componentSize > binary.length) {
          throw const FormatException('GLB 顶点数据越界，文件可能已损坏。');
        }
        switch (componentType) {
          case 5126:
            result.add(data.getFloat32(at, Endian.little));
          case 5125:
            result.add(data.getUint32(at, Endian.little).toDouble());
          case 5123:
            result.add(data.getUint16(at, Endian.little).toDouble());
          case 5121:
            result.add(data.getUint8(at).toDouble());
          case 5122:
            result.add(data.getInt16(at, Endian.little).toDouble());
          case 5120:
            result.add(data.getInt8(at).toDouble());
        }
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // 输出
  // ---------------------------------------------------------------------------

  static Uint8List _writeStl(List<List<_Vec3>> triangles) {
    final buffer = StringBuffer('solid astra\n');
    for (final triangle in triangles) {
      final normal = _normal(triangle);
      buffer.writeln(
        '  facet normal ${_num(normal.x)} ${_num(normal.y)} ${_num(normal.z)}',
      );
      buffer.writeln('    outer loop');
      for (final vertex in triangle) {
        buffer.writeln(
          '      vertex ${_num(vertex.x)} ${_num(vertex.y)} ${_num(vertex.z)}',
        );
      }
      buffer.writeln('    endloop');
      buffer.writeln('  endfacet');
    }
    buffer.writeln('endsolid astra');
    return Uint8List.fromList(utf8.encode(buffer.toString()));
  }

  static Uint8List _writeObj(List<List<_Vec3>> triangles) {
    final buffer = StringBuffer('# Astra Universal Converter\n');
    var index = 1;
    for (final triangle in triangles) {
      for (final vertex in triangle) {
        buffer.writeln('v ${_num(vertex.x)} ${_num(vertex.y)} ${_num(vertex.z)}');
      }
      buffer.writeln('f $index ${index + 1} ${index + 2}');
      index += 3;
    }
    return Uint8List.fromList(utf8.encode(buffer.toString()));
  }

  static Uint8List _writeGlb(List<List<_Vec3>> triangles) {
    final positions = Float32List(triangles.length * 9);
    var offset = 0;
    var minX = double.infinity;
    var minY = double.infinity;
    var minZ = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    var maxZ = double.negativeInfinity;
    for (final triangle in triangles) {
      for (final vertex in triangle) {
        positions[offset++] = vertex.x;
        positions[offset++] = vertex.y;
        positions[offset++] = vertex.z;
        minX = math.min(minX, vertex.x);
        minY = math.min(minY, vertex.y);
        minZ = math.min(minZ, vertex.z);
        maxX = math.max(maxX, vertex.x);
        maxY = math.max(maxY, vertex.y);
        maxZ = math.max(maxZ, vertex.z);
      }
    }
    final binary = positions.buffer.asUint8List();
    final vertexCount = triangles.length * 3;
    final json = {
      'asset': {'version': '2.0', 'generator': 'Astra Universal Converter'},
      'scene': 0,
      'scenes': [
        {
          'nodes': [0],
        },
      ],
      'nodes': [
        {'mesh': 0},
      ],
      'meshes': [
        {
          'primitives': [
            {
              'attributes': {'POSITION': 0},
              'mode': 4,
            },
          ],
        },
      ],
      'buffers': [
        {'byteLength': binary.length},
      ],
      'bufferViews': [
        {
          'buffer': 0,
          'byteOffset': 0,
          'byteLength': binary.length,
          'target': 34962,
        },
      ],
      'accessors': [
        {
          'bufferView': 0,
          'componentType': 5126,
          'count': vertexCount,
          'type': 'VEC3',
          'min': [minX, minY, minZ],
          'max': [maxX, maxY, maxZ],
        },
      ],
    };
    final jsonBytes = utf8.encode(jsonEncode(json)).toList();
    final jsonPad = (4 - jsonBytes.length % 4) % 4;
    if (jsonPad > 0) {
      jsonBytes.addAll(List.filled(jsonPad, 0x20));
    }
    final binPad = (4 - binary.length % 4) % 4;
    final total = 12 + 8 + jsonBytes.length + 8 + binary.length + binPad;
    final output = BytesBuilder(copy: false);
    final header = ByteData(12)
      ..setUint32(0, 0x46546C67, Endian.little) // glTF
      ..setUint32(4, 2, Endian.little)
      ..setUint32(8, total, Endian.little);
    output.add(header.buffer.asUint8List());
    final jsonHeader = ByteData(8)
      ..setUint32(0, jsonBytes.length, Endian.little)
      ..setUint32(4, 0x4E4F534A, Endian.little);
    output.add(jsonHeader.buffer.asUint8List());
    output.add(jsonBytes);
    final binHeader = ByteData(8)
      ..setUint32(0, binary.length + binPad, Endian.little)
      ..setUint32(4, 0x004E4942, Endian.little);
    output.add(binHeader.buffer.asUint8List());
    output.add(binary);
    if (binPad > 0) output.add(Uint8List(binPad));
    return output.toBytes();
  }

  static _Vec3 _normal(List<_Vec3> triangle) {
    final a = triangle[0];
    final b = triangle[1];
    final c = triangle[2];
    final ux = b.x - a.x;
    final uy = b.y - a.y;
    final uz = b.z - a.z;
    final vx = c.x - a.x;
    final vy = c.y - a.y;
    final vz = c.z - a.z;
    final nx = uy * vz - uz * vy;
    final ny = uz * vx - ux * vz;
    final nz = ux * vy - uy * vx;
    final length = math.sqrt(nx * nx + ny * ny + nz * nz);
    if (length == 0) return const _Vec3(0, 0, 0);
    return _Vec3(nx / length, ny / length, nz / length);
  }

  static String _num(double value) {
    if (value == value.roundToDouble() && value.abs() < 1e15) {
      return value.toInt().toString();
    }
    return value.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
}

class _Vec3 {
  const _Vec3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;
}
