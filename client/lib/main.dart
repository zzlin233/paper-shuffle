import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'design.dart';
import 'workspace.dart';

const demoMode = bool.fromEnvironment('PAPER_DEMO');
const defaultDemoServer = String.fromEnvironment(
  'PAPER_SERVER',
  defaultValue: 'http://127.0.0.1:8010',
);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PaperShuffle());
}

class PaperShuffle extends StatefulWidget {
  const PaperShuffle({super.key});
  @override
  State<PaperShuffle> createState() => _PaperShuffleState();
}

class _PaperShuffleState extends State<PaperShuffle> {
  static const secure = MethodChannel('paper_shuffle/session');
  String address = '';
  String username = '';
  PaperApi? api;
  bool initializing = true;

  @override
  void initState() {
    super.initState();
    restore();
  }

  Future<void> restore() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      address = preferences.getString('service_address') ?? '';
      username = preferences.getString('account_name') ?? '';
      final token = kIsWeb ? null : await secure.invokeMethod<String>('read');
      if (address.isNotEmpty && token != null && token.isNotEmpty) {
        api = PaperApi(address, token);
      } else if (demoMode) {
        address = defaultDemoServer;
        await connect(address, 'demo', 'paper-shuffle-demo', persist: false);
      }
    } catch (_) {
      // The sign-in form also works when local secure storage is unavailable.
    } finally {
      if (mounted) setState(() => initializing = false);
    }
  }

  Future<void> connect(
    String server,
    String name,
    String password, {
    bool persist = true,
  }) async {
    final endpoint = PaperApi.normalize(server);
    final guest = PaperApi(endpoint);
    late final Json response;
    try {
      response = await guest.post('/session', {
        'username': name,
        'password': password,
      });
    } finally {
      guest.client.close();
    }
    final newToken = valueOf(response, 'token');
    if (persist) {
      final preferences = await SharedPreferences.getInstance();
      if (!kIsWeb) await secure.invokeMethod<void>('write', newToken);
      await preferences.setString('service_address', endpoint);
      await preferences.setString(
        'account_name',
        valueOf(response, 'username'),
      );
    }
    if (!mounted) return;
    setState(() {
      address = endpoint;
      username = valueOf(response, 'username');
      api = PaperApi(endpoint, newToken);
    });
  }

  Future<void> disconnect({bool revoke = true}) async {
    final previous = api;
    if (revoke && previous != null) {
      try {
        await previous.request('DELETE', '/session');
      } catch (_) {}
    }
    try {
      if (!kIsWeb) await secure.invokeMethod<void>('delete');
    } finally {
      previous?.client.close();
      if (mounted) setState(() => api = null);
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Paper Shuffle',
    debugShowCheckedModeBanner: false,
    theme: paperTheme(),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: initializing
        ? const Scaffold(body: Center(child: CircularProgressIndicator()))
        : api != null
        ? Workspace(
            api!,
            username: username,
            demo: demoMode,
            signOut: disconnect,
          )
        : SignIn(address: address, username: username, connect: connect),
  );
}

class SignIn extends StatefulWidget {
  final String address, username;
  final Future<void> Function(String, String, String) connect;
  const SignIn({
    super.key,
    required this.address,
    required this.username,
    required this.connect,
  });
  @override
  State<SignIn> createState() => _SignInState();
}

class _SignInState extends State<SignIn> {
  late final server = TextEditingController(text: widget.address);
  late final username = TextEditingController(text: widget.username);
  final password = TextEditingController();
  final form = GlobalKey<FormState>();
  bool busy = false, hidden = true;
  String? error;

  @override
  void dispose() {
    server.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    if (busy || !form.currentState!.validate()) return;
    setState(() {
      error = null;
      busy = true;
    });
    try {
      await widget.connect(server.text, username.text.trim(), password.text);
    } on Object catch (failure) {
      if (mounted) {
        setState(() {
          error = failure is ApiError || failure is FormatException
              ? failure.toString()
              : '无法连接服务，请检查地址和网络';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 410),
            child: Form(
              key: form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Align(alignment: Alignment.centerLeft, child: Brand()),
                  const SizedBox(height: 35),
                  Text(
                    '登录工作区',
                    style: Theme.of(context).textTheme.headlineLarge,
                  ),
                  const SizedBox(height: 22),
                  TextFormField(
                    controller: server,
                    decoration: const InputDecoration(
                      labelText: '服务地址',
                      hintText: 'https://papers.example.org',
                      prefixIcon: Icon(LucideIcons.server, size: 18),
                    ),
                    keyboardType: TextInputType.url,
                    validator: (value) =>
                        value!.trim().isEmpty ? '请输入服务地址' : null,
                  ),
                  const SizedBox(height: 13),
                  TextFormField(
                    controller: username,
                    decoration: const InputDecoration(labelText: '用户名'),
                    validator: (value) =>
                        value!.trim().isEmpty ? '请输入用户名' : null,
                  ),
                  const SizedBox(height: 13),
                  TextFormField(
                    controller: password,
                    obscureText: hidden,
                    decoration: InputDecoration(
                      labelText: '密码',
                      suffixIcon: IconButton(
                        tooltip: hidden ? '显示密码' : '隐藏密码',
                        icon: Icon(
                          hidden ? LucideIcons.eye : LucideIcons.eyeOff,
                          size: 18,
                        ),
                        onPressed: () => setState(() => hidden = !hidden),
                      ),
                    ),
                    onFieldSubmitted: (_) => connect(),
                    validator: (value) => value!.isEmpty ? '请输入密码' : null,
                  ),
                  const SizedBox(height: 18),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  FilledButton.icon(
                    onPressed: busy ? null : connect,
                    icon: const Icon(LucideIcons.arrowRight, size: 17),
                    label: Text(busy ? '连接中…' : '连接工作区'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
