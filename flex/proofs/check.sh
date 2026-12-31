#!/bin/sh
# Invoked from the project root by flex/build.sh with the same compiler as
# the native server. Negative controls mutate only temporary copies.
set -eu
compiler=$1
work=$(mktemp -d dist/.pupler-proof.XXXXXX)
trap 'rm -rf -- "$work"' EXIT

# First check the standalone SDK, then the application's permission and
# domain contracts against the same functions used in the server.
sh ./flexscript/scripts/verify-web.sh "$compiler"
mkdir "$work/proofs"
if ! "$compiler" verify flex/proofs/flows.flex --no-trusted > "$work/report" 2>&1; then
	cat "$work/report" >&2
	exit 1
fi
cat "$work/report"
grep -Eq '^Verified roots: ([1-9][0-9]*)/\1; trusted external assumptions: none$' "$work/report"

# A missing annotation or import must fail even if the remaining roots pass.
awk '
	/^fn / && FILENAME !~ /\/proofs\// {split($2, parts, "("); production[parts[1]] = 1}
	/^(spec )?fn / && FILENAME ~ /\/proofs\// {split($1 == "fn" ? $2 : $3, parts, "("); roots[parts[1]] = 1}
	/^RESULT / {delete roots[$2]}
	/checked call closure:/ {for (i = 4; i <= NF; i++) delete production[$i]}
	END {
		for (name in roots) {print "Missing proof root", name; failed = 1}
		for (name in production) {print "Unchecked production function", name; failed = 1}
		exit failed
	}
' flex/policy.flex flex/amounts.flex flex/costs.flex flex/intervals.flex flex/paging.flex flex/retries.flex \
	flex/proofs/permissions.flex flex/proofs/flows.flex flex/proofs/amounts.flex flex/proofs/costs.flex \
	flex/proofs/intervals.flex flex/proofs/paging.flex flex/proofs/retries.flex "$work/report"

sh flex/proofs/check-models.sh "$compiler"

"$compiler" flex/proofs/native.flex -o "$work/native"
"$work/native"

# Mutate one of the production steps. The counterexample must exercise
# that precise function, including when a root calls several helpers.
# The paging and cost modules import the shared fixed-point arithmetic.
cp flex/amounts.flex "$work/"
fault() {
	module=$1
	target=$2
	step=$3
	contracts=$module
	if [ "$module" = policy ]; then contracts=permissions; fi
	sed "$4" "flex/$module.flex" > "$work/$module.flex"
	if cmp -s "flex/$module.flex" "$work/$module.flex"; then echo "Mutation missed $step" >&2; exit 1; fi
	awk -v target="$target" '
		BEGIN {RS = ""; ORS = "\n\n"}
		/import "/ || /spec fn / || index($0, "fn " target "(") {print}
	' "flex/proofs/$contracts.flex" > "$work/proofs/negative.flex"
	if "$compiler" verify "$work/proofs/negative.flex" --no-trusted > "$work/broken" 2>&1 ||
		! grep -q "^COUNTEREXAMPLE: .* in $target " "$work/broken" ||
		! grep -Eq "^  concrete replay: call $target( .*)? call $step( |$)" "$work/broken"; then
		cat "$work/broken" >&2
		echo "Expected a replayed counterexample in $target for $step" >&2
		exit 1
	fi
	cp "flex/$module.flex" "$work/"
	echo "Rejected broken $module in $target ($step)"
}
negative() {
	fault policy "check_$1" "policy_$1" "$2"
}
negative list 's/member_list, rank, required, 4)/member_list, rank, 1, 4)/'
negative list 's/allowed \&\& web_require_acl/web_require_acl/'
negative account 's/return grants \& ~0x30000;/return grants;/'
negative toggle 's/fields == 1/fields >= 1/'
negative location 's/!edit \&\& shared/shared/'
negative delegated 's/policy_effective(grant, is_admin) \& account/policy_effective(grant, is_admin)/'
negative project_move 's/can_write_time \&\& policy_time_visible/policy_time_visible/'
negative list 's/web_require_acl(actor, list, member, member_list/web_require_acl(actor, list, actor, member_list/'
negative list 's/web_require_acl(actor, list, member, member_list/web_require_acl(actor, list, member, list/'
negative connection 's/!revoked \&\& web_require_owner(actor, owner)/!revoked/'
negative update_offer 's/now - checked >= 300000/now - checked > 300000/'
negative update_offer 's/latest > installed/latest >= installed/'
negative update_start 's/if !confirmed/if 0/'
negative update_start 's/busy || offer != 2/offer != 2/'
negative retry_client 's/mono_sync_owner(actor, owner, same_client)/mono_sync_owner(actor, actor, same_client)/'
negative retry_result 's/mono_sync_readable(deletion, snapshot, current)/mono_sync_readable(deletion, snapshot, 1)/'
negative retry_result 's/mono_sync_readable(deletion, snapshot, current)/mono_sync_readable(deletion, 1, current)/'
negative upload 's/if consumed || uploaded/if consumed/'
negative effective 's/return grant \& 0xffff;/return grant;/'
negative select 's/return mcp_select(policy_effective(offered, is_admin), selection);/return selection;/'
negative missing 's/if team { required/if 0 { required/'
negative registration 's/count == 2 \&\& team == alternate/count == 2/'

fault amounts check_stock stock_remaining 's/return available - requested;/return available;/'
fault amounts check_stock_full stock_available 's/if consumed { return 0; }/if consumed { return quantity; }/'
fault amounts check_receipt_rounding money_round 's/return (micros + divisor/return (micros + (tail >= 500000) + divisor/'
fault amounts check_unit_price money_micros 's/let micros = whole \* price/let micros = whole * (price \/ 100 * 100 + (price % 100 >= 50) * 100)/'
fault amounts check_discount money_signed 's/return -units;/return units;/'
fault costs check_converted_cost cost_product 's/1000000) \* rate;/1000000) * 100000;/'
fault costs check_cost_carry cost_normalize 's/low >= 100000000000/low > 100000000000/'
fault costs check_cost_borrow cost_normalize 's/(high > 0 \&\& low < 0)/0/'
fault costs check_weekly_threshold cost_round 's/(tail \* factor) \/ 100000000000/0/'
fault intervals check_valid_instant valid_instant 's/return dt_valid(ms);/return ms >= 0 \&\& dt_valid(ms);/'
fault intervals check_valid_instant valid_instant 's/return dt_valid(ms);/return ms == dt_invalid() || dt_valid(ms);/'
fault intervals check_valid_time_range valid_time_range 's/valid_instant(end) \&\& start < end/valid_instant(end) \&\& start <= end/'
fault intervals check_epoch_interval window_start 's/if from == dt_invalid()/if from < 0/'
fault intervals check_split_allowed split_allowed 's/start < split/start <= split/'
fault intervals check_split_duration elapsed_ms 's/return end - start;/return (end - start) \/ 1000 * 1000;/'
fault intervals check_time_sum accumulate_ms 's/total > 9007199254740991/total >= 9007199254740991/'
fault intervals check_window_start window_start 's/if from == dt_invalid()/if from < 0/'
fault intervals check_day_edge day_edge 's/previous < ms/previous <= ms/'
fault retries check_retry_alias retry_alias 's/!id \&\& creating/creating/'
fault retries check_retry_resolved retry_resolved 's/ || deleted ||/ ||/'
fault retries check_retry_revision retry_revision 's/target > 0 \&\& target == previous/target > 0/'
fault retries check_retry_stopped retry_stopped 's/previous != started/previous == started/'
fault retries check_retry_stopped retry_stopped 's/ \&\& same_owner \&\& joined/ \&\& joined/'
fault retries check_retry_stopped retry_stopped 's/ \&\& joined \&\&/ \&\&/'
fault retries check_retry_stopped retry_stopped 's/before < after/before <= after/'
fault retries check_switch_edit retry_stopped 's/before < after/before == after/'
fault retries check_switch_edit retry_revision 's/mono_sync_version(supplied, matches,/mono_sync_version(supplied, 1,/'
fault retries check_switch_dependency retry_revision 's/target > 0 \&\& target == previous/target > 0/'
fault retries check_retry_commit retry_commit 's/changed \&\& staged \&\& !failed/changed \&\& !failed/'
fault paging check_cursor_eligible page_older 's/dt_valid(ms)/ms >= 0/'
fault paging check_cursor_tie page_older 's/id < before_id/id <= before_id/'
fault paging check_cursor_emit page_offer 's/room - 1/room/'
fault paging check_cursor_full page_offer 's/if !room { return -1; }/if !room { return 1; }/'
fault paging check_cursor_next page_next_offset 's/return offset + returned;/return offset + returned + 1;/'
fault paging check_offset_slice page_stop 's/return dt_earlier(total, offset + limit);/return offset + limit;/'
fault paging check_calendar_step page_next_day 's/if !dt_valid_day(day + 1)/if !dt_valid_day(day)/'
fault paging check_calendar_more page_days_left 's/start < to/start <= to/'
