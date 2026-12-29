import 'package:dsh_remote/dsh_remote.dart' show harnessRemoteAllowlist;
import 'package:test/test.dart';

void main() {
  test('history endpoints stay allowed across both DSH generations', () {
    expect(harnessRemoteAllowlist, containsAll(['session/events', 'session/page']));
  });
}
