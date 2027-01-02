import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/diag/error_label.dart';

void main() {
  const secret = 'private/secret-photo.jpg';

  test('ApiError は HTTP の番号と種別だけを出し、写真のパスを出さない', () {
    expect(
      errorLabel(
        const ApiError(
          404,
          'item gone: $secret',
          code: 'not_in_library: $secret',
          request: 'GET /m/main/$secret',
        ),
      ),
      'ApiError HTTP 404 not_in_library',
    );
    expect(
      errorLabel(const ApiError(0, secret, kind: 'connectionError')),
      'ApiError connectionError',
    );
  });

  test('DioException も番号と種類だけを出す', () {
    final options = RequestOptions(path: '/m/main/$secret');
    expect(
      errorLabel(
        DioException.badResponse(
          statusCode: 503,
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: 503),
        ),
      ),
      'DioException HTTP 503 badResponse',
    );
  });

  test('ほかの例外は型名だけを出す', () {
    expect(errorLabel(const FormatException(secret)), 'FormatException');
  });
}
