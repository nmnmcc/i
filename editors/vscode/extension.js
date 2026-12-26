// SPDX-License-Identifier: GPL-3.0-or-later

// Starts 'i lsp', which answers in i and in the regions of every language. In regions of 'html', the extension asks the HTML
// support of Visual Studio Code through a virtual document that contains only the region.
const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

const scheme = "i-html";
const virtualDocuments = new Map();
let client;

/** Returns the text of the 'html' region that contains a line, with all other lines blank, or undefined. */
function htmlRegion(text, line) {
  const lines = text.split("\n");
  let start = -1;
  for (let n = line; n >= 0; n--) {
    const divider = /^---[ \t]+(\S+)/.exec(lines[n]);
    if (divider) {
      if (divider[1] !== "html" || n === line) return undefined;
      start = n + 1;
      break;
    }
  }
  if (start < 0) return undefined;
  let end = start;
  while (end < lines.length && !/^---[ \t]+\S/.test(lines[end])) end++;
  return lines.map((content, n) => (n >= start && n < end ? content : "")).join("\n");
}

async function activate(context) {
  context.subscriptions.push(
    vscode.workspace.registerTextDocumentContentProvider(scheme, {
      provideTextDocumentContent: (uri) => virtualDocuments.get(uri.path),
    }),
  );
  if (!vscode.workspace.isTrusted) return;

  const [command, ...args] = vscode.workspace.getConfiguration("i").get("server.command");
  // The server shows 'Run' above an entry point and above tests, with the arguments for 'i'.
  context.subscriptions.push(
    vscode.commands.registerCommand("i.run", (...run) => {
      const program = [command, ...args.filter((argument) => argument !== "lsp"), ...run];
      const execution = new vscode.ProcessExecution(program[0], program.slice(1));
      const task = new vscode.Task({ type: "process" }, vscode.TaskScope.Workspace, `i ${run[0]}`, "i", execution);
      return vscode.tasks.executeTask(task);
    }),
  );
  client = new LanguageClient(
    "i",
    "i",
    { command, args },
    {
      documentSelector: [{ scheme: "file", language: "i" }],
      initializationOptions: { runs: true },
      middleware: {
        async provideCompletionItem(document, position, completionContext, token, next) {
          const html = htmlRegion(document.getText(), position.line);
          if (html === undefined) return next(document, position, completionContext, token);
          const path = `/${encodeURIComponent(document.uri.toString())}.html`;
          virtualDocuments.set(path, html);
          return vscode.commands.executeCommand(
            "vscode.executeCompletionItemProvider",
            vscode.Uri.from({ scheme, path }),
            position,
            completionContext.triggerCharacter,
          );
        },
      },
    },
  );
  await client.start();
}

function deactivate() {
  return client?.stop();
}

module.exports = { activate, deactivate };
