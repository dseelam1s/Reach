import 'dart:async';

import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

/// Finds someone far away by name or number ID.
class PeopleSearchSheet extends StatefulWidget {
  final void Function(String pubkey, String name) onOpen;
  final Future<void> Function(String pubkey, String name) onSave;
  final bool Function(String pubkey) isContact;
  final String query;

  const PeopleSearchSheet({
    super.key,
    required this.onOpen,
    required this.onSave,
    required this.isContact,
    this.query = '',
  });

  @override
  State<PeopleSearchSheet> createState() => _PeopleSearchSheetState();
}

class _PeopleSearchSheetState extends State<PeopleSearchSheet> {
  late final _controller = TextEditingController(text: widget.query);
  List<Map<String, dynamic>> _results = [];
  bool _searching = false;
  bool _searched = false;
  bool _failed = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    if (widget.query.trim().isNotEmpty) _search(widget.query.trim());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () => _search(value.trim()));
  }

  Future<void> _search(String query) async {
    if (query.isEmpty) {
      _results = [];
      _searched = false;
      _failed = false;
      if (mounted) setState(() {});
      return;
    }
    setState(() => _searching = true);

    List<Map<String, dynamic>> results = [];
    var failed = false;
    final digits = query.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 8) {
      final hit = await ServerService().lookupByShortId(digits);
      if (hit != null) results = [hit];
    } else {
      final found = await ServerService().searchProfiles(query);
      failed = found == null;
      results = found ?? [];
    }

    if (mounted) {
      setState(() {
        _results = results;
        _failed = failed;
        _searching = false;
        _searched = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _controller,
                autofocus: true,
                onChanged: _onChanged,
                decoration: const InputDecoration(
                  hintText: 'Name or 8-digit ID',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 8),
              if (_searching)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (_searched && _results.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                      _failed
                          ? 'Couldn\'t search. Check your connection.'
                          : 'No one found',
                      style: const TextStyle(color: AppColors.textMuted)),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _results.length,
                    itemBuilder: (_, i) {
                      final r = _results[i];
                      final pubkey = r['pubkey'] as String? ?? '';
                      final name = (r['display_name'] as String?)?.trim();
                      final shortId = r['short_id'] as String? ??
                          (pubkey.isNotEmpty ? Contact.shortIdFor(pubkey) : '');
                      final label = (name?.isNotEmpty == true) ? name! : '#$shortId';
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          backgroundColor: AppColors.primary,
                          child: Text(
                            nameInitial(label),
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                          ),
                        ),
                        title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('#$shortId',
                            style: const TextStyle(fontSize: 12, letterSpacing: 1)),
                        trailing: widget.isContact(pubkey)
                            ? null
                            : TextButton(
                                onPressed: pubkey.isEmpty
                                    ? null
                                    : () async {
                                        await widget.onSave(pubkey, label);
                                        if (mounted) setState(() {});
                                      },
                                child: const Text('Save'),
                              ),
                        onTap: pubkey.isEmpty ? null : () => widget.onOpen(pubkey, label),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
