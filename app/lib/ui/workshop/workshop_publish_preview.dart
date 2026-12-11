// The picture a submission shows in the workshop, on the 投稿 form.
//
// A pixel pet's is cut by the workshop from the first frame of its idle
// animation, so the form only asks whether to have one. The choice is handed
// to the state layer at once (setPreview): it drops the packed result and
// takes the rights tick back, because the picture is part of what is sent.
// The form's text is not touched by it.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/workshop_auth_state.dart';
import '../../state/workshop_publish_sources.dart';
import '../../state/workshop_publish_state.dart';
import '../../workshop/workshop_models.dart';
import '../../workshop/workshop_preview.dart';
import '../common/brief_notice.dart';
import '../common/list_page_row.dart';
import '../settings/settings_widgets.dart' show SettingsSection;
import 'workshop_publish_text.dart';

/// Whether this workshop takes a picture with a submission of [kind].
bool workshopTakesPreview(WorkshopAccessState access, String kind) =>
    access.capabilities?.preview?.sources.contains(workshopPreviewSources[kind]) ?? false;

/// Hands [preview] (null: no picture) to the state layer. A refusal leaves
/// everything as it was and is said once, in a notice.
bool workshopPublishSetPreview(BuildContext context, WidgetRef ref, WorkshopPreviewInput? preview) {
  if (ref.read(workshopPublishProvider.notifier).setPreview(preview)) return true;
  final l10n = context.l10n;
  final refusal = ref.read(workshopPublishProvider).error;
  showBriefNotice(context, refusal == null ? l10n.workshopErrorBusy : workshopPublishErrorText(l10n, refusal));
  return false;
}

/// The 「预览图」 group on the form: the switch for a pet's idle-frame picture.
class WorkshopPublishPreviewGroup extends ConsumerWidget {
  const WorkshopPublishPreviewGroup({super.key, required this.source, this.enabled = true});

  final WorkshopPublishSource source;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final preview = source.preview;
    if (preview == null && !workshopTakesPreview(ref.watch(workshopAccessProvider), source.kind)) {
      return const SizedBox.shrink();
    }
    final on = preview != null;
    void set(bool next) => workshopPublishSetPreview(context, ref, next ? const WorkshopPreviewInput.petIdle() : null);
    return SettingsSection(
      title: l10n.workshopPublishSectionPreview,
      children: [
        MergeSemantics(
          child: ListPageRow(
            title: l10n.workshopPublishPreviewSwitch,
            titleMaxLines: 2,
            subtitle: l10n.workshopPublishPreviewIdle,
            subtitleMaxLines: 2,
            onTap: enabled ? () => set(!on) : null,
            trailing: Switch(
              key: const ValueKey('workshop-publish-preview-switch'),
              value: on,
              onChanged: enabled ? set : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// The packed result's 「预览图」 row: what picture, if any, will be public
/// with it. [source] is the prepared metadata's preview source.
class WorkshopPublishPreviewRow extends StatelessWidget {
  const WorkshopPublishPreviewRow({super.key, required this.source});

  final String? source;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final title = l10n.workshopPublishSectionPreview;
    if (source == workshopPreviewSources['pet']) {
      return ListPageRow(title: title, value: l10n.workshopPublishReviewPreviewIdle);
    }
    return ListPageRow(title: title, value: l10n.workshopPublishReviewPreviewNone);
  }
}
