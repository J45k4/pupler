// Optional independent MCP transport. Commands arrive on a private stdin
// pipe from the Flexscript fixture, never from a network listener or argv.
import { createInterface } from "node:readline"
import { Client } from "@modelcontextprotocol/sdk/client/index.js"
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js"

const clients = new Map()
async function run({ url, token, method, params }) {
	const endpoint = new URL(url)
	if (endpoint.protocol !== "http:" || endpoint.hostname !== "127.0.0.1" || endpoint.pathname !== "/mcp") {
		throw new Error("Expected an isolated Pupler server")
	}
	let client = clients.get(token)
	if (!client) {
		client = new Client({ name: "Pupler SDK compatibility", version: "1" })
		const transport = new StreamableHTTPClientTransport(endpoint, {
			requestInit: { headers: { Authorization: `Bearer ${token}` }, redirect: "error" },
		})
		await client.connect(transport)
		clients.set(token, client)
	}
	switch (method) {
		case "initialize": return client.getServerVersion()
		case "tools/list": return client.listTools()
		case "tools/call": return client.callTool(params)
		default: throw new Error("Unknown SDK command")
	}
}

try {
	const lines = createInterface({ input: process.stdin, crlfDelay: Infinity })
	for await (const line of lines) {
		if (!line) break
		const result = await run(JSON.parse(line))
		process.stdout.write(JSON.stringify(result) + "\n")
	}
} finally {
	process.stdin.destroy()
	await Promise.all([...clients.values()].map(client => client.close()))
}
