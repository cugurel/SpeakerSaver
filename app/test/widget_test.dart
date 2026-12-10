import 'package:flutter_test/flutter_test.dart';
import 'package:konusma_yazici/widgets.dart';

void main() {
  test('aynı isim her zaman aynı rengi alır', () {
    expect(speakerColor('Ayşe'), speakerColor('Ayşe'));
  });
}
