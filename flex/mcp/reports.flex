import "intervals.flex";

fn mcp_compare(args, zone, entries) {
	let current = mcp_summary(mcp_period(j_get(args, "current"), zone, 0, entries), entries);
	if !current || problem { return 0; }
	let previous = mcp_summary(mcp_period(j_get(args, "previous"), zone, 0, entries), entries);
	if !previous || problem { return 0; }
	let before = total_milliseconds(previous);
	let diff = total_milliseconds(current) - before;
	let out = j_object();
	j_add(out, "current", current);
	j_add(out, "previous", previous);
	j_add(out, "difference_seconds", seconds_number(diff));
	j_add(out, "change_percent", mcp_ratio(diff, before, 10000));
	return out;
}

fn mcp_report(tool, owner, args, zone) {
	if m_eq(tool, "list_time_entries") { return mcp_list_entries(args); }
	let entries = mcp_report_rows(owner, args);
	if !entries || problem { return 0; }
	if m_eq(tool, "compare_time_periods") { return mcp_compare(args, zone, entries); }
	let fallback = "today";
	if m_eq(tool, "get_daily_time_report") { fallback = "this_week"; }
	let period = mcp_period(args, zone, fallback, entries);
	if !period { return 0; }
	if m_eq(tool, "get_time_report") { return mcp_summary(period, entries); }
	if m_eq(tool, "get_daily_time_report") { return mcp_daily(period, entries, args); }
	return mcp_interval_page(tool, period, entries, args);
}

// Native requests run serially. Restore the process zone on errors as well
// as successful calls, before performing any network I/O.
fn mcp_zoned_report(tool, owner, args) {
	let zone = field(args, "timezone");
	if !zone_exists(zone) { return field_error("timezone"); }
	if !set_zone(zone) { return 0; }
	let result = mcp_report(tool, owner, args, zone);
	set_zone(default_zone);
	return result;
}
