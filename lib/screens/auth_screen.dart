import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.tvMode = false});
  final bool tvMode;
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  final _auth = AuthService();
  bool _isSignUp = false;
  bool _busy = false;
  bool _hidePassword = true;
  bool _privacyAccepted = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _name.dispose();
    super.dispose();
  }

  void _message(String value, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(value),
      backgroundColor: error ? Theme.of(context).colorScheme.error : null,
    ));
  }

  Future<void> _submit() async {
    if (!_privacyAccepted) {
      _message('Подтверди ознакомление с политикой конфиденциальности.', error: true);
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      if (_isSignUp) {
        final signedIn = await _auth.signUp(
          email: _email.text,
          password: _password.text,
          displayName: _name.text,
        );
        if (!signedIn) {
          _message('Аккаунт создан. Подтверди email по ссылке из письма, затем войди.');
        }
      } else {
        await _auth.signIn(email: _email.text, password: _password.text);
      }
    } on AuthException catch (e) {
      _message(e.message, error: true);
    } catch (e) {
      _message('Не удалось выполнить запрос: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signInAsGuest() async {
    if (!_privacyAccepted) {
      _message('Подтверди ознакомление с политикой конфиденциальности.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      await _auth.signInAsGuest();
    } on AuthException catch (e) {
      _message(e.message, error: true);
    } catch (e) {
      _message('Не удалось войти как гость: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showPrivacyPolicy() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Политика конфиденциальности'),
        content: const SingleChildScrollView(
          child: Text(
            '1. Какие данные могут обрабатываться\n'
            'При регистрации обрабатываются введённые вами данные, например email и имя. При гостевом входе создаётся анонимная учётная запись с техническим идентификатором. При сетевых запросах сервисы, к которым обращается приложение, могут получать IP-адрес, время запроса и технические сведения о соединении (например, тип клиента и сведения, необходимые для доставки ответа). Фактический состав журналов зависит от соответствующего провайдера.\n\n'
            '2. Цели обработки\n'
            'Данные аккаунта используются для входа и функций, связанных с аккаунтом. Технические сведения могут использоваться провайдерами для маршрутизации запросов, защиты от злоупотреблений, диагностики и обеспечения работоспособности сервисов.\n\n'
            '3. Местоположение и GPS\n'
            'Приложение не запрашивает разрешение на GPS и не получает точные координаты устройства. IP-адрес может позволять сетевому провайдеру или стороннему сервису приблизительно определить регион или город. Такая оценка неточна и не равна GPS-геолокации.\n\n'
            '4. Сторонние сервисы и передача данных\n'
            'Для авторизации и функций аккаунта используется Supabase. Для проверки и получения опубликованных обновлений приложение обращается к GitHub; при скачивании обновления APK загружается с адреса, предоставленного GitHub. При использовании каталога и других сетевых функций запросы направляются соответствующим поставщикам этих функций. Эти сервисы получают сетевые данные, необходимые для обработки запросов, и применяют собственные условия и политики конфиденциальности.\n\n'
            '5. Обновления и работа в фоне\n'
            'На Android WorkManager планирует периодическую фоновую проверку опубликованных GitHub-релизов с минимальным интервалом 15 минут. Фактическое время запуска определяет Android: энергосбережение, режим ожидания, отсутствие сети и ограничения производителя могут отложить или пропустить запуск. Фоновая задача проверяет наличие новой версии и, если уведомления разрешены в настройках приложения и Android, показывает уведомление. APK в фоне автоматически не скачивается и не устанавливается: для загрузки и подтверждения установки нужно открыть приложение и выполнить действие пользователя. После перезагрузки устройства Android может восстановить запланированную задачу. После принудительной остановки приложения Android приостанавливает фоновые задачи до следующего ручного запуска. Завершённый APK, скачанный пользователем, сохраняется в закрытой области хранилища приложения, чтобы его можно было установить повторно после ошибки или перезапуска приложения. Файл может быть удалён при очистке данных или удалении приложения.\n\n'
            '6. Хранение и безопасность\n'
            'Данные аккаунта и технические журналы могут храниться у соответствующих поставщиков в соответствии с их настройками, сроками и правилами. Локально сохранённый APK хранится в закрытой области приложения. Мы не можем гарантировать абсолютную безопасность передачи данных через интернет; используйте уникальный пароль и не сообщайте его другим лицам.\n\n'
            '7. Ваши права и обращения\n'
            'Вы можете отказаться от регистрации и пользоваться только доступными без аккаунта функциями. По вопросам доступа, исправления или удаления данных аккаунта, а также по другим вопросам конфиденциальности обратитесь к владельцу приложения через официальный канал поддержки KinoKino. Запросы к сторонним провайдерам могут также потребовать обращения непосредственно к этим провайдерам. Применимые права зависят от вашего местонахождения и законодательства.\n\n'
            '8. Изменения политики\n'
            'Текст политики может обновляться при изменении функций приложения или используемых сервисов. Актуальная редакция должна быть доступна в приложении; дата публикации указывается при размещении отдельной версии политики.'          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Future<void> _resetPassword() async {
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      _message('Сначала введи корректный email.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      await _auth.resetPassword(email);
      _message('Письмо для восстановления пароля отправлено, если аккаунт существует.');
    } on AuthException catch (e) {
      _message(e.message, error: true);
    } catch (e) {
      _message('Не удалось отправить письмо: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.tvMode) {
      return Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _loginForm(context, tv: false),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: const Color(0xFF080B12),
      body: SizedBox.expand(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xFF101B2D), Color(0xFF080B12), Color(0xFF090A0C)],
            ),
          ),
          child: SafeArea(
            child: LayoutBuilder(builder: (context, constraints) {
              final compact = constraints.maxWidth < 900;
              return SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 28 : constraints.maxWidth * .07,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight - 48),
                  child: compact
                    ? Center(child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: _loginForm(context, tv: true),
                      ))
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            flex: 5,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 48),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: const [
                                  Icon(Icons.movie_filter_rounded, size: 76, color: Color(0xFFFFD21F)),
                                  SizedBox(height: 22),
                                  Text('KinoKino TV', style: TextStyle(fontSize: 54, fontWeight: FontWeight.w900, color: Colors.white)),
                                  SizedBox(height: 14),
                                  Text('Фильмы и сериалы на большом экране',
                                    style: TextStyle(fontSize: 25, color: Colors.white70)),
                                  SizedBox(height: 34),
                                  Text('Управляйте приложением с помощью пульта',
                                    style: TextStyle(fontSize: 18, color: Colors.white54)),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 4,
                            child: Center(child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 620),
                              child: _loginForm(context, tv: true),
                            )),
                          ),
                        ],
                      ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _loginForm(BuildContext context, {required bool tv}) {
    final scale = tv ? 1.18 : 1.0;
    return Card(
      color: const Color(0xFF171B24),
      child: Padding(
        padding: EdgeInsets.all(tv ? 34 : 28),
        child: FocusTraversalGroup(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!tv) ...[
                  const Icon(Icons.movie_creation_outlined, size: 52),
                  const SizedBox(height: 12),
                  const Text('KinoKino', textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
                  const Text('by Osirisvectory', textAlign: TextAlign.center),
                  const SizedBox(height: 28),
                ] else ...[
                  const Text('ВХОД В АККАУНТ', textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 27, fontWeight: FontWeight.w900, color: Colors.white)),
                  const SizedBox(height: 24),
                ],
                Text(_isSignUp ? 'Создать аккаунт' : 'Вход в аккаунт',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 22 * scale)),
                const SizedBox(height: 20),
                if (_isSignUp) ...[
                  TextFormField(
                    controller: _name,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Имя', prefixIcon: Icon(Icons.person_outline)),
                    validator: (v) => _isSignUp && (v == null || v.trim().length < 2)
                      ? 'Укажи имя (минимум 2 символа)' : null,
                  ),
                  const SizedBox(height: 14),
                ],
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autofocus: tv,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(labelText: 'Email', prefixIcon: Icon(Icons.email_outlined)),
                  validator: (v) => v == null || !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(v.trim())
                    ? 'Введи корректный email' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _password,
                  obscureText: _hidePassword,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _busy ? null : _submit(),
                  decoration: InputDecoration(
                    labelText: 'Пароль',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      onPressed: () => setState(() => _hidePassword = !_hidePassword),
                      icon: Icon(_hidePassword ? Icons.visibility : Icons.visibility_off),
                    ),
                  ),
                  validator: (v) => v == null || v.length < 8 ? 'Минимум 8 символов' : null,
                ),
                if (!_isSignUp)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _busy ? null : _resetPassword,
                      child: const Text('Забыли пароль?'),
                    ),
                  ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Checkbox(
                      value: _privacyAccepted,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _privacyAccepted = value ?? false),
                    ),
                    Expanded(
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text('Я ознакомился(-ась) с '),
                          TextButton(
                            onPressed: _showPrivacyPolicy,
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              'политикой конфиденциальности',
                              style: TextStyle(decoration: TextDecoration.underline),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: tv ? 58 : null,
                  child: FilledButton(
                    onPressed: _busy || !_privacyAccepted ? null : _submit,
                    child: _busy
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(_isSignUp ? 'Зарегистрироваться' : 'Войти',
                          style: TextStyle(fontSize: tv ? 19 : null)),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => setState(() => _isSignUp = !_isSignUp),
                  child: Text(_isSignUp ? 'Уже есть аккаунт? Войти' : 'Нет аккаунта? Регистрация'),
                ),
                if (!_isSignUp) ...[
                  const SizedBox(height: 4),
                  OutlinedButton.icon(
                    onPressed: _busy || !_privacyAccepted ? null : _signInAsGuest,
                    icon: const Icon(Icons.person_outline),
                    label: const Text('Войти как гость'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
