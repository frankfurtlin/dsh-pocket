import 'package:dsh_app/state/workspace_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DSH 0.4 preview paths join the session root', () {
    expect(workspacePreviewPath('docs/notes.md', root: '/root', locations: true), '/root/docs/notes.md');
    expect(workspacePreviewPath('docs/notes.md', root: '/', locations: true), '/docs/notes.md');
    expect(workspacePreviewPath('', root: '/root', locations: true), '/root');
  });

  test('paths already absolute or tied to a Windows drive stay as written', () {
    expect(workspacePreviewPath('/root/docs/notes.md', root: '/root', locations: true), '/root/docs/notes.md');
    expect(workspacePreviewPath(r'C:\docs\notes.md', root: r'C:\', locations: true), r'C:\docs\notes.md');
  });

  test('older Hosts and unknown shapes keep relative preview paths', () {
    expect(workspacePreviewPath('docs/notes.md', root: '/root', locations: false), 'docs/notes.md');
    expect(workspacePreviewPath('docs/notes.md', root: '/root', locations: null), 'docs/notes.md');
    expect(workspacePreviewPath('docs/notes.md', root: null, locations: true), 'docs/notes.md');
  });
}
