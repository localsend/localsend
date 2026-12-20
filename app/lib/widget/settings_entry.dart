import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';

enum SettingsSemantics {
  /// Combine the visible name, state and action of one control.
  merged,

  /// Keep independently actionable children in a named group.
  group,

  /// The platform view supplies its own name and editing semantics.
  nativeField,
}

class SettingsEntry extends StatelessWidget {
  final String label;
  final String? description;
  final Widget child;
  final SettingsSemantics semantics;

  const SettingsEntry({
    required this.label,
    required this.child,
    this.description,
    this.semantics = SettingsSemantics.merged,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final row = _buildRow(excludeLabelSemantics: semantics != SettingsSemantics.merged);

    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: switch (semantics) {
        SettingsSemantics.merged => MergeSemantics(child: row),
        SettingsSemantics.group => Semantics(container: true, explicitChildNodes: true, label: label, child: row),
        SettingsSemantics.nativeField => row,
      },
    );
  }

  Widget _buildRow({required bool excludeLabelSemantics}) {
    final labelWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        if (description != null)
          Text(
            description!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
      ],
    );

    return Row(
      children: [
        Expanded(
          child: excludeLabelSemantics ? ExcludeSemantics(child: labelWidget) : labelWidget,
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 150,
          child: child,
        ),
      ],
    );
  }
}

/// A stopped server can be started, but its Stop button stays visible and disabled.
class ServerActions extends StatelessWidget {
  final VoidCallback onStart;
  final VoidCallback onRestart;
  final VoidCallback? onStop;

  const ServerActions({required this.onStart, required this.onRestart, required this.onStop, super.key});

  @override
  Widget build(BuildContext context) {
    Widget action(String label, IconData icon, VoidCallback? callback) {
      return Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: TextButton(
          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface, iconSize: 24),
          onPressed: callback,
          child: Icon(icon, semanticLabel: label),
        ),
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        if (onStop == null) action(t.general.start, Icons.play_arrow, onStart) else action(t.general.restart, Icons.refresh, onRestart),
        action(t.general.stop, Icons.stop, onStop),
      ],
    );
  }
}
