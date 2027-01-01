// SPDX-License-Identifier: GPL-3.0-or-later

const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

async function activate(context) {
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
    },
  );
  await client.start();
}

function deactivate() {
  return client?.stop();
}

module.exports = { activate, deactivate };
