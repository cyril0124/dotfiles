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
[[ "$version" == 1.24.3 ]] || fail "Unsupported bridge version $version (expected 1.24.3)"

original_esc='079ef91a6e4bd825cdd4a14f620a21cfe63180a375058d81bd966471fe32db2d  src/acp/driver.ts
ae3866c04bb88c8130e64614394f5e3b52207729be266dfa45be2f745cac678e  src/driver-types.ts
db085a7d3d82ee61afbbc5ad25b43c6140562fc7f99d739f409900e84913ace0  src/provider.ts'
patched_esc='73a25b1c7ee09bdd87f1050d8ceef38dadf9a4a4f258cb386bcfa079161d0670  src/acp/driver.ts
68ec90f0e9e800e8783119e64abb7e4a104eafd9d8f216e9692df7082ebac9ee  src/driver-types.ts
c8f4e4a91878ec03e5f4c717109cebe73f18197fbbfca0f88477c2226580ad21  src/provider.ts'
original_extra='dc7f2494e536875131a1923120180196d46874cc962507347a9a751dd9faa26e  src/driver.ts
9e918dd03eb969e70cbe762f0c91fd5ab0c18959aba5a628711d71f559b056e7  src/compaction-preempt.ts
def77158121ee6dcb97c0246cd12f14fe8132ded1011576fd8b403082e622a25  extensions/index.ts'
original="$original_esc"$'\n'"$original_extra"
esc_only="$patched_esc"$'\n'"$original_extra"
warning_only='b9b734601d86156b135b6f5a29fc3c0e8c9db5c4be1ab95be95b7e7ead3b614f  src/driver-types.ts
0b1b34cecb0f0e8877ec9c8f90c83b263e7fdbaf49d8c839d32436509ee3d162  src/acp/driver.ts
281e49da4ee1dc5d8c080973df4f3f42183c3e740a714942625e9866a0667c6b  src/driver.ts
f0f16ca22fd607702b6bd7ab4339cb2cdc888aa341e3cad7882eed34d51b2c94  src/compaction-preempt.ts
0c2cade9904d5bf11ac001d21993dd6f9565af3dea39afdc1fc3ca6caac3eb49  src/provider.ts
db148bcb00312e144c65f9685012f34dd5f77906d43a488059a56cd02ff7a369  extensions/index.ts'
patched='b9b734601d86156b135b6f5a29fc3c0e8c9db5c4be1ab95be95b7e7ead3b614f  src/driver-types.ts
0b1b34cecb0f0e8877ec9c8f90c83b263e7fdbaf49d8c839d32436509ee3d162  src/acp/driver.ts
281e49da4ee1dc5d8c080973df4f3f42183c3e740a714942625e9866a0667c6b  src/driver.ts
f0f16ca22fd607702b6bd7ab4339cb2cdc888aa341e3cad7882eed34d51b2c94  src/compaction-preempt.ts
0c2cade9904d5bf11ac001d21993dd6f9565af3dea39afdc1fc3ca6caac3eb49  src/provider.ts
43178754ad8326ae5571bac175435262eb8be13fe411464db5d85d79352f70ef  extensions/index.ts'

# Encode context spaces so formatting the script cannot strip them from blank lines.
esc_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/src/acp/driver.ts b/src/acp/driver.ts
--- a/src/acp/driver.ts
+++ b/src/acp/driver.ts
@@ -134,6 +134,7 @@ interface ActiveTurn {
|	 *  wait, so the driver tears down instead. */
|	promptStarted: boolean;
|	aborted: boolean;
+	detachAbort?: () => void;
|	abortedBy: "signal" | "timer" | null;
|	parks: number;
|	/** Wall-clock deadline of the overall timer; null while paused. */
@@ -197,7 +198,7 @@ export class AcpDriver implements TurnDriver {
|
|	get activeHandle(): TurnHandle | null {
|		const t = this.#active;
-		return t && !t.closed ? this.#makeHandle(t) : null;
+		return t && !t.closed && !t.aborted ? this.#makeHandle(t) : null;
|	}
|
|	set onTurnEnd(fn: ((outcome: TurnOutcome) => void) | undefined) {
@@ -322,14 +323,7 @@ export class AcpDriver implements TurnDriver {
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
@@ -514,7 +508,7 @@ export class AcpDriver implements TurnDriver {
|				usage: settleUsage,
|				error: mapped.error,
|				finished: true,
-				aborted: mapped.aborted,
+				aborted: turn.aborted || mapped.aborted,
|			});
|		} catch (err) {
|			if (turn.closed) return;
@@ -584,13 +578,17 @@ export class AcpDriver implements TurnDriver {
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
@@ -861,9 +859,23 @@ export class AcpDriver implements TurnDriver {
|		);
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
@@ -1068,6 +1080,8 @@ export class AcpDriver implements TurnDriver {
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
@@ -152,6 +152,8 @@ export interface TurnHandle {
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
@@ -2399,6 +2399,7 @@ async function runTurnDriver(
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
@@ -61,8 +61,8 @@ import { hasAntigravityAuthMetadata } from "../src/auth-state.ts";
|import { collectNativeFileOps } from "../src/native-fileops.ts";
|import {
|	FAIL_REASON_AGENT_END,
-	isRoutinePreemptError,
|	preemptParkedTurnForCompaction,
+	turnEndLevel,
|	preemptParkedTurnOnAgentEnd,
|} from "../src/compaction-preempt.ts";
|import { PollRunFolder, type PollRunData } from "../src/poll-fold.ts";
@@ -639,11 +639,11 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|			// Error text can embed the child's stderr tail; cap it in line with
|			// the ACP driver's 200-char stderr slices.
|			{ status: outcome.status, error: outcome.error?.slice(0, 500), aborted: outcome.aborted },
-			outcome.status === "OK" || isRoutinePreemptError(outcome.error) ? "info" : "warn",
+			turnEndLevel(outcome),
|		);
|		pendingNativeTools = 0;
|		activeUi?.setStatus("agy-native", undefined);
-		roundTrips.failAll(FAIL_REASON_TURN_END);
+		roundTrips.failAll(FAIL_REASON_TURN_END, outcome.recycleCause);
|		// Closes a poll run that no display event flushed.
|		closePollRun();
|		// Stamp live escalations with the ended turn's conversation: the park
@@ -907,15 +907,9 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|		try {
|			// A parked turn (escalated included) can only be unparked by the
|			// continuation the summarizer blocks, so close it before the summary runs (#33).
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
@@ -153,6 +153,7 @@ interface ActiveTurn {
|	 *  (the reporter's stopReason "stop" after a failed run_command). */
|	sawToolError: boolean;
|	lastToolError: { name: string; message: string } | null;
+	preemptCause?: string;
|}
|
|/** Map our config knobs onto ACP session modes. skipPermissions=false also
@@ -1052,6 +1053,7 @@ export class AcpDriver implements TurnDriver {
|		// explicitly set value).
|		outcome.promptAttempted ??= turn.promptStarted;
|		outcome.promptTerminal ??= turn.sawResult;
+		outcome.recycleCause ??= turn.preemptCause;
|		const flushed = turn.response.flush();
|		if (flushed) {
|			turn.textDeltas += 1;
@@ -1268,6 +1270,7 @@ export class AcpDriver implements TurnDriver {
|		}
|		const cancelTimeoutMs = opts.cancelTimeoutMs ?? DEFAULT_PREEMPT_CANCEL_TIMEOUT_MS;
|		this.#log(`preempt:${cause}`, { sessionId: turn.sessionId, cancelTimeoutMs });
+		turn.preemptCause = cause;
|		turn.aborted = true;
|		turn.abortedBy = "signal";
|		try {
@@ -1305,6 +1308,7 @@ export class AcpDriver implements TurnDriver {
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
@@ -4,7 +4,7 @@
|// delivery too, since their result can only reach agy through the continuation
|// the summary blocks.
|
-import type { TurnDriver } from "./driver-types.ts";
+import type { TurnDriver, TurnOutcome } from "./driver-types.ts";
|import type { ToolRoundTrips } from "./provider.ts";
|
|/** close() cause recorded in the recycle stats and the settled outcome
@@ -26,6 +26,11 @@ export function isRoutinePreemptError(error?: string): boolean {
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
@@ -65,7 +70,7 @@ async function preemptParkedTurn(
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
@@ -119,6 +119,7 @@ export type DriverActivity =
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
@@ -834,7 +834,7 @@ export class StreamDriver implements TurnDriver {
|		this.#failTurn(turn, message, label);
|	}
|
-	#failTurn(turn: ActiveTurn, message: string, deadline?: "timeout" | "stall"): void {
+	#failTurn(turn: ActiveTurn, message: string, deadline?: "timeout" | "stall", recycleCause?: string): void {
|		this.#settle(turn, {
|			conversationId: turn.conversationId,
|			status: "ERROR",
@@ -844,6 +844,7 @@ export class StreamDriver implements TurnDriver {
|			finished: true,
|			aborted: false,
|			deadline,
+			recycleCause,
|		});
|	}
|
@@ -872,7 +873,8 @@ export class StreamDriver implements TurnDriver {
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
@@ -60,7 +60,7 @@ import path from "node:path";
|import { TurnDiffContext, createExecGitOps, formatInlineDiff, parseEditToolInput } from "./diff-render.ts";
|import { carrierScrubInfo, stageSyspromptAgent } from "./sysprompt-agent.ts";
|import { buildImageNote, stagePromptImages } from "./prompt-images.ts";
-import { FAIL_REASON_AGENT_END, preemptParkedTurnForEphemeral } from "./compaction-preempt.ts";
+import { COMPACTION_PREEMPT_CAUSE, FAIL_REASON_AGENT_END, preemptParkedTurnForEphemeral } from "./compaction-preempt.ts";
|
|const DEFAULT_TIMEOUT_MIN = 10;
|
@@ -1294,7 +1294,7 @@ export class ToolRoundTrips {
|	/** Failed bridge parks: the pi tool keeps running and its toolResult will
|	 *  arrive with the park already gone. Bounded; consumed by the
|	 *  late-delivery path (see buildLateResultPrompt). */
-	#dead = new Map<string, { name: string; reason: string }>();
+	#dead = new Map<string, { name: string; reason: string; deferred: boolean }>();
|	#escalations = new EscalationRegistry();
|	#escalateAfterMs: number | ((name: string) => number);
|	#escalatedTimeoutMs: number | (() => number);
@@ -1339,13 +1339,25 @@ export class ToolRoundTrips {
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
@@ -1502,7 +1514,7 @@ export class ToolRoundTrips {
|	 *  handle, and the agy turn ending does NOT make the still-running pi tool
|	 *  a failure. They settle through resolve(), their own 30m timer, or an
|	 *  abort signal on the pi tool call. */
-	failAll(reason: string): void {
+	failAll(reason: string, recycleCause?: string): void {
|		for (const id of [...this.#pending.keys()]) {
|			const entry = this.#pending.get(id);
|			if (entry?.kind === "approval") {
@@ -1510,11 +1522,11 @@ export class ToolRoundTrips {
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
@@ -1526,11 +1538,16 @@ export class ToolRoundTrips {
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
@@ -1540,7 +1557,7 @@ export class ToolRoundTrips {
|		}
|		entry.reject!(new Error(reason));
|		this.#getDriver().kickIdle();
-		this.#log("round-trip-fail", { callId, name: entry.name, reason }, tombstone ? undefined : "debug");
+		this.#log("round-trip-fail", { callId, name: entry.name, reason }, !tombstone || deferred ? "debug" : "warn");
|	}
|
|	/** Park the MCP call: inject into the live agy turn. Fast calls settle
@@ -2232,7 +2249,7 @@ async function runTurnDriver(
|	const late: LateToolResult[] = [];
|	if (!ephemeral && !isContinuation) {
|		for (const r of collectToolResults(context.messages, deps.roundTrips.deadIds)) {
-			const dead = deps.roundTrips.consumeDead(r.toolCallId);
+			const dead = deps.roundTrips.consumeDead(r.toolCallId, r.isError);
|			if (dead)
|				late.push({
|					name: dead.name,
@@ -2242,6 +2259,7 @@ async function runTurnDriver(
|					images: r.images.length > 0 ? r.images : undefined,
|				});
|		}
+		deps.roundTrips.warnMissingCompactionResults();
|		if (late.length > 0) {
|			deps.log?.("late-result", { tools: late.map((l) => l.name), freshConversation: !existing?.conversationId }, "info");
|		}
BRIDGE_PATCH
}

fork_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/extensions/index.ts b/extensions/index.ts
--- a/extensions/index.ts
+++ b/extensions/index.ts
@@ -825,7 +825,15 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|	// Reload resume: pi wipes extension module state on /new, /resume, /fork
|	// and /reload while the agy-side task keeps running. Armed records without
|	// a settled twin re-arm; the settled record prevents any double wake.
+	// Ignore non-conversation metadata appended between session_before_fork and
+	// session_start (e.g. MixCode cloneTab naming the branch via setSessionName).
+	const forkEntryCount = (entries: unknown[]): number =>
+		entries.filter((entry) => {
+			const type = (entry as { type?: string } | null)?.type;
+			return type !== "session_info" && type !== "label" && type !== "thinking_level_change";
+		}).length;
|	pi.on("session_start", (event, ctx) => {
+		if (ctx.hasUI) activeUi = ctx.ui;
|		try {
|			const sm = ctx.sessionManager as {
|				getSessionId?: () => string;
@@ -836,7 +844,7 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|				const sessionFile = sm.getSessionFile?.();
|				if (sessionFile) realm.clearForkFor(sessionFile);
|			} else if (event.previousSessionFile) {
-				const entryCount = sm.getBranch ? sm.getBranch().length : ctx.sessionManager.getEntries().length;
+				const entryCount = forkEntryCount(sm.getBranch ? sm.getBranch() : ctx.sessionManager.getEntries());
|				const { record, miss } = realm.consumeFork(event.previousSessionFile, entryCount);
|				if (record) {
|					const sid = sm.getSessionId?.();
@@ -960,7 +968,7 @@ export default async function (pi: ExtensionAPI): Promise<void> {
|				realm.clearForkFor(sessionFile);
|				return;
|			}
-			const entryCount = sm.getBranch ? sm.getBranch().length : ctx.sessionManager.getEntries().length;
+			const entryCount = forkEntryCount(sm.getBranch ? sm.getBranch() : ctx.sessionManager.getEntries());
|			realm.stashFork(sessionFile, entryCount, record);
|			fileLog.log(
|				"session-fork-stashed",
BRIDGE_PATCH
}

if sha256sum --check --status <<<"$original"; then
    state=original
elif sha256sum --check --status <<<"$esc_only"; then
    state=esc-only
elif sha256sum --check --status <<<"$warning_only"; then
    state=warning-only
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
    printf 'Bridge %s is already %s.\n' "$version" "$target"
    exit 0
fi

bridge_diff() {
    case "$state/$target" in
        original/patched) esc_diff; warning_diff; fork_diff ;;
        patched/original) fork_diff; warning_diff; esc_diff ;;
        esc-only/patched) warning_diff; fork_diff ;;
        esc-only/original) esc_diff ;;
        warning-only/patched) fork_diff ;;
        warning-only/original) warning_diff; esc_diff ;;
        *) fail "Unexpected transition: $state to $target" ;;
    esac
}

bridge_diff | git apply --check "${flags[@]}"
bridge_diff | git apply "${flags[@]}"
sha256sum --check --status <<<"$expected" || fail "Verification failed. Inspect $PWD before restarting Pi."
printf 'Bridge %s is now %s. Restart Pi to load the change.\n' "$version" "$target"
