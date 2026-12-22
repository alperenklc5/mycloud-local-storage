import 'package:flutter_test/flutter_test.dart';
import 'package:mycloud/ui/pair.dart';

void main() {
  test('pair code carries every address and the token', () {
    final code = pairCode([
      'http://192.168.1.50:8080/',
      'http://100.101.102.103:8080/',
    ], 'a+b/c=d');
    final info = parsePairCode(code)!;
    expect(info.urls, [
      'http://192.168.1.50:8080/',
      'http://100.101.102.103:8080/',
    ]);
    expect(info.token, 'a+b/c=d');
  });

  test('codes with one address still work', () {
    final info = parsePairCode(pairCode(['http://100.101.102.103:8080'], 't'))!;
    expect(info.urls, ['http://100.101.102.103:8080']);
  });

  test('other QR codes are rejected', () {
    expect(parsePairCode('https://example.com'), isNull);
    expect(parsePairCode('mycloud://connect?url=ftp://x&token=t'), isNull);
    expect(parsePairCode('mycloud://connect?url=http://x'), isNull);
    expect(parsePairCode(''), isNull);
  });
}
