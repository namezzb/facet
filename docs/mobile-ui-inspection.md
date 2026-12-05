# Facet · Agent-assisted mobile UI inspection

Facet gives a development agent a way to inspect what a mobile app rendered. A developer can hand the agent a UI tree and screenshot, then review the same snapshot in a Web Inspector. This makes a finding easier to reproduce and verify against the original screen.

## The inspection workflow

1. **Capture.** On a development app with a configured SDK, capture the native view tree, screen geometry, and a screenshot as one evidence record. Each asset retains its capture metadata.
2. **Inspect.** Locate a UI element by ID or text and inspect its properties and bounds. An agent can use MCP or CLI tools, and a developer can review the evidence in the browser.
3. **Review and reproduce.** Reopen saved evidence offline. The review workflow supports annotations, comments, and references to verification evidence. A self-contained ZIP lets a teammate reproduce the same inspection.

For example, after a layout change, a reviewer can use the tree to identify a button and inspect its bounds, then confirm the visual issue on the corresponding screenshot. A missing visibility signal stays unknown. Bounds alone cannot determine whether another view blocked the button.

## What has been verified

- An iOS simulator demo was used to capture a native view hierarchy and screenshot. The saved evidence was queried through the CLI and MCP and inspected in the browser.
- The evidence could be reopened offline after disconnecting the SDK. The ZIP export/import round trip preserved the screenshot.
- Android and HarmonyOS adapters are wired in the code. Live device acceptance for those adapters is still pending.

## Proposed Grok experiment

Give Grok before-and-after snapshots of the same demo screen and ask it to produce a regression report. Each finding would cite a node, its bounds, and the screenshot it came from. I would compare the report against manually labeled layout changes and track unsupported findings and missed issues.

## Developer references

- [README and local commands](../README.md)
- [Core, adapters, and profiles](../ARCHITECTURE.md)
- [Platform coverage and verification records](../PROGRESS.md)
- [Native SDK and integration status](../sdk/README.md)
