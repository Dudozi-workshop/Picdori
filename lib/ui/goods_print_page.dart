import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../core/goods_print.dart';
import '../services/photo_importer.dart';
import 'picdori_bento.dart';

class GoodsPrintPage extends StatefulWidget {
  const GoodsPrintPage({super.key});

  @override
  State<GoodsPrintPage> createState() => _GoodsPrintPageState();
}

class _Artwork {
  _Artwork(this.image, this.original);
  final ui.Image image;
  final Size original;
  GoodsCrop crop = const GoodsCrop();
  int quantity = 1;
}

class _GoodsPrintPageState extends State<GoodsPrintPage> {
  static const maxDesigns = 8;
  final _picker = ImagePicker();
  final _art = <_Artwork>[];
  GoodsProfile _profile = const GoodsProfile();
  int _selected = 0;
  bool _verified = false;
  bool _editing = true;
  bool _busy = false;
  int _profileEpoch = 0;

  int get _total => _art.fold(0, (sum, a) => sum + a.quantity);
  _Artwork? get _active => _art.isEmpty ? null : _art[_selected];

  File _profileFile(Directory folder) =>
      File('${folder.path}/goods_print_profile_v1.json');

  @override
  void initState() {
    super.initState();
    _restoreProfile();
  }

  Future<void> _restoreProfile() async {
    final epoch = _profileEpoch;
    try {
      final file = _profileFile(await getApplicationSupportDirectory());
      if (!await file.exists()) return;
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final v = (data['mm'] as List<dynamic>)
          .map((n) => (n as num).toDouble())
          .toList();
      if (!mounted || epoch != _profileEpoch || v.length != 6) return;
      final profile = _fromValues(v);
      if (!profile.valid) return;
      setState(() {
        _profile = profile;
        _verified = data['verified'] == true;
      });
    } catch (_) {
      // Invalid or unavailable local settings leave the safe trial profile.
    }
  }

  static GoodsProfile _fromValues(List<double> v) => GoodsProfile(
    diameter: v[0],
    hole: v[1],
    firstX: v[2],
    firstY: v[3],
    pitchX: v[4],
    pitchY: v[5],
  );

  Future<void> _persistProfile() async {
    try {
      final file = _profileFile(await getApplicationSupportDirectory());
      await file.writeAsString(
        jsonEncode({'mm': _profile.values, 'verified': _verified}),
        flush: true,
      );
    } catch (_) {
      if (mounted) _message('이 기기에 규격을 저장하지 못했어요.');
    }
  }

  void _message(String value) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(value)));
    }
  }

  Future<void> _choosePhoto({bool replace = false}) async {
    if (_busy || (!replace && _art.length == maxDesigns)) return;
    setState(() => _busy = true);
    try {
      final file = await _picker.pickImage(source: ImageSource.gallery);
      if (file == null) return;
      final source = await PhotoImporter.fromPicked(file);
      final original = Size(source.width.toDouble(), source.height.toDouble());
      final codec = await ui.instantiateImageCodec(
        source.bytes,
        targetWidth: source.width >= source.height
            ? math.min(1600, source.width)
            : null,
        targetHeight: source.height > source.width
            ? math.min(1600, source.height)
            : null,
      );
      ui.Image bitmap;
      try {
        bitmap = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
      if (!mounted) {
        bitmap.dispose();
        return;
      }
      final artwork = _Artwork(bitmap, original);
      setState(() {
        if (replace && _active != null) {
          artwork.quantity = _active!.quantity;
          final old = _art[_selected];
          _art[_selected] = artwork;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => old.image.dispose(),
          );
        } else {
          _art.add(artwork);
          _selected = _art.length - 1;
        }
      });
    } on PhotoImportException catch (e) {
      _message(e.message);
    } catch (_) {
      _message('사진을 열지 못했어요. 다른 사진을 골라 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export({required bool pdf, bool proof = true}) async {
    if (_busy ||
        (pdf && (_total == 0 || _total > goodsCapacity)) ||
        (!pdf && _active == null) ||
        (!proof && !_verified)) {
      return;
    }
    setState(() => _busy = true);
    final profile = _profile;
    try {
      final Uint8List bytes;
      if (pdf) {
        bytes = await buildGoodsPdf(
          profile: profile,
          placements: goodsPlacements(_art.map((a) => a.quantity).toList()),
          render: (i) => renderGoodsDisc(
            _art[i].image,
            _art[i].crop,
            profile,
            white: true,
          ),
          proof: proof,
        );
      } else {
        final a = _active!;
        final image = await renderGoodsDisc(a.image, a.crop, profile);
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) throw StateError('PNG export failed.');
          bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        } finally {
          image.dispose();
        }
      }
      if (!mounted) return;
      final name = pdf
          ? (proof ? 'picdori_A4_TEST' : 'picdori_A4_PRINT')
          : 'picdori_CD_preview';
      final saved = await FileSaver.instance.saveAs(
        name: name,
        bytes: bytes,
        fileExtension: pdf ? 'pdf' : 'png',
        mimeType: pdf ? MimeType.pdf : MimeType.png,
      );
      if (saved != null && saved.isNotEmpty) _message('파일을 저장했어요.');
    } catch (_) {
      _message('저장하지 못했어요. 저장 공간을 확인한 뒤 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _profileSettings() async {
    final result = await showModalBottomSheet<GoodsProfile>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ProfileSheet(initial: _profile),
    );
    if (!mounted || result == null) return;
    setState(() {
      _profileEpoch++;
      _profile = result;
      _verified = false;
    });
    await _persistProfile();
  }

  Future<void> _confirmPhysicalProof() async {
    if (_verified) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('실물과 맞는지 확인했나요?'),
        content: const Text(
          '일반 A4에 실제 크기 100%로 인쇄한 뒤, 50 mm 눈금과 '
          '라벨지 첫 칸·마지막 칸 중심, 실제 CD 구멍 위치가 맞을 때만 확인해 주세요. '
          '용지나 프린터를 바꾸면 다시 확인하세요.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('아직 확인 전'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('실물 일치 확인'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    setState(() {
      _profileEpoch++;
      _verified = true;
    });
    await _persistProfile();
  }

  @override
  void dispose() {
    for (final a in _art) {
      a.image.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = _active;
    final count = _total;
    final canExport = count > 0 && count <= goodsCapacity && !_busy;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('굿즈 출력'),
          actions: [
            IconButton(
              onPressed: _busy ? null : _profileSettings,
              tooltip: '용지 규격 보정',
              icon: const Icon(Icons.tune),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 30),
                children: [
                  Text(
                    '미니 CD 출력실',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 6),
                  const Text('사진을 맞추고 수량을 고른 뒤 A4 PDF로 저장해요.'),
                  const SizedBox(height: 14),
                  Card(
                    color: _verified ? PicdoriColors.sage : PicdoriColors.peach,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _verified
                                ? '이 기기에서 실물 확인한 규격'
                                : '시험용 규격 · 일반 A4에만 출력',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '원형 ${_profile.diameter.toStringAsFixed(1)} mm · '
                            '홀 ${_profile.hole.toStringAsFixed(1)} mm · A4 24칸',
                          ),
                          if (!_verified)
                            const Text(
                              '기본 칸 위치와 홀은 가안이에요. 실물을 대조한 후 인쇄용 PDF를 열 수 있어요.',
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '01  사진과 구도',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _busy || _art.length == maxDesigns
                            ? null
                            : () => _choosePhoto(),
                        icon: const Icon(Icons.add_photo_alternate_outlined),
                        label: const Text('사진 추가'),
                      ),
                      if (a != null)
                        OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _choosePhoto(replace: true),
                          child: const Text('선택 사진 교체'),
                        ),
                    ],
                  ),
                  if (a != null) ...[
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (var i = 0; i < _art.length; i++)
                          ChoiceChip(
                            label: Text('도안 ${i + 1}'),
                            selected: _selected == i,
                            onSelected: _busy
                                ? null
                                : (_) => setState(() => _selected = i),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      children: [
                        ChoiceChip(
                          label: const Text('편집'),
                          selected: _editing,
                          onSelected: _busy
                              ? null
                              : (_) => setState(() => _editing = true),
                        ),
                        ChoiceChip(
                          label: const Text('완성 모습'),
                          selected: !_editing,
                          onSelected: _busy
                              ? null
                              : (_) => setState(() => _editing = false),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final side = math.min(constraints.maxWidth, 260.0);
                        return Center(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: ColoredBox(
                              color: PicdoriColors.oatmeal,
                              child: GestureDetector(
                                onPanUpdate: !_editing || _busy
                                    ? null
                                    : (details) {
                                        setState(
                                          () => a.crop = a.crop.drag(
                                            details.delta,
                                            Size(
                                              a.image.width.toDouble(),
                                              a.image.height.toDouble(),
                                            ),
                                            side,
                                          ),
                                        );
                                      },
                                child: CustomPaint(
                                  size: Size.square(side),
                                  painter: _DiscPainter(a, _profile, _editing),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    if (_editing) ...[
                      const Text('끌어서 위치 옮기기 · 아래로 확대'),
                      Slider(
                        value: a.crop.zoom,
                        min: 1,
                        max: 3,
                        onChanged: _busy
                            ? null
                            : (v) => setState(
                                () => a.crop = GoodsCrop(
                                  zoom: v,
                                  x: a.crop.x,
                                  y: a.crop.y,
                                ),
                              ),
                      ),
                    ],
                    Text(
                      '유효 해상도 ${a.crop.effectiveDpi(a.original, _profile.diameter)} DPI'
                      '${a.crop.effectiveDpi(a.original, _profile.diameter) < goodsTargetDpi ? ' · 권장 300 DPI 미만' : ''}',
                    ),
                    Wrap(
                      spacing: 7,
                      runSpacing: 4,
                      children: [
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () =>
                                    setState(() => a.crop = const GoodsCrop()),
                          child: const Text('구도 초기화'),
                        ),
                        TextButton(
                          onPressed: _busy ? null : () => _export(pdf: false),
                          child: const Text('확인용 PNG'),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () {
                                  setState(() {
                                    _art.removeAt(_selected);
                                    _selected = _art.isEmpty
                                        ? 0
                                        : math.min(_selected, _art.length - 1);
                                  });
                                  WidgetsBinding.instance.addPostFrameCallback(
                                    (_) => a.image.dispose(),
                                  );
                                },
                          child: const Text('도안 빼기'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  Text(
                    '02  A4 배치',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  for (final (i, item) in _art.indexed)
                    Row(
                      children: [
                        Expanded(child: Text('도안 ${i + 1}')),
                        IconButton(
                          tooltip: '도안 ${i + 1} 수량 줄이기',
                          onPressed: _busy || item.quantity == 0
                              ? null
                              : () => setState(() => item.quantity--),
                          icon: const Icon(Icons.remove_circle_outline),
                        ),
                        Text('${item.quantity}개'),
                        IconButton(
                          tooltip: '도안 ${i + 1} 수량 늘리기',
                          onPressed: _busy || item.quantity >= goodsCapacity
                              ? null
                              : () => setState(() => item.quantity++),
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                      ],
                    ),
                  Text(
                    count > goodsCapacity
                        ? '$count개 · 한 장은 24개까지 가능해요.'
                        : '$count / 24칸 사용',
                    key: const ValueKey('goods-count'),
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 300),
                      child: AspectRatio(
                        aspectRatio:
                            goodsSheetSize.width / goodsSheetSize.height,
                        child: CustomPaint(
                          painter: _SheetPainter(
                            _art,
                            _profile,
                            count > goodsCapacity,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_busy) const LinearProgressIndicator(),
                  FilledButton(
                    onPressed: canExport ? () => _export(pdf: true) : null,
                    child: const Text('검수용 PDF 저장'),
                  ),
                  if (_verified)
                    OutlinedButton(
                      onPressed: canExport
                          ? () => _export(pdf: true, proof: false)
                          : null,
                      child: const Text('인쇄용 PDF 저장'),
                    )
                  else
                    TextButton(
                      onPressed: _busy ? null : _confirmPhysicalProof,
                      child: const Text('일반지 검수 후 인쇄용 열기'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DiscPainter extends CustomPainter {
  _DiscPainter(this.art, this.profile, this.editing) : crop = art.crop;
  final _Artwork art;
  final GoodsCrop crop;
  final GoodsProfile profile;
  final bool editing;
  @override
  void paint(Canvas canvas, Size size) => paintGoodsDisc(
    canvas,
    Offset.zero & size,
    art.image,
    crop,
    profile,
    editing: editing,
  );
  @override
  bool shouldRepaint(covariant _DiscPainter old) =>
      old.art != art ||
      old.crop != crop ||
      old.profile != profile ||
      old.editing != editing;
}

class _SheetPainter extends CustomPainter {
  _SheetPainter(this.art, this.profile, this.overflow);
  final List<_Artwork> art;
  final GoodsProfile profile;
  final bool overflow;
  @override
  void paint(Canvas canvas, Size size) {
    final border = Paint()
      ..color = const Color(0xffc9c8c0)
      ..style = PaintingStyle.stroke;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    canvas.drawRect(Offset.zero & size, border);
    final scale = size.width / goodsSheetSize.width;
    final batch = [
      for (final a in art)
        for (var i = 0; i < a.quantity; i++) a,
    ];
    for (final (i, p) in profile.centers.indexed) {
      final box = Rect.fromCircle(
        center: p * scale,
        radius: profile.diameter * scale / 2,
      );
      if (!overflow && i < batch.length) {
        final a = batch[i];
        paintGoodsDisc(canvas, box, a.image, a.crop, profile);
      }
      canvas.drawOval(box, border);
    }
  }

  @override
  bool shouldRepaint(covariant _SheetPainter oldDelegate) => true;
}

class _ProfileSheet extends StatefulWidget {
  const _ProfileSheet({required this.initial});
  final GoodsProfile initial;
  @override
  State<_ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<_ProfileSheet> {
  final _form = GlobalKey<FormState>();
  late final List<TextEditingController> _controllers = widget.initial.values
      .map((v) => TextEditingController(text: v.toString()))
      .toList();
  static const labels = [
    '디스크 외경',
    '중앙 홀 지름',
    '첫 칸 중심 X',
    '첫 칸 중심 Y',
    '가로 칸 간격',
    '세로 칸 간격',
  ];
  String? _error;

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        20,
        18,
        22 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('라벨지 위치 보정', style: Theme.of(context).textTheme.titleLarge),
            const Text(
              '왼쪽 위 기준의 중심 위치예요. 4열 × 6행에서만 사용하세요. '
              '값을 바꾸면 인쇄용이 다시 잠깁니다.',
            ),
            for (final (i, controller) in _controllers.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextFormField(
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: labels[i],
                    suffixText: 'mm',
                  ),
                  validator: (s) => double.tryParse(s ?? '')?.isFinite == true
                      ? null
                      : '숫자를 입력해 주세요.',
                ),
              ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () {
                if (!_form.currentState!.validate()) return;
                final p = _GoodsPrintPageState._fromValues(
                  _controllers.map((c) => double.parse(c.text)).toList(),
                );
                if (!p.valid) {
                  setState(
                    () => _error = '칸이 겹치거나 A4 영역을 벗어났어요. 외경, 간격과 중심을 확인해 주세요.',
                  );
                  return;
                }
                Navigator.pop(context, p);
              },
              child: const Text('시험 규격 저장'),
            ),
          ],
        ),
      ),
    ),
  );
}
