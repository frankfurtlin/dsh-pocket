// Lulu's idle is intentionally a single frame: its original high-res and
// pixelated sheets were checked frame by frame and contain no ghost, but the
// live idle loop kept showing the previous pose behind the next one on the
// user's device even after layer and renderer workarounds. The static fallback
// is the agreed fix. Other animations still repaint per cell and switch sheets.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dsh_app/pets/pet_pack.dart';
import 'package:dsh_app/pets/pet_sheets.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:dsh_app/ui/pets/pet_sprite.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

PetPack _pack(String id) =>
    PetPack.parse(jsonDecode(File('assets/pets/$id/pack.json').readAsStringSync()) as Map<String, Object?>);

Widget _sprite(GlobalKey boundary, PetPack pack, PetAnimation anim) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(
    child: RepaintBoundary(
      key: boundary,
      child: PetSprite(pack: pack, anim: anim, scale: 1),
    ),
  ),
);

Future<Uint8List> _shot(WidgetTester tester, GlobalKey boundary) async =>
    (await tester.runAsync(() async {
      final render = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;

void main() {
  tearDown(PetSheets.instance.clear);

  test('Lulu idle is one frame with no idle extra; the other two idle sheets still animate', () {
    final lulu = _pack('lulu');
    final idle = lulu.animFor(PetStateName.idle);
    expect(idle.frames, hasLength(1));
    expect(idle.frames.single.i, 0);
    expect(lulu.idles, isEmpty, reason: 'waiting must not sneak back in as an idle extra');

    for (final id in ['deepy-whale', 'whale-girl']) {
      expect(_pack(id).animFor(PetStateName.idle).frames.length, greaterThan(1), reason: id);
    }
  });

  testWidgets('Lulu idle stays on the same frame and picture over time', (tester) async {
    final pack = _pack('lulu');
    final idle = pack.animFor(PetStateName.idle);
    PetSheets.enabled = true;
    await tester.runAsync(() async {
      final image = await PetSheets.instance.load(pack, idle, rootBundle);
      image.dispose();
    });

    final boundary = GlobalKey();
    await tester.pumpWidget(_sprite(boundary, pack, idle));
    await tester.pump();
    final first = await _shot(tester, boundary);

    await tester.pump(const Duration(milliseconds: 1500));
    final later = await _shot(tester, boundary);
    expect(later, equals(first));
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).frame, 0);
  });

  testWidgets('animated sheets still repaint each cell and switch sheets', (tester) async {
    final pack = _pack('lulu');
    final waiting = pack.animations['waiting']!;
    final jump = pack.animations['jump']!;
    PetSheets.enabled = true;
    await tester.runAsync(() async {
      for (final anim in [waiting, jump]) {
        final image = await PetSheets.instance.load(pack, anim, rootBundle);
        image.dispose();
      }
    });

    final boundary = GlobalKey();
    Object? cellBoundary() => tester
        .widget<RepaintBoundary>(find.descendant(of: find.byType(PetSprite), matching: find.byType(RepaintBoundary)))
        .key;

    await tester.pumpWidget(_sprite(boundary, pack, waiting));
    await tester.pump();
    final first = await _shot(tester, boundary);
    final firstKey = cellBoundary();
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).shown, waiting);
    expect(
      tester
          .widget<CustomPaint>(find.descendant(of: find.byType(PetSprite), matching: find.byType(CustomPaint)))
          .willChange,
      isTrue,
    );

    // waiting's first frame is 150 ms; crossing it must change the painted cell
    // without PetSprite's parent doing anything.
    await tester.pump(Duration(milliseconds: waiting.frames.first.ms + 30));
    final next = await _shot(tester, boundary);
    expect(next, isNot(equals(first)));
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).frame, 1);
    expect(cellBoundary(), isNot(firstKey), reason: 'a new cell must not reuse the previous cell cached layer');

    // Switching to another sheet during a parent rebuild must show that sheet
    // on the same frame, not one notification later.
    await tester.pumpWidget(_sprite(boundary, pack, jump));
    await tester.pump();
    final switched = await _shot(tester, boundary);
    expect(switched, isNot(equals(next)));
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).shown, jump);
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).frame, 0);
  });
}
