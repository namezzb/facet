import { toolCatalog } from '../../contracts/tools.js';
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
