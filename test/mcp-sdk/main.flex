import "../mcp.flex";
import "../mcp-products-todos.flex";
import "../mcp-time.flex";
import "../mcp-integration.flex";

fn main(argc, argv) {
	init_cases(argc, argv);
	mcp_adapter = h_args("node", h_absolute("test/mcp-sdk/client.mjs"), 0, 0, 0, 0);
	run_mcp();
	run_mcp_products_todos();
	run_mcp_time();
	run_mcp_integration();
	let total = load64(checks + 8);
	h_print(2, h_cat3("MCP SDK requests: ", m_int(total), "\n"));
	if !total { h_die("No SDK requests were made. Select a case that uses the SDK."); }
	return summarize();
}
