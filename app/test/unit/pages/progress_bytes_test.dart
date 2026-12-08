import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/pages/progress_page.dart';

void main() {
  test('incomplete progress never rounds up to full file size', () {
    expect(calculateTransferredFileBytes(0.99, 1), 0);
    expect(calculateTransferredFileBytes(0.99, 10), 9);
    expect(calculateTransferredFileBytes(0.99, 49), 48);
    expect(calculateTransferredFileBytes(0.999999999999, 100), 99);
    expect(calculateTransferredFileBytes(0.99, 1000), 990);
  });

  test('acknowledged completion maps to exact file size', () {
    expect(calculateTransferredFileBytes(1.0, 1), 1);
    expect(calculateTransferredFileBytes(1.0, 49), 49);
    expect(calculateTransferredFileBytes(1.0, 1000), 1000);
    expect(calculateTransferredFileBytes(1.0, 0), 0);
  });

  test('zero progress and zero-byte files stay at zero', () {
    expect(calculateTransferredFileBytes(0.0, 1), 0);
    expect(calculateTransferredFileBytes(0.0, 1000), 0);
    expect(calculateTransferredFileBytes(0.99, 0), 0);
  });
}
