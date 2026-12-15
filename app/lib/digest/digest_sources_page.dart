// 订阅源管理：开关内置源、增删自定义 RSS/Atom。服务端保存到该设备的 sources.json，
// digest.py 下一轮读取；自定义源保存前服务端会先抓一次验证。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ConsumerStatefulWidget, ConsumerState;

import '../l10n/l10n.dart';
import '../ui/settings/settings_widgets.dart';
import '../ui/shell/page_frame.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';

class DigestSourcesPage extends ConsumerStatefulWidget {
  const DigestSourcesPage({super.key});

  @override
  ConsumerState<DigestSourcesPage> createState() => _DigestSourcesPageState();
}

class _DigestSourcesPageState extends ConsumerState<DigestSourcesPage> {
  DigestSources? _data;
  Set<String> _disabled = {};
  List<DigestFeed> _feeds = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await DigestApi.loadSources();
      if (!mounted) return;
      setState(() {
        _data = data;
        _disabled = {...data.disabled};
        _feeds = [...data.feeds];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _save({Set<String>? disabled, List<DigestFeed>? feeds}) async {
    if (_saving) return;
    final nextDisabled = disabled ?? _disabled;
    final nextFeeds = feeds ?? _feeds;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final savedText = context.l10n.digestSourcesSaved;
    final savedFailed = context.l10n.digestSourcesSaveFailed;
    setState(() {
      _saving = true;
      _disabled = nextDisabled;
      _feeds = nextFeeds;
    });
    try {
      await DigestApi.saveSources(disabled: nextDisabled, feeds: nextFeeds);
      messenger?.showSnackBar(SnackBar(content: Text(savedText)));
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text(savedFailed('$e'))),
      );
      await _load();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _add() async {
    final l10n = context.l10n;
    final topics = _data?.topics ?? const <String>[];
    final name = TextEditingController();
    final url = TextEditingController();
    String topic = topics.isNotEmpty ? topics.first : '';
    final added = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setLocal) => AlertDialog(
          title: Text(l10n.digestSourcesAdd),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: name, decoration: InputDecoration(labelText: l10n.digestSourcesName)),
                TextField(
                  controller: url,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(labelText: l10n.digestSourcesUrl),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: topic.isEmpty ? null : topic,
                  decoration: InputDecoration(labelText: l10n.digestSourcesTopic),
                  items: [
                    for (final item in topics) DropdownMenuItem(value: item, child: Text(item)),
                  ],
                  onChanged: (value) => setLocal(() => topic = value ?? ''),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(l10n.commonCancel)),
            FilledButton(
              onPressed: () {
                if (name.text.trim().isEmpty || url.text.trim().isEmpty || topic.isEmpty) return;
                Navigator.pop(dialogContext, true);
              },
              child: Text(l10n.commonSave),
            ),
          ],
        ),
      ),
    );
    if (added != true || !mounted) return;
    await _save(
      feeds: [
        ..._feeds,
        DigestFeed(name: name.text.trim(), url: url.text.trim(), topic: topic),
      ],
    );
  }

  Future<void> _delete(DigestFeed feed) async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(l10n.digestSourcesDeleteConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(l10n.digestSourcesDelete)),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _save(feeds: _feeds.where((f) => f.name != feed.name).toList());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_loading) {
      return AppPage.list(title: l10n.digestSourcesTitle, children: const [SizedBox(height: 48), Center(child: CircularProgressIndicator())]);
    }
    if (_error != null) {
      return AppPage.list(
        title: l10n.digestSourcesTitle,
        children: [
          const SizedBox(height: 48),
          Center(child: Column(children: [
            Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: DshColors.of(context).textTertiary)),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: Text(l10n.commonRetry)),
          ])),
        ],
      );
    }
    final data = _data!;
    final defaultTopics = {for (final f in data.defaultFeeds) f.name: f.topic};
    final names = <String>[...data.builtin, ...data.defaultFeeds.map((f) => f.name).where((n) => !data.builtin.contains(n))];
    return AppPage.list(
      title: l10n.digestSourcesTitle,
      subtitle: Text(l10n.digestSourcesSubtitle),
      children: [
        SettingsSection(
          title: l10n.digestSourcesBuiltin,
          children: [
            for (final name in names)
              SettingsSwitchTile(
                title: name,
                subtitle: (defaultTopics[name] ?? '').isEmpty ? null : defaultTopics[name],
                value: !_disabled.contains(name),
                onChanged: _saving ? null : (on) {
                  final next = {..._disabled};
                  if (on) {
                    next.remove(name);
                  } else {
                    next.add(name);
                  }
                  _save(disabled: next);
                },
              ),
          ],
        ),
        SettingsSection(
          title: l10n.digestSourcesCustom,
          children: [
            if (_feeds.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Text(l10n.digestSourcesEmpty, style: TextStyle(color: DshColors.of(context).textTertiary)),
              ),
            for (final feed in _feeds)
              SettingsTile(
                title: feed.name,
                subtitle: '${feed.url}\n${feed.topic}',
                trailing: IconButton(
                  tooltip: l10n.digestSourcesDelete,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _saving ? null : () => _delete(feed),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton.icon(
                onPressed: _saving ? null : _add,
                icon: const Icon(Icons.add),
                label: Text(l10n.digestSourcesAdd),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
