// Opening a feature entry: the app's own page or flow, or DSH Web when the
// feature only lives there. Shared by 全部功能 and the conversation side panel.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../web/dsh_web_launcher.dart';
import '../web/web_target.dart';
import 'feature_catalog.dart';

/// Opens DSH Web on a target; tests swap it for a recorder.
typedef DshWebOpener = void Function(BuildContext context, WidgetRef ref, DshWebTarget target);

final dshWebOpenerProvider = Provider<DshWebOpener>(
  (ref) =>
      (context, ref, target) => openDshWeb(context, ref, target: target),
);

/// Opens [item] for [sessionId]: its native page, its in-app action, or its
/// official web page. [sessionId] is the conversation currently shown, or null
/// on the hub when no conversation is open.
void openFeatureItem(BuildContext context, WidgetRef ref, FeatureItem item, String? sessionId) {
  if (item.native case final page?) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page(sessionId)));
  } else if (item.action case final action?) {
    unawaited(Future.sync(() => action(context, ref, sessionId)));
  } else {
    ref.read(dshWebOpenerProvider)(context, ref, item.webFor(sessionId)!);
  }
}
