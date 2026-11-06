import { toolCatalog } from '../../contracts/tools.js';
import { commandLine } from '../cli/index.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function mcpPlugin(options: { onClose(): void }): PluginDefinition {
  return {
    id: 'builtin.mcp', title: 'MCP stdio', description: '通过标准 MCP 暴露同一工具目录，无 HTTP 常驻服务。', provides: [], requires: [toolCatalog],
    load: async () => {
      const [{ Server }, { StdioServerTransport }, { CallToolRequestSchema, ListToolsRequestSchema }] = await Promise.all([
        import('@modelcontextprotocol/sdk/server/index.js'), import('@modelcontextprotocol/sdk/server/stdio.js'), import('@modelcontextprotocol/sdk/types.js'),
      ]);
      return { async activate(ctx) {
        const catalog = ctx.use(toolCatalog);
        const server = new Server({ name: 'facet', version: '0.1.0' }, { capabilities: { tools: {} } });
        server.setRequestHandler(ListToolsRequestSchema, async () => ({ tools: catalog.list() }));
        server.setRequestHandler(CallToolRequestSchema, async (request, extra) => {
          const result = await catalog.invoke(request.params.name, request.params.arguments, { signal: extra.signal });
          return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result, isError: !result.ok };
        });
        server.onerror = error => console.error('[facet:mcp]', error.message);
        server.onclose = options.onClose;
        ctx.effect('MCP pipe lifetime', () => {
          const closed = () => options.onClose();
          process.stdin.once('end', closed);
          process.stdout.once('error', closed);
          return () => { process.stdin.off('end', closed); process.stdout.off('error', closed); };
        });
        ctx.effect('MCP stdio transport', () => () => server.close());
        await server.connect(new StdioServerTransport());
      } };
    },
  };
}

export function remoteMcpPlugin(options: { onClose(): void }): PluginDefinition {
  return {
    id: 'builtin.remote-mcp', title: '远程 MCP stdio', description: '把远端 device-host 工具目录转为本地 MCP stdio。', provides: [], requires: [commandLine],
    load: async () => {
      const [{ Server }, { StdioServerTransport }, { CallToolRequestSchema, ListToolsRequestSchema }] = await Promise.all([
        import('@modelcontextprotocol/sdk/server/index.js'), import('@modelcontextprotocol/sdk/server/stdio.js'), import('@modelcontextprotocol/sdk/types.js'),
      ]);
      return { async activate(ctx) {
        const cli = ctx.use(commandLine); const server = new Server({ name: 'facet-remote', version: '0.1.0' }, { capabilities: { tools: {} } });
        server.setRequestHandler(ListToolsRequestSchema, async () => ({ tools: await cli.tools() }));
        server.setRequestHandler(CallToolRequestSchema, async (request, extra) => {
          const result = await cli.call(request.params.name, request.params.arguments ?? {}, { signal: extra.signal });
          return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result, isError: !result.ok };
        });
        server.onerror = error => console.error('[facet:remote-mcp]', error.message); server.onclose = options.onClose;
        ctx.effect('remote MCP pipe lifetime', () => { const closed = () => options.onClose(); process.stdin.once('end', closed); process.stdout.once('error', closed); return () => { process.stdin.off('end', closed); process.stdout.off('error', closed); }; });
        ctx.effect('remote MCP stdio transport', () => () => server.close()); await server.connect(new StdioServerTransport());
      } };
    },
  };
}
