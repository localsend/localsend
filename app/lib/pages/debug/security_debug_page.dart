import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/widget/debug_entry.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:refena_flutter/refena_flutter.dart';

class SecurityDebugPage extends StatelessWidget {
  const SecurityDebugPage({super.key});

  @override
  Widget build(BuildContext context) {
    final securityContext = context.ref.watch(securityProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(t.debugPage.securityTitle),
      ),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
        maxWidth: 700,
        children: [
          Row(
            children: [
              FilledButton(
                onPressed: () async => await context.ref.redux(securityProvider).dispatchAsync(ResetSecurityContextAction()),
                child: Text(t.debugPage.reset),
              ),
            ],
          ),
          DebugEntry(
            name: t.debugPage.fingerprint,
            value: securityContext.certificateHash,
          ),
          DebugEntry(
            name: t.debugPage.certificate,
            value: securityContext.certificate,
          ),
          DebugEntry(
            name: t.debugPage.privateKey,
            value: securityContext.privateKey,
          ),
          DebugEntry(
            name: t.debugPage.publicKey,
            value: securityContext.publicKey,
          ),
        ],
      ),
    );
  }
}
