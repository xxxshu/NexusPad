import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/utils/keyboard_input.dart';

void main() {
  test('Win combinations use native prefix and stable modifiers', () {
    expect(buildKeyCombo('d', win: true), 'win+d');
    expect(buildKeyCombo('r', win: true), 'win+r');
    expect(buildKeyCombo('s', win: true, shift: true), 'win+shift+s');
    expect(buildKeyCombo('Left', win: true, ctrl: true), 'win+ctrl+Left');
  });

  test('symbol labels map to physical keyboard keys', () {
    expect(physicalKeyForSymbol('1'), '1');
    expect(physicalKeyForSymbol('!'), 'shift+1');
    expect(physicalKeyForSymbol(r'$'), 'shift+4');
    expect(physicalKeyForSymbol('?'), 'shift+slash');
    expect(physicalKeyForSymbol('|'), 'shift+backslash');
    expect(physicalKeyForSymbol('"'), 'shift+quote');
    expect(physicalKeyForSymbol('>'), 'shift+period');
  });
}
