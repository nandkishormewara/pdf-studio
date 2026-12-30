import './environment';
import { parseArgs } from 'node:util';
import { serveStdio } from '@modelcontextprotocol/server/stdio';
import pkg from '../package.json';
import { Files } from './files';
import { createServer } from './tools';

const HELP = `PDF tools for AI assistants (MCP server on stdin and stdout).

Usage: pdf-studio-mcp <folder> [more folders] [options]

The assistant can read the PDFs in these folders, and saves changes as new files.

  --server <url>   A PDF Studio server, for signing, redaction, OCR and Office files
  --author <name>  Name on the comments it adds (default: AI assistant)
  --version        Print the version
  --help           Print this text
`;

try {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: { server: { type: 'string' }, author: { type: 'string', default: 'AI assistant' }, version: { type: 'boolean' }, help: { type: 'boolean', short: 'h' } },
  });
  if (values.help) process.stdout.write(HELP);
  else if (values.version) process.stdout.write(`${pkg.version}\n`);
  else {
    if (!positionals.length) throw new Error('Name at least one folder with PDFs.');
    if (values.server && !/^https?:\/\//.test(values.server)) throw new Error('--server needs an address such as http://localhost:8787.');
    const files = await Files.in(positionals);
    const handle = serveStdio(() => createServer({ files, version: pkg.version, author: values.author, server: values.server }));
    for (const signal of ['SIGINT', 'SIGTERM'] as const) process.on(signal, () => { void handle.close().finally(() => process.exit(0)); });
  }
} catch (e) {
  process.stderr.write(`${e instanceof Error ? e.message : e}\n\n${HELP}`);
  process.exitCode = 1;
}
