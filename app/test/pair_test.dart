import 'package:flutter_test/flutter_test.dart';
import 'package:mycloud/ui/pair.dart';

void main() {
  test('pair code round-trips url and token', () {
    final code = pairCode('http://192.168.1.127:8080/', 'a+b/c=d');
    expect(parsePairCode(code), ('http://192.168.1.127:8080/', 'a+b/c=d'));
  });

  test('other QR codes are rejected', () {
    expect(parsePairCode('https://example.com'), isNull);
    expect(parsePairCode('mycloud://connect?url=ftp://x&token=t'), isNull);
    expect(parsePairCode('mycloud://connect?url=http://x'), isNull);
    expect(parsePairCode(''), isNull);
  });
}
