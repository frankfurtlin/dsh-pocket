import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage;
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_read_state.dart';
import 'digest_reader_page.dart';
import 'digest_tile.dart';

/// 服务端搜索全部推送历史（标题、摘要、全文提炼）；每页 20 条，滚到底再取。
class DigestSearchPage extends StatefulWidget {
  const DigestSearchPage({super.key});

  @override
  State<DigestSearchPage> createState() => _DigestSearchPageState();
}

class _DigestSearchPageState extends State<DigestSearchPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  final _readStore = DigestReadStore();
  final _swipeGroup = DigestSwipeGroup();
  Timer? _debounce;

  final List<DigestItem> _items = [];
  final Set<String> _read = {};
  final Set<String> _unread = {};
  final Set<String> _seen = {};
  DateTime? _through;
  String? _doneSummary;
  String _query = '';
  int? _nextOffset;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _readStore.load().then((ids) {
      if (mounted) setState(() => _read.addAll(ids));
    });
    _readStore.loadUnread().then((ids) {
      if (mounted) setState(() => _unread.addAll(ids));
    });
    _readStore.loadThrough().then((through) {
      if (mounted) setState(() => _through = through);
    });
    _readStore.loadDoneSummary().then((done) {
      if (mounted) setState(() => _doneSummary = done);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _controller.dispose();
    _swipeGroup.dispose();
    super.dispose();
  }

  void _onScroll() {
    final position = _scroll.hasClients ? _scroll.position : null;
    if (position == null || position.extentAfter > 500) return;
    if (!_loadingMore && _hasMore && _error == null) unawaited(_more());
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    final query = value.trim();
    if (query.isEmpty) {
      setState(() {
        _query = '';
        _items.clear();
        _error = null;
        _hasMore = false;
        _nextOffset = null;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(query));
  }

  Future<void> _search(String query) async {
    final request = ++_request;
    setState(() {
      _query = query;
      _items.clear();
      _seen.clear();
      _error = null;
      _loading = true;
      _hasMore = false;
      _nextOffset = null;
    });
    try {
      final page = await DigestApi.search(query, offset: 0);
      if (!mounted || request != _request) return;
      setState(() {
        _items.addAll(page.items);
        _seen.addAll(page.items.map((item) => item.id));
        _hasMore = page.hasMore;
        _nextOffset = page.nextOffset;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _more() async {
    final offset = _nextOffset;
    if (offset == null || _loadingMore || !_hasMore) return;
    final request = _request;
    setState(() => _loadingMore = true);
    try {
      final page = await DigestApi.search(_query, offset: offset);
      if (!mounted || request != _request) return;
      setState(() {
        for (final item in page.items) {
          if (_seen.add(item.id)) _items.add(item);
        }
        _hasMore = page.hasMore;
        _nextOffset = page.nextOffset;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted && request == _request) setState(() => _loadingMore = false);
    }
  }

  bool _isRead(DigestItem item) {
    if (_unread.contains(item.id)) return false;
    if (_read.contains(item.id)) return true;
    final summary = DigestApi.cachedSummary;
    if (summary != null && summary.items.any((entry) => entry.id == item.id)) {
      // 当前简报这一版归「今天看完了」管；旧水位线不能把它算成已读。
      return _doneSummary != null && _doneSummary == summary.id;
    }
    return digestReadByThrough(item.feedAt, _through);
  }

  void _markRead(DigestItem item) {
    if (_isRead(item)) return;
    setState(() {
      _unread.remove(item.id);
      _read.add(item.id);
    });
    unawaited(_readStore.removeUnread([item.id]));
    unawaited(_readStore.addAll([item.id]));
    unawaited(DigestApi.reportSeen(item));
  }

  void _markUnread(DigestItem item) {
    if (!_isRead(item)) return;
    setState(() {
      _read.remove(item.id);
      _unread.add(item.id);
    });
    unawaited(_readStore.removeAll([item.id]));
    unawaited(_readStore.addUnread([item.id]));
  }

  Future<void> _open(DigestItem item) async {
    _markRead(item);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: item)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final physics = AppMotion.scrollPhysics(context) ?? const AlwaysScrollableScrollPhysics();
    return AppPage(
      title: l10n.digestSearchTitle,
      showLargeTitle: false,
      controller: _scroll,
      physics: physics,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: TextField(
              key: const ValueKey('digest-search-field'),
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: _onChanged,
              onSubmitted: (value) {
                _debounce?.cancel();
                final query = value.trim();
                if (query.isNotEmpty && query != _query) _search(query);
              },
              decoration: InputDecoration(
                hintText: l10n.digestSearchHint,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: l10n.commonClear,
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _controller.clear();
                          _onChanged('');
                        },
                      ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppShape.md)),
              ),
            ),
          ),
        ),
        if (_query.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyView(title: l10n.digestSearchEmpty, message: l10n.digestSearchHint),
          )
        else if (_loading)
          const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()))
        else if (_error != null && _items.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.digestSearchFailed),
                  TextButton(onPressed: () => _search(_query), child: Text(l10n.commonRetry)),
                ],
              ),
            ),
          )
        else if (_items.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyView(title: l10n.digestSearchNoResults, message: _query),
          )
        else ...[
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
            sliver: SliverList.builder(
              itemCount: _items.length,
              itemBuilder: (context, index) {
                final item = _items[index];
                return DigestTile(
                  item: item,
                  read: _isRead(item),
                  onOpen: _open,
                  onMarkRead: _markRead,
                  onMarkUnread: _markUnread,
                  swipeGroup: _swipeGroup,
                );
              },
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(bottom: 20, top: 8),
              child: Center(
                child: _loadingMore
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : _error != null
                    ? TextButton(onPressed: _more, child: Text(l10n.commonRetry))
                    : _hasMore
                    ? const SizedBox(height: 18)
                    : Text(
                        l10n.digestEndOfHistory,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
