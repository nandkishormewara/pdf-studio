import { expect, it } from 'vitest';
import pkg from '../package.json';
import server from '../server.json';

it('has a listing for the MCP Registry that matches the package', () => {
  expect(server.name).toBe(pkg.mcpName);
  expect(server.version).toBe(pkg.version);
  expect(server.packages.map((p) => [p.identifier, p.version])).toEqual([[pkg.name, pkg.version]]);
  expect(server.description.length).toBeLessThanOrEqual(100);
});
