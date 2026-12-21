#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf '%s\n' "$1" >&2
    exit 2
}

mode=${1-apply}
case "$mode" in
    apply|--check|--revert) ;;
    *) fail "Usage: $0 [--check|--revert]" ;;
esac
(( $# <= 1 )) || fail "Usage: $0 [--check|--revert]"

agent_dir=${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}
package_dir="$agent_dir/npm/node_modules/@estebanforge/pi-antigravity-bridge"
[[ -f "$package_dir/package.json" ]] || fail "Bridge not found at $package_dir"
cd -P -- "$package_dir"
version=$(node -p 'require("./package.json").version')
[[ "$version" == 1.23.11 ]] || fail "Unsupported bridge version $version (expected 1.23.11)"

original_esc='0884488e5cea69fe9cb855fc64beaa50d932b7a909cb2c853c8905e5a7a8ec2f  src/acp/driver.ts
79b07b8022e9a26f7ba84718e93ccdb4935f29c37af25914772fef4e518d76ee  src/driver-types.ts
1bd2f2d8623367622a8ff2a7eacb59bf016f1c2e38dce096c61236997ae53134  src/provider.ts'
patched_esc='968d378f488a025021fe0d1cadb15e708607bbab1fa26838ca36b3f86307437f  src/acp/driver.ts
9706abb1e9f7b60680977e8136266bf4eb23a1bef9f5cc957ecd406bb38833ab  src/driver-types.ts
050e73518e7a8cd315460dbcf04bbe63ac904fbcb48bc7d1faf11c6a4dc29f61  src/provider.ts'
original_extra='17bfc1de0387ec94691c6abd6ae5546f24a8ca72e6969e77a421cdc3c52aa8bb  src/driver.ts
fda34758a616ebf3b436c1824c5d4a1aaee32c99a845de1530f483e0c7063721  src/compaction-preempt.ts
7a0150c872477a5e7ad9cd42116c5b2d21e9881838f5e61a10ba72b4832dff67  extensions/index.ts'
original="$original_esc"$'\n'"$original_extra"
esc_only="$patched_esc"$'\n'"$original_extra"
patched='ba66a0cf00c4ac7fedd5e6a7e5fcb10ae37b3ca9149fba87f46418ef75743d42  src/driver-types.ts
893ea17f8d3e32efb39121572e7f3e3a519d6bb5f1cebdd398575a611e94324e  src/acp/driver.ts
43802468364603ef0df7b8bb809672dc4952e59f40a9e7f50e5afdb3f8ae734e  src/driver.ts
9189459f3ed7a5f63f91dd3024e27535b5af0890f9da10757900c7cb03491659  src/compaction-preempt.ts
6d43c79c5cac0f51a4f4d992258fc8dbd8f1aab6960c45cfee84aa24970b6e21  src/provider.ts
fc66e2fc4a1fbcca3f54b9ce441742192c1841d7ce0062062c9b644c423b13ad  extensions/index.ts'

# Encode context spaces so formatting the script cannot strip them from blank lines.
esc_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/src/acp/driver.ts b/src/acp/driver.ts
--- a/src/acp/driver.ts
+++ b/src/acp/driver.ts
@@ -125,6 +125,7 @@ interface ActiveTurn {
|	 *  wait, so the driver tears down instead. */
|	promptStarted: boolean;
|	aborted: boolean;
+	detachAbort?: () => void;
|	abortedBy: "signal" | "timer" | null;
|	parks: number;
|	/** Wall-clock deadline of the overall timer; null while paused. */
@@ -187,7 +188,7 @@ export class AcpDriver implements TurnDriver {
|
|	get activeHandle(): TurnHandle | null {
|		const t = this.#active;
-		return t && !t.closed ? this.#makeHandle(t) : null;
+		return t && !t.closed && !t.aborted ? this.#makeHandle(t) : null;
|	}
|
|	set onTurnEnd(fn: ((outcome: TurnOutcome) => void) | undefined) {
@@ -289,14 +290,7 @@ export class AcpDriver implements TurnDriver {
|
|		// Abort wiring first: a kill during session setup must still settle the
|		// turn (Gate D teardown applies from the first request).
-		if (request.signal) {
-			const onAbort = () => void this.#abortTurn(turn);
-			if (request.signal.aborted) {
-				onAbort();
-			} else {
-				request.signal.addEventListener("abort", onAbort, { once: true });
-			}
-		}
+		this.#bindAbortSignal(turn, request.signal);
|
|		// Execute asynchronously: the handle returns as soon as the prompt is
|		// dispatched, and activities stream through next() (stream-json contract).
@@ -481,7 +475,7 @@ export class AcpDriver implements TurnDriver {
|				usage: settleUsage,
|				error: mapped.error,
|				finished: true,
-				aborted: mapped.aborted,
+				aborted: turn.aborted || mapped.aborted,
|			});
|		} catch (err) {
|			if (turn.closed) return;
@@ -551,13 +545,17 @@ export class AcpDriver implements TurnDriver {
|		return {
|			id: turn.id,
|			outcome: turn.outcome,
+			bindAbortSignal: (signal) => this.#bindAbortSignal(turn, signal),
|			next: () => this.#nextActivity(turn),
-			pushExternal: (activity) => this.pushExternal(activity),
+			pushExternal: (activity) => {
+				if (this.#active === turn && !turn.aborted) this.pushExternal(activity);
+			},
|		};
|	}
|
|	async #nextActivity(turn: ActiveTurn): Promise<DriverActivity | null> {
|		for (;;) {
+			if (turn.aborted) return null;
|			if (turn.buffer.length > 0) return turn.buffer.shift() ?? null;
|			if (turn.closed) return null;
|			await new Promise<void>((r) => turn.wake.push(r));
@@ -776,9 +774,23 @@ export class AcpDriver implements TurnDriver {
|			});
|	}
|
+	#bindAbortSignal(turn: ActiveTurn, signal: AbortSignal | undefined): void {
+		if (turn.closed || turn.aborted) return;
+		turn.detachAbort?.();
+		turn.detachAbort = undefined;
+		if (!signal) return;
+		const onAbort = () => void this.#abortTurn(turn);
+		if (signal.aborted) {
+			onAbort();
+			return;
+		}
+		signal.addEventListener("abort", onAbort, { once: true });
+		turn.detachAbort = () => signal.removeEventListener("abort", onAbort);
+	}
+
|	/** Send native cancellation, then wait for the prompt or tear down. */
|	async #abortTurn(turn: ActiveTurn): Promise<void> {
-		if (turn.closed) return;
+		if (turn.closed || turn.aborted) return;
|		turn.aborted = true;
|		turn.abortedBy = "signal";
|		const conn = this.#conn;
@@ -983,6 +995,8 @@ export class AcpDriver implements TurnDriver {
|			}
|		}
|		turn.closed = true;
+		turn.detachAbort?.();
+		turn.detachAbort = undefined;
|		if (turn.overallTimer) clearTimeout(turn.overallTimer);
|		if (turn.idleTimer) clearTimeout(turn.idleTimer);
|		this.#active = undefined;
diff --git a/src/driver-types.ts b/src/driver-types.ts
--- a/src/driver-types.ts
+++ b/src/driver-types.ts
@@ -151,6 +151,8 @@ export interface TurnHandle {
|	id: string;
|	/** Resolves when the turn settles (result event, exit, abort, recycle). */
|	outcome: Promise<TurnOutcome>;
+	/** Each Pi tool result opens a new stream while the ACP turn stays alive. */
+	bindAbortSignal?(signal: AbortSignal | undefined): void;
|	/** Pull the next activity. Resolves null once the activity stream closes. */
|	next(): Promise<DriverActivity | null>;
|	/** Inject a synthetic activity (bridge inbox). No-op after settle. */
diff --git a/src/provider.ts b/src/provider.ts
--- a/src/provider.ts
+++ b/src/provider.ts
@@ -2349,6 +2349,7 @@ async function runTurnDriver(
|	let stagedAgentName: string | undefined;
|	const active = isContinuation ? deps.driver.reentry() : null;
|	if (active) {
+		active.bindAbortSignal?.(options?.signal);
|		handle = active;
|	} else {
|		// Dead turn: claim NOW (single-use). A live turn claims after outcome
BRIDGE_PATCH
}

warning_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/extensions/index.ts b/extensions/index.ts
--- a/extensions/index.ts
+++ b/extensions/index.ts
@@ -57,8 +57,8 @@ import { hasAntigravityAuthMetadata } from "../src/auth-state.js";
|import { collectNativeFileOps } from "../src/native-fileops.js";
|import {
|	FAIL_REASON_AGENT_END,
-	isRoutinePreemptError,
|	preemptParkedTurnForCompaction,
+	turnEndLevel,
|	preemptParkedTurnOnAgentEnd,
|} from "../src/compaction-preempt.js";
|import { PollRunFolder, type PollRunData } from "../src/poll-fold.js";
@@ -552,9 +552,9 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|			// Error text can embed the child's stderr tail; cap it in line with
|			// the ACP driver's 200-char stderr slices.
|			{ status: outcome.status, error: outcome.error?.slice(0, 500), aborted: outcome.aborted },
-			outcome.status === "OK" || isRoutinePreemptError(outcome.error) ? "info" : "warn",
+			turnEndLevel(outcome),
|		);
-		roundTrips.failAll(FAIL_REASON_TURN_END);
+		roundTrips.failAll(FAIL_REASON_TURN_END, outcome.recycleCause);
|		// Closes a poll run that no display event flushed.
|		closePollRun();
|		// Stamp live escalations with the ended turn's conversation: the park
@@ -818,15 +818,9 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|		try {
|			// A parked turn can only be unparked by the continuation the
|			// summarizer itself blocks, so close it before the summary runs (#33).
-			const preempted = await preemptParkedTurnForCompaction(activeDriver(), roundTrips, {
+			await preemptParkedTurnForCompaction(activeDriver(), roundTrips, {
|				log: (msg, data, level) => fileLog.log(msg, data, level ?? "info"),
|			});
-			if (preempted && activeUi) {
-				activeUi.notify(
-					"Compaction interrupted a parked agy turn; its tool results will be re-sent to the next agy conversation.",
-					"warning",
-				);
-			}
|		} catch (err) {
|			fileLog.log(
|				"compaction-preempt-error",
diff --git a/src/acp/driver.ts b/src/acp/driver.ts
--- a/src/acp/driver.ts
+++ b/src/acp/driver.ts
@@ -1136,6 +1136,7 @@ export class AcpDriver implements TurnDriver {
|				conversationId: turn.sessionId,
|				status: "ERROR",
|				response: turn.response.text,
+				recycleCause: reason === "recycle" ? cause : undefined,
|				error: `ACP driver ${reason === "recycle" ? "recycled" : "shut down"} mid-turn${cause ? ` (${cause})` : ""}`,
|				finished: true,
|				aborted: false,
diff --git a/src/compaction-preempt.ts b/src/compaction-preempt.ts
--- a/src/compaction-preempt.ts
+++ b/src/compaction-preempt.ts
@@ -3,7 +3,7 @@
|// Tombstoned parks keep late delivery after the rotation; escalated calls
|// are spared (agy holds their poll handle, the turn is not blocked on pi).
|
-import type { TurnDriver } from "./driver-types.js";
+import type { TurnDriver, TurnOutcome } from "./driver-types.js";
|import type { ToolRoundTrips } from "./provider.js";
|
|/** close() cause recorded in the recycle stats and the settled outcome
@@ -24,6 +24,11 @@ export function isRoutinePreemptError(error?: string): boolean {
|	);
|}
|
+export function turnEndLevel(outcome: TurnOutcome): "debug" | "info" | "warn" {
+	if (outcome.recycleCause === COMPACTION_PREEMPT_CAUSE) return "debug";
+	return outcome.status === "OK" || isRoutinePreemptError(outcome.error) ? "info" : "warn";
+}
+
|export interface PreemptOpts {
|	/** Bounds driver.close(): a stuck child teardown must not stall pi's
|	 *  compaction flow, which awaits this handler. */
@@ -68,7 +73,7 @@ async function closeParkedTurn(
|	if (result === "timeout") {
|		log?.(`${eventName}-close-timeout`, { closeTimeoutMs }, "warn");
|	}
-	log?.(eventName, { cause }, "info");
+	log?.(eventName, { cause }, cause === COMPACTION_PREEMPT_CAUSE ? "debug" : "info");
|	return true;
|}
|
diff --git a/src/driver-types.ts b/src/driver-types.ts
--- a/src/driver-types.ts
+++ b/src/driver-types.ts
@@ -118,6 +118,7 @@ export type DriverActivity =
|
|export interface TurnOutcome {
|	conversationId?: string;
+	recycleCause?: string;
|	status: "OK" | "ERROR" | "UNKNOWN";
|	response: string;
|	error?: string;
diff --git a/src/driver.ts b/src/driver.ts
--- a/src/driver.ts
+++ b/src/driver.ts
@@ -829,7 +829,7 @@ export class StreamDriver implements TurnDriver {
|		this.#failTurn(turn, message, label);
|	}
|
-	#failTurn(turn: ActiveTurn, message: string, deadline?: "timeout" | "stall"): void {
+	#failTurn(turn: ActiveTurn, message: string, deadline?: "timeout" | "stall", recycleCause?: string): void {
|		this.#settle(turn, {
|			conversationId: turn.conversationId,
|			status: "ERROR",
@@ -839,6 +839,7 @@ export class StreamDriver implements TurnDriver {
|			finished: true,
|			aborted: false,
|			deadline,
+			recycleCause,
|		});
|	}
|
@@ -867,7 +868,8 @@ export class StreamDriver implements TurnDriver {
|		this.#log(`close:${reason}${cause ? `:${cause}` : ""}`);
|		const turn = this.#active;
|		if (turn && !turn.closed) {
-			this.#failTurn(turn, `agy driver ${reason === "recycle" ? "recycled" : "shut down"} mid-turn${cause ? ` (${cause})` : ""}`);
+			const message = `agy driver ${reason === "recycle" ? "recycled" : "shut down"} mid-turn${cause ? ` (${cause})` : ""}`;
+			this.#failTurn(turn, message, undefined, reason === "recycle" ? cause : undefined);
|		}
|		// Home disposal must NOT be gated on a live child: the child can exit
|		// (or be deadline-killed) well before close runs, and an early return
diff --git a/src/provider.ts b/src/provider.ts
--- a/src/provider.ts
+++ b/src/provider.ts
@@ -59,7 +59,7 @@ import path from "node:path";
|import { TurnDiffContext, createExecGitOps, formatInlineDiff, parseEditToolInput } from "./diff-render.js";
|import { carrierScrubInfo, stageSyspromptAgent } from "./sysprompt-agent.js";
|import { buildImageNote, stagePromptImages } from "./prompt-images.js";
-import { FAIL_REASON_AGENT_END } from "./compaction-preempt.js";
+import { COMPACTION_PREEMPT_CAUSE, FAIL_REASON_AGENT_END } from "./compaction-preempt.js";
|
|const DEFAULT_TIMEOUT_MIN = 10;
|
@@ -1273,7 +1273,7 @@ export class ToolRoundTrips {
|	/** Failed bridge parks: the pi tool keeps running and its toolResult will
|	 *  arrive with the park already gone. Bounded; consumed by the
|	 *  late-delivery path (see buildLateResultPrompt). */
-	#dead = new Map<string, { name: string; reason: string }>();
+	#dead = new Map<string, { name: string; reason: string; deferred: boolean }>();
|	#escalations = new EscalationRegistry();
|	#escalateAfterMs: number | ((name: string) => number);
|	#escalatedTimeoutMs: number | (() => number);
@@ -1316,13 +1316,25 @@ export class ToolRoundTrips {
|	}
|
|	/** Take and clear the tombstone for a failed park, if any. */
-	consumeDead(toolCallId: string): { name: string; reason: string } | undefined {
+	consumeDead(toolCallId: string, isError = false): { name: string; reason: string } | undefined {
|		const dead = this.#dead.get(toolCallId);
|		if (!dead) return undefined;
|		this.#dead.delete(toolCallId);
+		if (dead.deferred && isError) {
+			this.#log("round-trip-fail", { callId: toolCallId, name: dead.name, reason: "Pi reported a tool error" }, "warn");
+		}
|		return dead;
|	}
|
+	/** Keep the tombstone for a late result, but report a missing handoff only once. */
+	warnMissingCompactionResults(): void {
+		for (const [callId, dead] of this.#dead) {
+			if (!dead.deferred) continue;
+			dead.deferred = false;
+			this.#log("round-trip-fail", { callId, name: dead.name, reason: "result missing after compaction" }, "warn");
+		}
+	}
+
|	/** Poll view for an escalated call (undefined when the id never escalated:
|	 *  fast calls settle synchronously and need no handle). */
|	poll(callId: string): PollView | undefined {
@@ -1468,7 +1480,7 @@ export class ToolRoundTrips {
|	 *  handle, and the agy turn ending does NOT make the still-running pi tool
|	 *  a failure. They settle through resolve(), their own 30m timer, or an
|	 *  abort signal on the pi tool call. */
-	failAll(reason: string): void {
+	failAll(reason: string, recycleCause?: string): void {
|		for (const id of [...this.#pending.keys()]) {
|			const entry = this.#pending.get(id);
|			if (entry?.kind === "approval") {
@@ -1476,11 +1488,11 @@ export class ToolRoundTrips {
|				continue;
|			}
|			if (entry?.kind === "bridge" && entry.escalated) continue;
-			this.#fail(id, reason);
+			this.#fail(id, reason, { recycleCause });
|		}
|	}
|
-	#fail(callId: string, reason: string, { tombstone = true }: { tombstone?: boolean } = {}): void {
+	#fail(callId: string, reason: string, { tombstone = true, recycleCause }: { tombstone?: boolean; recycleCause?: string } = {}): void {
|		const entry = this.#pending.get(callId);
|		if (!entry) return;
|		if (entry.kind === "rt") {
@@ -1492,11 +1504,16 @@ export class ToolRoundTrips {
|		clearTimeout(entry.timer);
|		if (entry.escalateTimer) clearTimeout(entry.escalateTimer);
|		if (entry.onAbort && entry.signal) entry.signal.removeEventListener("abort", entry.onAbort);
+		const deferred = tombstone && recycleCause === COMPACTION_PREEMPT_CAUSE;
|		if (tombstone) {
-			this.#dead.set(callId, { name: entry.name, reason });
+			this.#dead.set(callId, { name: entry.name, reason, deferred });
|			while (this.#dead.size > MAX_PARK_TOMBSTONES) {
|				const oldest = this.#dead.keys().next().value;
|				if (oldest === undefined) break;
+				const evicted = this.#dead.get(oldest);
+				if (evicted?.deferred) {
+					this.#log("round-trip-fail", { callId: oldest, name: evicted.name, reason: "deferred result evicted" }, "warn");
+				}
|				this.#dead.delete(oldest);
|			}
|		}
@@ -1506,7 +1523,7 @@ export class ToolRoundTrips {
|		}
|		entry.reject!(new Error(reason));
|		this.#getDriver().kickIdle();
-		this.#log("round-trip-fail", { callId, name: entry.name, reason }, tombstone ? undefined : "debug");
+		this.#log("round-trip-fail", { callId, name: entry.name, reason }, !tombstone || deferred ? "debug" : "warn");
|	}
|
|	/** Park the MCP call: inject into the live agy turn. Fast calls settle
@@ -2190,7 +2207,7 @@ async function runTurnDriver(
|	const late: LateToolResult[] = [];
|	if (!ephemeral && !isContinuation) {
|		for (const r of collectToolResults(context.messages, deps.roundTrips.deadIds)) {
-			const dead = deps.roundTrips.consumeDead(r.toolCallId);
+			const dead = deps.roundTrips.consumeDead(r.toolCallId, r.isError);
|			if (dead)
|				late.push({
|					name: dead.name,
@@ -2200,6 +2217,7 @@ async function runTurnDriver(
|					images: r.images.length > 0 ? r.images : undefined,
|				});
|		}
+		deps.roundTrips.warnMissingCompactionResults();
|		if (late.length > 0) {
|			deps.log?.("late-result", { tools: late.map((l) => l.name), freshConversation: !existing?.conversationId }, "info");
|		}
BRIDGE_PATCH
}

if sha256sum --check --status <<<"$original"; then
    state=original
elif sha256sum --check --status <<<"$esc_only"; then
    state=esc-only
elif sha256sum --check --status <<<"$patched"; then
    state=patched
else
    fail "Unexpected bridge source files in $PWD. No changes made."
fi

if [[ "$mode" == --check ]]; then
    printf 'Bridge %s is %s (%s)\n' "$version" "$state" "$PWD"
    [[ "$state" == patched ]]
    exit
fi

flags=()
expected=$patched
target=patched
if [[ "$mode" == --revert ]]; then
    flags=(--reverse)
    expected=$original
    target=original
fi
if [[ "$state" == "$target" ]]; then
    printf 'Bridge %s is already %s.\n' "$version" "$state"
    exit 0
fi

bridge_diff() {
    case "$state/$target" in
        original/patched|patched/original) esc_diff; warning_diff ;;
        esc-only/patched) warning_diff ;;
        esc-only/original) esc_diff ;;
        *) fail "Unexpected transition: $state to $target" ;;
    esac
}

bridge_diff | git apply --check "${flags[@]}"
bridge_diff | git apply "${flags[@]}"
sha256sum --check --status <<<"$expected" || fail "Verification failed. Inspect $PWD before restarting Pi."
printf 'Bridge %s is now %s. Restart Pi to load the change.\n' "$version" "$target"
