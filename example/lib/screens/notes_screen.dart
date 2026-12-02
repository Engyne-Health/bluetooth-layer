import 'package:flutter/material.dart';

import '../probe_controller.dart';

/// Free text for what you see on the glasses; saved on the phone.
class NotesScreen extends StatefulWidget {
  final ProbeController controller;

  const NotesScreen({super.key, required this.controller});

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  late final TextEditingController field = TextEditingController(text: widget.controller.notes);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_load);
  }

  void _load() {
    // Notes load asynchronously after start-up; fill the field once if it is still empty.
    if (field.text.isEmpty && widget.controller.notes.isNotEmpty) field.text = widget.controller.notes;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_load);
    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: TextField(
        controller: field,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        decoration: const InputDecoration(
          hintText: 'What the glasses showed, which slot, timings, anything odd. Saved on this phone.',
          border: OutlineInputBorder(),
        ),
        onChanged: widget.controller.setNotes,
      ),
    );
  }
}
