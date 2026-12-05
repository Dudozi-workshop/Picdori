import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as im;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:picdori/core/goods_print.dart';
import 'package:picdori/main.dart';

class _FixturePicker extends ImagePickerPlatform {
  @override
  Future<LostDataResponse> getLostData() async => LostDataResponse.empty();

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    Uint8List.fromList(im.encodePng(im.Image(width: 640, height: 480))),
    name: 'sample.png',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('trial grid is bounded; invalid geometry fails', () {
    const p = GoodsProfile();
    expect(p.valid, isTrue);
    expect(p.centers, hasLength(24));
    expect(p.centers.first, const Offset(30, 28.5));
    expect(p.centers.last, const Offset(180, 268.5));
    expect(const GoodsProfile(pitchX: 39).valid, isFalse);
    expect(const GoodsProfile(firstY: 8).valid, isFalse);
    expect(const GoodsProfile(hole: double.nan).valid, isFalse);
  });

  test('crop, DPI and movement use original pixels and stay in bounds', () {
    const rectangle = Size(640, 480);
    const crop = GoodsCrop(zoom: 2);
    expect(crop.sourceRect(rectangle), const Rect.fromLTWH(200, 120, 240, 240));
    expect(crop.effectiveDpi(rectangle, 40), 152);
    final moved = crop.drag(const Offset(900, -900), rectangle, 260);
    expect(moved.sourceRect(rectangle), const Rect.fromLTWH(0, 240, 240, 240));
    expect(goodsPlacements([6, 4, 2]), [0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2]);
    expect(() => goodsPlacements([24, 1]), throwsArgumentError);
    expect(() => goodsPlacements([0]), throwsArgumentError);
  });

  testWidgets('renders a transparent hole and puts the same art on exact A4', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 100, 100),
        Paint()..color = const Color(0xffaf2311),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(100, 100);
      picture.dispose();
      try {
        const profile = GoodsProfile();
        const crop = GoodsCrop();
        final png = await renderGoodsDisc(image, crop, profile);
        try {
          final raw = (await png.toByteData())!;
          expect(png.width, 473);
          expect(raw.getUint8((236 * 473 + 236) * 4 + 3), 0);
          expect(raw.getUint8((110 * 473 + 236) * 4), 0xaf);
        } finally {
          png.dispose();
        }
        for (final proof in [true, false]) {
          final file = await buildGoodsPdf(
            profile: profile,
            placements: goodsPlacements([6, 4, 2]),
            render: (_) => renderGoodsDisc(image, crop, profile, white: true),
            proof: proof,
          );
          final pdf = latin1.decode(file);
          expect(pdf, startsWith('%PDF-1.4'));
          expect(pdf, contains('/MediaBox [0 0 595.2756 841.8898]'));
          expect(pdf.contains('(TEST ONLY - 100%)'), proof);
          expect(pdf.contains('(50 mm)'), proof);
          expect(RegExp(r'/I[012] Do Q').allMatches(pdf), hasLength(12));
          final output = Platform.environment['PICDORI_GOODS_PROOF_PATH'];
          if (proof && output != null) await File(output).writeAsBytes(file);
        }
      } finally {
        image.dispose();
      }
    });
  });

  testWidgets('home opens goods without interfering with existing tools', (
    tester,
  ) async {
    final old = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _FixturePicker();
    addTearDown(() => ImagePickerPlatform.instance = old);
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const PicdoriApp());
    await tester.pumpAndSettle();
    final entry = find.byKey(const ValueKey('picdori-home-goods'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('미니 CD 출력실'), findsOneWidget);
    expect(find.text('인쇄용 PDF 저장'), findsNothing);
    await tester.runAsync(() => tester.tap(find.text('사진 추가')));
    for (int i = 0; i < 80 && find.text('도안 1').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(find.text('도안 1'), findsWidgets);
    final plus = find.byTooltip('도안 1 수량 늘리기');
    await tester.scrollUntilVisible(plus, 250);
    await tester.tap(plus);
    await tester.pump();
    expect(find.text('2 / 24칸 사용'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('picdori-home-size')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
