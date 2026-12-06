import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/app/desktop_shell.dart' show desktopTitleForUnread;

void main() {
  test('无未读显示纯应用名', () {
    expect(desktopTitleForUnread(0), 'MnChat');
    expect(desktopTitleForUnread(-3), 'MnChat');
  });

  test('有未读加 (N) 前缀', () {
    expect(desktopTitleForUnread(1), '(1) MnChat');
    expect(desktopTitleForUnread(37), '(37) MnChat');
  });

  test('超过 99 显示 99+，与列表角标口径一致', () {
    expect(desktopTitleForUnread(99), '(99) MnChat');
    expect(desktopTitleForUnread(100), '(99+) MnChat');
    expect(desktopTitleForUnread(5000), '(99+) MnChat');
  });
}
