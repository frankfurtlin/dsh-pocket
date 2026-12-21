// The in-app pet plays Lulu's idle loop and switches to the idle extra sheet.
// Every frame must repaint without the parent rebuilding; a missed frame shows
// the previous pose under the new one on some Android renderers.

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

void main() {
  tearDown(PetSheets.instance.clear);

  testWidgets('Lulu repaints each idle frame and the sheet switch', (tester) async {
    final pack = PetPack.parse(
      jsonDecode(File('assets/pets/lulu/pack.json').readAsStringSync()) as Map<String, Object?>,
    );
    final idle = pack.animFor(PetStateName.idle);
    final waiting = pack.animations['waiting']!;
    PetSheets.enabled = true;
    await tester.runAsync(() async {
      for (final anim in [idle, waiting]) {
        final image = await PetSheets.instance.load(pack, anim, rootBundle);
        image.dispose();
      }
    });

    final boundary = GlobalKey();
    Widget sprite(PetAnimation anim) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: RepaintBoundary(
          key: boundary,
          child: PetSprite(pack: pack, anim: anim, scale: 1),
        ),
      ),
    );

    Future<Uint8List> shot() async => (await tester.runAsync(() async {
      final render = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;

    Object? cellBoundary() => tester
        .widget<RepaintBoundary>(find.descendant(of: find.byType(PetSprite), matching: find.byType(RepaintBoundary)))
        .key;

    await tester.pumpWidget(sprite(idle));
    await tester.pump();
    final first = await shot();
    final firstKey = cellBoundary();
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).shown, idle);

    // idle's first frame lasts 280 ms; crossing it must change the painted cell
    // without PetSprite's parent doing anything.
    await tester.pump(const Duration(milliseconds: 300));
    final next = await shot();
    expect(next, isNot(equals(first)));
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).frame, 1);
    // A new cell must not reuse the previous cell's cached layer.
    expect(cellBoundary(), isNot(firstKey));
    // The previous cell must not be eligible for the raster cache on the way
    // out: HyperOS/Impeller showed it as a ghost under the next one.
    expect(
      tester
          .widget<CustomPaint>(find.descendant(of: find.byType(PetSprite), matching: find.byType(CustomPaint)))
          .willChange,
      isTrue,
    );

    // Switching to another sheet during a parent rebuild must show that sheet
    // on the same frame, not one notification later.
    await tester.pumpWidget(sprite(waiting));
    await tester.pump();
    final switched = await shot();
    expect(switched, isNot(equals(next)));
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).shown, waiting);
    expect(tester.state<PetSpriteState>(find.byType(PetSprite)).frame, 0);
  });
}
