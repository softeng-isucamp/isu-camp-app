import 'package:isu_camp_app/core/error_messages.dart';
import 'package:flutter/material.dart';
import '../../auth/services/remembered_session_store.dart';
import '../../auth/services/user_session.dart';
import '../services/profile_service.dart';

class EditProfileSheet extends StatefulWidget {
  const EditProfileSheet(
      {super.key, this.onChangeEmail, this.onChangePassword});

  /// Run after this sheet closes when the user taps "Change" on that field.
  final VoidCallback? onChangeEmail;
  final VoidCallback? onChangePassword;

  @override
  State<EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends State<EditProfileSheet> {
  final _username = TextEditingController();
  final _form = GlobalKey<FormState>();
  final _sessionToken = UserSession.accessToken;
  String _email = '';
  String? _userType;
  String? _error;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _username.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await ProfileService.load();
      if (!mounted || _sessionToken != UserSession.accessToken) return;
      _username.text = profile.username;
      _email = profile.email;
      _userType = profile.userType;
      UserSession.currentUsername = profile.username;
      UserSession.currentEmail = profile.email;
      UserSession.currentUserType = profile.userType;
    } catch (error) {
      if (mounted)
        _error = error is ProfileException
            ? ErrorMessages.present(
                error.message, 'Could not load your profile. Please try again.')
            : 'Could not load your profile. Check your connection and try again.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final profile = await ProfileService.update(
          username: _username.text, userType: _userType);
      if (!mounted || _sessionToken != UserSession.accessToken) return;
      UserSession.currentUsername = profile.username;
      UserSession.currentEmail = profile.email;
      UserSession.currentUserType = profile.userType;
      String message = 'Profile updated.';
      try {
        await RememberedSessionStore.updateProfile(
            username: profile.username, email: profile.email);
      } catch (_) {
        message =
            'Profile updated. This device could not refresh its saved profile.';
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted)
        setState(() => _error = error is ProfileException
            ? ErrorMessages.present(error.message,
                'Could not update your profile. Please try again.')
            : 'Could not save your profile. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Closes this sheet, then starts [flow] from the profile screen.
  Widget _changeButton(String key, VoidCallback? flow) => flow == null
      ? const Icon(Icons.lock_outline)
      : TextButton(
          key: ValueKey(key),
          onPressed: _saving
              ? null
              : () {
                  Navigator.pop(context);
                  flow();
                },
          child: const Text('Change'));

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_saving,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              24, 12, 24, MediaQuery.of(context).viewInsets.bottom + 24),
          child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                  child: Form(
                key: _form,
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                          child: Container(
                              width: 44,
                              height: 4,
                              margin: const EdgeInsets.only(bottom: 16),
                              decoration: BoxDecoration(
                                  color: Colors.grey.shade300,
                                  borderRadius: BorderRadius.circular(4)))),
                      Row(children: [
                        const Expanded(
                            child: Text('Edit Profile',
                                style: TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF0F4D20)))),
                        IconButton(
                            tooltip: 'Close profile editor',
                            onPressed:
                                _saving ? null : () => Navigator.pop(context),
                            icon: const Icon(Icons.close)),
                      ]),
                      const SizedBox(height: 20),
                      if (_loading)
                        const Center(child: CircularProgressIndicator())
                      else if (_email.isEmpty) ...[
                        Text(_error ?? 'Could not load your account.'),
                        TextButton(
                            onPressed: _load, child: const Text('Retry')),
                      ] else ...[
                        TextFormField(
                          key: const ValueKey('profile_username'),
                          controller: _username,
                          enabled: !_saving,
                          maxLength: 30,
                          decoration: const InputDecoration(
                              labelText: 'Username',
                              border: OutlineInputBorder()),
                          validator: (value) => RegExp(r'^[A-Za-z0-9_]{3,30}$')
                                  .hasMatch(value?.trim() ?? '')
                              ? null
                              : 'Use 3–30 letters, numbers, or underscores.',
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          key: const ValueKey('profile_account_type'),
                          initialValue: _userType,
                          hint: const Text('Not set'),
                          decoration: const InputDecoration(
                              labelText: 'Account type',
                              border: OutlineInputBorder()),
                          items: accountTypes
                              .map((type) => DropdownMenuItem(
                                  value: type, child: Text(type)))
                              .toList(),
                          onChanged: _saving
                              ? null
                              : (type) => setState(() => _userType = type),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                            initialValue: _email,
                            readOnly: true,
                            decoration: InputDecoration(
                                labelText: 'Email',
                                suffixIcon: _changeButton(
                                    'profile_change_email',
                                    widget.onChangeEmail),
                                border: const OutlineInputBorder())),
                        const SizedBox(height: 12),
                        TextFormField(
                            initialValue: '••••••••',
                            readOnly: true,
                            enableInteractiveSelection: false,
                            decoration: InputDecoration(
                                labelText: 'Password',
                                suffixIcon: _changeButton(
                                    'profile_change_password',
                                    widget.onChangePassword),
                                border: const OutlineInputBorder())),
                        if (_error != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(_error!,
                                  style: const TextStyle(
                                      color: Colors.redAccent))),
                        const SizedBox(height: 24),
                        Row(children: [
                          TextButton(
                              onPressed:
                                  _saving ? null : () => Navigator.pop(context),
                              child: const Text('Cancel')),
                          const SizedBox(width: 16),
                          Expanded(
                              child: FilledButton(
                            onPressed: _saving ? null : _save,
                            style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF0F751B),
                                padding: const EdgeInsets.all(14)),
                            child: _saving
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : const Text('Save changes'),
                          )),
                        ]),
                      ],
                    ]),
              ))),
        ),
      );
}
