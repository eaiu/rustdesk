import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/ice_servers.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Show a modal dialog to view and edit the `ice-servers` Config option.
/// Returns the saved normalized string, or `null` if cancelled.
Future<String?> showIceServersDialog(String current) async {
  final controller = TextEditingController(text: current);
  String? savedValue;
  String? errorText;
  try {
    await gFFI.dialogManager.show((setState, close, context) {
      Future<void> submit() async {
        final errKey = validateIceServersErrorKey(controller.text);
        if (errKey != null) {
          setState(() => errorText = translate(errKey));
          return;
        }
        final normalized = normalizeIceServers(controller.text);
        await bind.mainSetOption(key: kOptionIceServers, value: normalized);
        savedValue = normalized;
        close();
      }

      return CustomAlertDialog(
        title: Text(translate('ICE servers')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 360, maxWidth: 500),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                translate('ice-servers-tip'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12.0),
              TextField(
                controller: controller,
                minLines: 1,
                maxLines: 4,
                autofocus: true,
                onChanged: (_) {
                  if (errorText != null) {
                    setState(() => errorText = null);
                  }
                },
                decoration: InputDecoration(
                  hintText: 'stun:host:3478, turn://user:pass@host:3478',
                  errorText: errorText,
                  suffixIcon: IconButton(
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.clear, size: 16),
                    onPressed: () {
                      controller.clear();
                      if (errorText != null) {
                        setState(() => errorText = null);
                      }
                    },
                  ),
                ),
              ).workaroundFreezeLinuxMint(),
            ],
          ),
        ),
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('OK', onPressed: submit),
        ],
        onCancel: close,
      );
    });
  } finally {
    controller.dispose();
  }
  return savedValue;
}
