import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

const goodsSheetSize = Size(210, 297);
const goodsCapacity = 24;
const goodsTargetDpi = 300;

class GoodsProfile {
  const GoodsProfile({
    this.diameter = 40,
    this.hole = 6,
    this.firstX = 30,
    this.firstY = 28.5,
    this.pitchX = 50,
    this.pitchY = 48,
  });

  final double diameter, hole, firstX, firstY, pitchX, pitchY;

  List<Offset> get centers => List.generate(
    goodsCapacity,
    (i) => Offset(firstX + (i % 4) * pitchX, firstY + (i ~/ 4) * pitchY),
  );

  bool get valid {
    final values = [diameter, hole, firstX, firstY, pitchX, pitchY];
    if (!values.every((v) => v.isFinite) ||
        diameter < 10 ||
        diameter > 45 ||
        hole < 0 ||
        hole >= diameter - 2 ||
        pitchX < diameter ||
        pitchY < diameter) {
      return false;
    }
    final radius = diameter / 2;
    return centers.every(
      (p) =>
          p.dx - radius >= 1 &&
          p.dy - radius >= 1 &&
          p.dx + radius <= goodsSheetSize.width - 1 &&
          p.dy + radius <= goodsSheetSize.height - 1,
    );
  }

  List<double> get values => [diameter, hole, firstX, firstY, pitchX, pitchY];
}

class GoodsCrop {
  const GoodsCrop({this.zoom = 1, this.x = 0, this.y = 0});
  final double zoom, x, y;

  Rect sourceRect(Size source) {
    final side = math.min(source.width, source.height) / zoom;
    return Rect.fromLTWH(
      (source.width - side) * (x + 1) / 2,
      (source.height - side) * (y + 1) / 2,
      side,
      side,
    );
  }

  int effectiveDpi(Size original, double diameterMm) =>
      (sourceRect(original).width * 25.4 / diameterMm).floor();

  GoodsCrop drag(Offset delta, Size image, double viewport) {
    final cropSide = sourceRect(image).width;
    double axis(double position, double available, double movement) =>
        available <= 0
        ? 0
        : (position - 2 * movement * cropSide / viewport / available)
              .clamp(-1, 1)
              .toDouble();
    return GoodsCrop(
      zoom: zoom,
      x: axis(x, image.width - cropSide, delta.dx),
      y: axis(y, image.height - cropSide, delta.dy),
    );
  }
}

List<int> goodsPlacements(List<int> quantities) {
  final total = quantities.fold<int>(0, (a, b) => a + b);
  if (total <= 0 ||
      total > goodsCapacity ||
      quantities.any((n) => n < 0 || n > goodsCapacity)) {
    throw ArgumentError('A4 한 장에 1~24개만 배치할 수 있어요.');
  }
  return [
    for (final (i, n) in quantities.indexed)
      for (var copy = 0; copy < n; copy++) i,
  ];
}

/// Exactly the same crop and clipping geometry drives the part preview,
/// sheet preview, PNG and the raster embedded at physical size in PDF.
void paintGoodsDisc(
  Canvas canvas,
  Rect box,
  Image photo,
  GoodsCrop crop,
  GoodsProfile profile, {
  bool editing = false,
}) {
  final src = crop.sourceRect(
    Size(photo.width.toDouble(), photo.height.toDouble()),
  );
  final ring = Path()
    ..fillType = PathFillType.evenOdd
    ..addOval(box);
  final hole = Rect.fromCircle(
    center: box.center,
    radius: box.width * profile.hole / profile.diameter / 2,
  );
  if (profile.hole > 0) ring.addOval(hole);
  canvas.save();
  if (!editing) canvas.clipPath(ring);
  canvas.drawImageRect(
    photo,
    src,
    box,
    Paint()..filterQuality = FilterQuality.high,
  );
  canvas.restore();
  if (editing) {
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(box)
      ..addOval(box);
    if (profile.hole > 0) shade.addOval(hole);
    canvas.drawPath(shade, Paint()..color = const Color(0xb2353029));
    canvas.drawPath(
      ring,
      Paint()
        ..color = const Color(0xfffff5da)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }
}

Future<Image> renderGoodsDisc(
  Image photo,
  GoodsCrop crop,
  GoodsProfile profile, {
  bool white = false,
}) async {
  final px = (profile.diameter * goodsTargetDpi / 25.4).ceil();
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  final box = Rect.fromLTWH(0, 0, px.toDouble(), px.toDouble());
  if (white) canvas.drawRect(box, Paint()..color = const Color(0xffffffff));
  paintGoodsDisc(canvas, box, photo, crop, profile);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(px, px);
  } finally {
    picture.dispose();
  }
}

/// Canonical A4 PDF; no printed guides on an actual run.
Future<Uint8List> buildGoodsPdf({
  required GoodsProfile profile,
  required List<int> placements,
  required Future<Image> Function(int) render,
  required bool proof,
}) async {
  if (!profile.valid ||
      placements.isEmpty ||
      placements.length > goodsCapacity ||
      placements.any((i) => i < 0)) {
    throw ArgumentError('출력 규격과 수량을 확인해 주세요.');
  }
  String pt(double v) => (v * 72 / 25.4).toStringAsFixed(4);
  String position(double x, double y) =>
      '${pt(x)} ${pt(goodsSheetSize.height - y)}';
  final unique = placements.toSet().toList();
  final refs = {for (final (i, n) in unique.indexed) n: i + 5};
  final fontRef = 5 + unique.length;
  final body = StringBuffer();
  final radius = profile.diameter / 2;
  for (final (i, c) in profile.centers.indexed) {
    if (i < placements.length) {
      body.writeln(
        'q ${pt(profile.diameter)} 0 0 ${pt(profile.diameter)} '
        '${position(c.dx - radius, c.dy + radius)} cm /I${placements[i]} Do Q',
      );
    } else if (proof) {
      body.writeln(
        '0.7 G 0.4 w ${position(c.dx - radius, c.dy + radius)} '
        '${pt(profile.diameter)} ${pt(profile.diameter)} re S',
      );
    }
    if (proof) {
      body.writeln(
        '0.2 G 0.4 w ${position(c.dx - 1.5, c.dy)} m '
        '${position(c.dx + 1.5, c.dy)} l ${position(c.dx, c.dy - 1.5)} m '
        '${position(c.dx, c.dy + 1.5)} l S',
      );
    }
  }
  if (proof) {
    body.writeln(
      '${position(80, 293)} m ${position(130, 293)} l S '
      'BT /F1 7 Tf ${position(132, 294)} Td (50 mm) Tj ET '
      'BT /F1 6 Tf ${position(3, 4)} Td (TEST ONLY - 100%) Tj ET',
    );
  }
  final bytes = BytesBuilder(copy: false);
  void add(String value) => bytes.add(ascii.encode(value));
  final offsets = [0];
  void start() {
    offsets.add(bytes.length);
    add('${offsets.length - 1} 0 obj\n');
  }

  void object(String value) {
    start();
    add('$value\nendobj\n');
  }

  void stream(String dictionary, List<int> data) {
    start();
    add('<< $dictionary /Length ${data.length} >>\nstream\n');
    bytes.add(data);
    add('\nendstream\nendobj\n');
  }

  add('%PDF-1.4\n');
  object('<< /Type /Catalog /Pages 2 0 R >>');
  object('<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${pt(210)} ${pt(297)}] '
    '/Contents 4 0 R /Resources << /Font << /F1 $fontRef 0 R >> '
    '/XObject << ${refs.entries.map((e) => '/I${e.key} ${e.value} 0 R').join(' ')} >> >> >>',
  );
  stream('', ascii.encode(body.toString()));
  for (final i in unique) {
    final bitmap = await render(i);
    try {
      final rgba = await bitmap.toByteData(format: ImageByteFormat.rawRgba);
      if (rgba == null) throw StateError('Could not rasterize the label.');
      final pixels = rgba.buffer.asUint8List(
        rgba.offsetInBytes,
        rgba.lengthInBytes,
      );
      final rgb = Uint8List(bitmap.width * bitmap.height * 3);
      for (int source = 0, target = 0; source < pixels.length; source += 4) {
        rgb[target++] = pixels[source];
        rgb[target++] = pixels[source + 1];
        rgb[target++] = pixels[source + 2];
      }
      stream(
        '/Type /XObject /Subtype /Image /Width ${bitmap.width} '
        '/Height ${bitmap.height} /ColorSpace /DeviceRGB /BitsPerComponent 8 '
        '/Filter /FlateDecode',
        zlib.encode(rgb),
      );
    } finally {
      bitmap.dispose();
    }
  }
  object('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  final xref = bytes.length;
  add('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final n in offsets.skip(1)) {
    add('${n.toString().padLeft(10, '0')} 00000 n \n');
  }
  add(
    'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return bytes.takeBytes();
}
