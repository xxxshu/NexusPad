import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/services/touchpad_preferences.dart';
import 'package:nexuspad_app/utils/gesture_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy sensitivity migrates so old 100 percent becomes new 50', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'sensitivity': 1.0,
    });

    expect(await TouchpadPreferences.loadSensitivity(), 0.5);
    expect(await TouchpadPreferences.loadSensitivity(), 0.5);
  });

  test('new sensitivity range persists zero and one without remapping', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});

    await TouchpadPreferences.setSensitivity(0.0);
    expect(await TouchpadPreferences.loadSensitivity(), 0.0);

    await TouchpadPreferences.setSensitivity(1.0);
    expect(await TouchpadPreferences.loadSensitivity(), 1.0);
  });

  test('new 50 percent preserves the previous maximum scale', () {
    expect(TouchpadPreferences.scrollScaleFor(0.5), 0.5);
    expect(TouchpadPreferences.moveScaleFor(0.5), 3.0);
    expect(TouchpadPreferences.scrollScaleFor(1.0), 1.0);
    expect(TouchpadPreferences.moveScaleFor(1.0), 5.5);

    TouchpadPreferences.applySensitivity(1.0);
    expect(GestureEngine.scrollSensitivity, 1.0);
    expect(GestureEngine.moveSensitivity, 5.5);
  });
}
