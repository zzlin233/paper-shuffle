import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

List<Json> records(dynamic value) => (value as List? ?? const []).cast<Json>();

String valueOf(Json data, String key) => data[key]?.toString() ?? '';

String requestKey() {
  final random = Random.secure();
  return List.generate(
    24,
    (_) => random.nextInt(256),
  ).map((value) => value.toRadixString(16).padLeft(2, '0')).join();
}

class ApiError implements Exception {
  final String message;
  final int status;
  ApiError(this.message, this.status);

  @override
  String toString() => message;
}

class PaperApi {
  final String address;
  final String token;
  final http.Client client;

  PaperApi(this.address, [this.token = '', http.Client? client])
    : client = client ?? http.Client();

  static String normalize(String input) {
    final value = input.trim().replaceFirst(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(value);
    if (parsed == null ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        (parsed.scheme != 'https' &&
            !(parsed.scheme == 'http' &&
                const [
                  'localhost',
                  '127.0.0.1',
                  '::1',
                  '10.0.2.2',
                ].contains(parsed.host)))) {
      throw const FormatException('请输入 HTTPS 服务地址');
    }
    return value;
  }

  Uri url(String path, [Map<String, String>? query]) =>
      Uri.parse('$address/v1$path').replace(queryParameters: query);

  Map<String, String> get headers => {
    if (token.isNotEmpty) 'Authorization': 'Bearer $token',
  };

  void check(http.Response response) {
    if (response.statusCode < 400) return;
    var message = '请求失败（${response.statusCode}）';
    try {
      final detail =
          (jsonDecode(utf8.decode(response.bodyBytes)) as Json)['detail'];
      if (detail is String) message = detail;
      if (detail is List) message = '部分字段格式不正确，请检查后重试';
    } on FormatException {
      // Reverse proxies may respond with plain text.
    } on TypeError {
      // The server response is not a structured API error.
    }
    throw ApiError(message, response.statusCode);
  }

  Future<dynamic> request(
    String method,
    String path, {
    Json? body,
    String? key,
    Map<String, String>? query,
  }) async {
    final request = http.Request(method, url(path, query));
    request.headers.addAll(headers);
    if (key != null) request.headers['Idempotency-Key'] = key;
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final response = await http.Response.fromStream(await client.send(request))
        .timeout(const Duration(seconds: 20));
    check(response);
    if (response.bodyBytes.isEmpty) return null;
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<Json> get(String path, [Map<String, String>? query]) async =>
      (await request('GET', path, query: query)) as Json;

  Future<Json> post(String path, [Json? body, String? key]) async =>
      (await request('POST', path, body: body, key: key)) as Json;

  Future<Uint8List> bytes(String path, [Map<String, String>? query]) async {
    final response = await client
        .get(url(path, query), headers: headers)
        .timeout(const Duration(seconds: 30));
    check(response);
    return response.bodyBytes;
  }

  Future<void> upload(String id, String name, Uint8List bytes) async {
    final request = http.MultipartRequest('POST', url('/papers/$id/pdf'));
    request.headers.addAll(headers);
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: name),
    );
    final response = await http.Response.fromStream(await client.send(request))
        .timeout(const Duration(seconds: 60));
    check(response);
  }

  Future<Json> ask(String id, String question) async {
    final request = http.Request('POST', url('/papers/$id/chat'));
    request.headers.addAll({...headers, 'Content-Type': 'application/json'});
    request.bodyBytes = utf8.encode(jsonEncode({'question': question}));
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode >= 400) {
      check(await http.Response.fromStream(response));
    }
    var event = '';
    await for (final line
        in response.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(const Duration(seconds: 110))) {
      if (line.startsWith('event: ')) event = line.substring(7);
      if (line.startsWith('data: ')) {
        final data = jsonDecode(line.substring(6)) as Json;
        if (event == 'answer') return data;
        if (event == 'error') throw ApiError(valueOf(data, 'detail'), 503);
      }
    }
    throw ApiError('连接已中断，请重试', 503);
  }
}
