// SPDX-License-Identifier: Apache-2.0
/// The `liso` command-line client and `liso mcp` server (PLAN §9.3).
library;

export 'src/cli.dart' show runLiso;
export 'src/commands/mcp_setup.dart' show McpServerEntry, clientConfigPath, clientSnippet, codexSection, detectInstalledClients, mergeClientConfig, mcpClients, shellQuote;
export 'src/commands/native_host.dart';
export 'src/commands/ssh_agent.dart';
export 'src/commands/tools.dart' show isSensitiveFlagName, recipeMayBindFlags, recipeTrust;
export 'src/config.dart';
export 'src/context.dart' show CliOverrides, approvalServiceFor;
export 'src/io.dart';
export 'src/local_http.dart' show LocalHttpGuard, isLoopbackHost;
export 'src/mcp/http_transport.dart';
export 'src/mcp/approval.dart';
export 'src/mcp/approval_remote.dart';
export 'src/mcp/audit.dart';
export 'src/mcp/guard.dart';
export 'src/mcp/policy.dart';
export 'src/mcp/server.dart';
export 'src/mcp/tool_definitions.dart';
export 'src/mcp/tools.dart';
export 'src/output.dart' show ExitCodes, CliException, sanitizeText;
export 'src/plan.dart';
export 'src/refs.dart';
export 'src/serve/rest.dart';
export 'src/session.dart';
export 'src/version.dart';
export 'src/windows.dart'
    show
        currentUserSid,
        messageBoxNo,
        messageBoxTimedOut,
        messageBoxYes,
        messageBoxYesNoDenyDefault,
        privateSddl,
        restrictToCurrentUser,
        sddlPrivateTo,
        windowsMessageBox,
        windowsPathTrusted;
