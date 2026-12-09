import 'dart:convert';
import 'dart:io';

import 'package:mint_image/cli/cli_mcp_server.dart';
import 'package:mint_image/cli/cli_runner.dart';

/// This entrypoint has no Flutter imports and compiles to a console executable.
Future<void> main(List<String> arguments) async {
  stdout.encoding = utf8;
  stderr.encoding = utf8;
  if (arguments.firstOrNull == 'mcp') {
    final rest = arguments.skip(1).toList();
    if (rest.length == 1 && (rest.single == '--help' || rest.single == '-h')) {
      stdout.write(mcpUsage);
      await stdout.flush();
      exit(0);
    }
    if (rest.isNotEmpty) {
      stderr.write(mcpUsage);
      await stderr.flush();
      exit(2);
    }
    // stdout carries MCP messages only; the process exits when stdin closes.
    await runMintImageMcpServer();
    return;
  }
  final code = await runMintImageCli(arguments);
  await stdout.flush();
  await stderr.flush();
  // Do not keep an Agent waiting for HTTP keep-alive sockets or plugin services.
  exit(code);
}
