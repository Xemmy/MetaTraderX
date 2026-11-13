import 'package:android_app/features/activity/widgets/news_rows.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only http and https headline links are openable', () {
    expect(isWebNewsLink('https://example.com/a'), isTrue);
    expect(isWebNewsLink('http://example.com/a'), isTrue);
    expect(isWebNewsLink('intent://scan/#Intent;scheme=zxing;end'), isFalse);
    expect(isWebNewsLink('file:///etc/passwd'), isFalse);
    expect(isWebNewsLink('javascript:alert(1)'), isFalse);
    expect(isWebNewsLink('tel:123'), isFalse);
    expect(isWebNewsLink(''), isFalse);
  });
}
