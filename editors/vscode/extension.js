// SPDX-License-Identifier: GPL-3.0-or-later

// Starts 'i lsp'. The server answers in i, C#, and F#. In HTML regions, the extension asks the HTML support of
// Visual Studio Code through a virtual document that contains only the region.
const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

const scheme = "i-html";
const virtualDocuments = new Map();
let client;

/** Returns the text of the HTML region that contains a line, with all other lines blank, or undefined. */
function htmlRegion(text, line) {
  const lines = text.split("\n");
  let start = -1;
  for (let n = line; n >= 0; n--) {
    const divider = /^---[ \t]+(\S+)/.exec(lines[n]);
    if (divider) {
      if (divider[1] !== "HTML" || n === line) return undefined;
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
  client = new LanguageClient(
    "i",
    "i",
    { command, args },
    {
      documentSelector: [{ scheme: "file", language: "i" }],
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
