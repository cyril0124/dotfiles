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
[[ "$version" == 1.19.0 ]] || fail "Unsupported bridge version $version (expected 1.19.0)"

original_esc='0c664056abbde320848d7e4250ff8f7d50aef4f18c6d0119e022426e36919d82  src/acp/driver.ts
5a3026c325f7ead4f7cc91bf074687b16c1da1895fd998e35d0d4b6d16fc7729  src/driver-types.ts
c83e34990fed67ab3e3f6f8711eef695e0a00c8379457061f5c1f8e97340eff3  src/provider.ts'
patched_esc='2a59012718fae6e6e8523753ecf8b9e17ec5bb8f2b08ea64a13be37fb87c398d  src/acp/driver.ts
4e057c1e75dbdf6aafff72c7e8d688a25ce3a61920418ce183041b1cf9a3a8af  src/driver-types.ts
57ca7354d832acff6a9f73f290e726236f2ee4bc6d063de6033c1ada25dd61ce  src/provider.ts'

original_routing='776bb6ddd52e68965c7fe008d2e0bb9f9f91e13f23bb691570d767f0ad83de8e  extensions/index.ts
0e83edd19ad37d622d68bba8e939f336e26211c458230103680ebccd74f0898a  src/runtime.ts'
patched_routing='f1ba81dab6b2b0cd1cb0edbfdb7e96e5e1c30c6963a509eb6fdf07e5edbb3763  extensions/index.ts
20f901f1975c722631b55fb35be859003303b9cfec883e80b4f9a86ad24eb65a  src/runtime.ts'
original_extra='c382f12e0dcee66a00a58c01ef210397a9fff62d10907341cf0e98253cd88fb6  src/driver.ts
3b638e175539f1f5decc44ea5aeced953daf31f170161e66cb050dad1afa3147  src/compaction-preempt.ts'
original="$original_esc"$'\n'"$original_routing"$'\n'"$original_extra"
esc_only="$patched_esc"$'\n'"$original_routing"$'\n'"$original_extra"
routed="$patched_esc"$'\n'"$patched_routing"$'\n'"$original_extra"
patched='390876e0f5a944f68fb74b0491f61d0582e655d4605ad37a44d41dcadd7128aa  src/driver-types.ts
badcb8e50b775423e220d0d898199512b948aeed3ed3b9f9ceea9ef41e887748  src/acp/driver.ts
a490d9bb80b46d01b355b160921bcbca16649939c0e016315f932b316f7dc9fa  src/driver.ts
1d4e7dd0b7aeb2b39cc481c627b3a42747d40a3c5cd51676e79227d644b85c68  src/compaction-preempt.ts
ba1423577aeb1902ec33c551689de4b805d4b1b85d186214c62213b2e03c82e6  src/provider.ts
2d5f10462f17357eb7c26f9743da6aa896309ff67cbaef130e84a518367eb909  extensions/index.ts
20f901f1975c722631b55fb35be859003303b9cfec883e80b4f9a86ad24eb65a  src/runtime.ts'

# Encode context spaces so formatting the script cannot strip them from blank lines.
esc_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/src/acp/driver.ts b/src/acp/driver.ts
--- a/src/acp/driver.ts
+++ b/src/acp/driver.ts
@@ -121,6 +121,7 @@
|	 *  wait, so the driver tears down instead. */
|	promptStarted: boolean;
|	aborted: boolean;
+	detachAbort?: () => void;
|	abortedBy: "signal" | "timer" | null;
|	parks: number;
|	/** Wall-clock deadline of the overall timer; null while paused. */
@@ -178,7 +179,7 @@
|
|	get activeHandle(): TurnHandle | null {
|		const t = this.#active;
-		return t && !t.closed ? this.#makeHandle(t) : null;
+		return t && !t.closed && !t.aborted ? this.#makeHandle(t) : null;
|	}
|
|	set onTurnEnd(fn: ((outcome: TurnOutcome) => void) | undefined) {
@@ -280,14 +281,7 @@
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
@@ -458,7 +452,7 @@
|				usage: settleUsage,
|				error: mapped.error,
|				finished: true,
-				aborted: mapped.aborted,
+				aborted: turn.aborted || mapped.aborted,
|			});
|		} catch (err) {
|			if (turn.closed) return;
@@ -528,13 +522,17 @@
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
@@ -734,9 +732,23 @@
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
@@ -940,6 +952,8 @@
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
@@ -145,6 +145,8 @@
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
@@ -2143,6 +2143,7 @@
|	let stagedAgentName: string | undefined;
|	const active = isContinuation ? deps.driver.reentry() : null;
|	if (active) {
+		active.bindAbortSignal?.(options?.signal);
|		handle = active;
|	} else {
|		// Dead turn: claim NOW (single-use). A live turn claims after outcome
BRIDGE_PATCH
}

routing_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/extensions/index.ts b/extensions/index.ts
--- a/extensions/index.ts
+++ b/extensions/index.ts
@@ -23,6 +23,8 @@
|	type ExtensionAPI,
|	type ExtensionCommandContext,
|	type ExtensionUIContext,
+	SettingsManager,
+	compact,
|	createBashToolDefinition,
|	createEditToolDefinition,
|	createWriteToolDefinition,
@@ -707,7 +709,7 @@
|		backgroundWatchers.clear();
|		pendingCompactionHandoff.clear();
|	});
-	pi.on("session_before_compact", async (event) => {
+	pi.on("session_before_compact", async (event, ctx) => {
|		try {
|			// Native ACP activity lives only in display entries the summarizer
|			// never sees; fileOps is what carries it into the summary (#32).
@@ -734,6 +736,31 @@
|				{ error: err instanceof Error ? err.message : String(err) },
|				"warn",
|			);
+		}
+		if (engine !== "acp" || ctx.model?.provider !== "antigravity" || event.reason === "manual") return;
+		if (!realm.hasMultipleSessions) return;
+
+		// Pi gives each summary a fresh ID. Keep it distinct and carry the owning tab through provider wrappers.
+		const owner = ctx.sessionManager.getSessionId();
+		try {
+			const retry = SettingsManager.inMemory({ retry: pi.getSettings().retry }).getRetrySettings();
+			const compaction = await compact(
+				event.preparation, ctx.model, undefined, undefined, event.customInstructions,
+				event.signal, ctx.thinkingLevel,
+				(model, context, options) => ctx.modelRegistry.streamSimple(model, context, {
+					...options,
+					sessionId: `${owner}:compact:${options?.sessionId}`,
+				}),
+				undefined, retry,
+			);
+			return { compaction };
+		} catch (err) {
+			if (!event.signal.aborted) {
+				const message = err instanceof Error ? err.message : String(err);
+				fileLog.log("compaction-failed", { message }, "error");
+				if (ctx.hasUI) ctx.ui.notify(message, "error");
+			}
+			return { cancel: true };
|		}
|	});
|	pi.on("session_compact", (_event, ctx) => {
diff --git a/src/runtime.ts b/src/runtime.ts
--- a/src/runtime.ts
+++ b/src/runtime.ts
@@ -86,6 +86,7 @@
|}
|
|export interface BridgeRealm {
+	readonly hasMultipleSessions: boolean;
|	readonly store: SessionStore;
|	readonly streamSimple: BridgeStreamSimple;
|	join(port: SessionPort): RealmSession;
@@ -110,13 +111,17 @@
|	#server: McpServerHandle | null = null;
|	#closing: Promise<void> = Promise.resolve();
|
+	get hasMultipleSessions(): boolean {
+		return this.#members.size > 1;
+	}
+
|	get store(): SessionStore {
|		this.#store ??= new SessionStore();
|		return this.#store;
|	}
|
|	readonly streamSimple: BridgeStreamSimple = (model, context, options) => {
-		const member = this.#memberFor(options?.sessionId);
+		const member = this.#memberFor(options);
|		if (!member) return refusedStream(model, "Antigravity bridge: no live session in this process");
|		return member.port.streamSimple(model, context, options);
|	};
@@ -142,9 +147,16 @@
|		await this.#teardown();
|	}
|
-	#memberFor(sessionId: string | undefined): Member | undefined {
+	#memberFor(options: SimpleStreamOptions | undefined): Member | undefined {
|		const members = [...this.#members];
+		const sessionId = options?.sessionId;
|		if (sessionId) {
+			const marker = options?.cacheRetention === "none" ? sessionId.lastIndexOf(":compact:") : -1;
+			if (marker >= 0) {
+				// A closed tab's summary must never fall back to the only remaining tab.
+				const owner = sessionId.slice(0, marker);
+				return members.findLast((member) => member.port.sessionId() === owner);
+			}
|			// Prefer newest member when a reload temporarily overlaps two sessions with the same id.
|			for (let i = members.length - 1; i >= 0; i--) {
|				if (members[i].port.sessionId() === sessionId) return members[i];
BRIDGE_PATCH
}

warning_diff() {
    sed 's/^|/ /' <<'BRIDGE_PATCH'
diff --git a/src/driver-types.ts b/src/driver-types.ts
--- a/src/driver-types.ts
+++ b/src/driver-types.ts
@@ -112,6 +112,7 @@
|
|export interface TurnOutcome {
|	conversationId?: string;
+	recycleCause?: string;
|	status: "OK" | "ERROR" | "UNKNOWN";
|	response: string;
|	error?: string;
diff --git a/src/acp/driver.ts b/src/acp/driver.ts
--- a/src/acp/driver.ts
+++ b/src/acp/driver.ts
@@ -1077,6 +1077,7 @@
|				conversationId: turn.sessionId,
|				status: "ERROR",
|				response: turn.response.text,
+				recycleCause: reason === "recycle" ? cause : undefined,
|				error: `ACP driver ${reason === "recycle" ? "recycled" : "shut down"} mid-turn${cause ? ` (${cause})` : ""}`,
|				finished: true,
|				aborted: false,
diff --git a/src/driver.ts b/src/driver.ts
--- a/src/driver.ts
+++ b/src/driver.ts
@@ -809,7 +809,7 @@
|		this.#failTurn(turn, message, label);
|	}
|
-	#failTurn(turn: ActiveTurn, message: string, deadline?: "timeout" | "stall"): void {
+	#failTurn(turn: ActiveTurn, message: string, deadline?: "timeout" | "stall", recycleCause?: string): void {
|		this.#settle(turn, {
|			conversationId: turn.conversationId,
|			status: "ERROR",
@@ -819,6 +819,7 @@
|			finished: true,
|			aborted: false,
|			deadline,
+			recycleCause,
|		});
|	}
|
@@ -847,7 +848,8 @@
|		this.#log(`close:${reason}${cause ? `:${cause}` : ""}`);
|		const turn = this.#active;
|		if (turn && !turn.closed) {
-			this.#failTurn(turn, `agy driver ${reason === "recycle" ? "recycled" : "shut down"} mid-turn${cause ? ` (${cause})` : ""}`);
+			const message = `agy driver ${reason === "recycle" ? "recycled" : "shut down"} mid-turn${cause ? ` (${cause})` : ""}`;
+			this.#failTurn(turn, message, undefined, reason === "recycle" ? cause : undefined);
|		}
|		// Home disposal must NOT be gated on a live child: the child can exit
|		// (or be deadline-killed) well before close runs, and an early return
diff --git a/src/compaction-preempt.ts b/src/compaction-preempt.ts
--- a/src/compaction-preempt.ts
+++ b/src/compaction-preempt.ts
@@ -3,12 +3,17 @@
|// Tombstoned parks keep late delivery after the rotation; escalated calls
|// are spared (agy holds their poll handle, the turn is not blocked on pi).
|
-import type { TurnDriver } from "./driver-types.js";
+import type { TurnDriver, TurnOutcome } from "./driver-types.js";
|import type { ToolRoundTrips } from "./provider.js";
|
|/** close() cause recorded in the recycle stats and the settled outcome
| *  error, so a preempted turn is identifiable in the file log. */
|export const COMPACTION_PREEMPT_CAUSE = "compaction";
+
+export function turnEndLevel(outcome: TurnOutcome): "debug" | "info" | "warn" {
+	if (outcome.recycleCause === COMPACTION_PREEMPT_CAUSE) return "debug";
+	return outcome.status === "OK" ? "info" : "warn";
+}
|
|const DEFAULT_CLOSE_TIMEOUT_MS = 5_000;
|
@@ -64,6 +69,6 @@
|	if (result === "timeout") {
|		log?.("compaction-preempt-close-timeout", { closeTimeoutMs }, "warn");
|	}
-	log?.("compaction-preempt", { cause: COMPACTION_PREEMPT_CAUSE }, "info");
+	log?.("compaction-preempt", { cause: COMPACTION_PREEMPT_CAUSE }, "debug");
|	return true;
|}
diff --git a/src/provider.ts b/src/provider.ts
--- a/src/provider.ts
+++ b/src/provider.ts
@@ -45,6 +45,7 @@
|import { detectQuotaNotice, quotaErrorMessage } from "./quota-notice.js";
|import { redactText } from "./redact.js";
|import { loadConfig } from "./config.js";
+import { COMPACTION_PREEMPT_CAUSE } from "./compaction-preempt.js";
|import { GATE_MARKER, mapNativeToShadow, stripMarkerFields } from "./approval-gate.js";
|import type { ApprovalDecision, ApprovalPayload, ApprovalParkApi } from "./mcp-server.js";
|import path from "node:path";
@@ -1140,7 +1141,7 @@
|	/** Failed bridge parks: the pi tool keeps running and its toolResult will
|	 *  arrive with the park already gone. Bounded; consumed by the
|	 *  late-delivery path (see buildLateResultPrompt). */
-	#dead = new Map<string, { name: string; reason: string }>();
+	#dead = new Map<string, { name: string; reason: string; deferred: boolean }>();
|	#escalations = new EscalationRegistry();
|	#escalateAfterMs: number | ((name: string) => number);
|	#getDriver: () => TurnDriver;
@@ -1181,11 +1182,23 @@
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
+	}
+
+	/** Keep the tombstone for a late result, but report a missing handoff only once. */
+	warnMissingCompactionResults(): void {
+		for (const [callId, dead] of this.#dead) {
+			if (!dead.deferred) continue;
+			dead.deferred = false;
+			this.#log("round-trip-fail", { callId, name: dead.name, reason: "result missing after compaction" }, "warn");
+		}
|	}
|
|	/** Poll view for an escalated call (undefined when the id never escalated:
@@ -1313,7 +1326,7 @@
|	 *  handle, and the agy turn ending does NOT make the still-running pi tool
|	 *  a failure. They settle through resolve(), their own 30m timer, or an
|	 *  abort signal on the pi tool call. */
-	failAll(reason: string): void {
+	failAll(reason: string, recycleCause?: string): void {
|		for (const id of [...this.#pending.keys()]) {
|			const entry = this.#pending.get(id);
|			if (entry?.kind === "approval") {
@@ -1321,11 +1334,11 @@
|				continue;
|			}
|			if (entry?.kind === "bridge" && entry.escalated) continue;
-			this.#fail(id, reason);
-		}
-	}
-
-	#fail(callId: string, reason: string): void {
+			this.#fail(id, reason, recycleCause);
+		}
+	}
+
+	#fail(callId: string, reason: string, recycleCause?: string): void {
|		const entry = this.#pending.get(callId);
|		if (!entry) return;
|		if (entry.kind === "rt") {
@@ -1337,16 +1350,21 @@
|		clearTimeout(entry.timer);
|		if (entry.escalateTimer) clearTimeout(entry.escalateTimer);
|		if (entry.onAbort && entry.signal) entry.signal.removeEventListener("abort", entry.onAbort);
-		this.#dead.set(callId, { name: entry.name, reason });
+		const deferred = recycleCause === COMPACTION_PREEMPT_CAUSE;
+		this.#dead.set(callId, { name: entry.name, reason, deferred });
|		while (this.#dead.size > MAX_PARK_TOMBSTONES) {
|			const oldest = this.#dead.keys().next().value;
|			if (oldest === undefined) break;
+			const evicted = this.#dead.get(oldest);
+			if (evicted?.deferred) {
+				this.#log("round-trip-fail", { callId: oldest, name: evicted.name, reason: "deferred result evicted" }, "warn");
+			}
|			this.#dead.delete(oldest);
|		}
|		if (entry.escalated) this.#escalations.settleFailed(callId, reason);
|		entry.reject!(new Error(reason));
|		this.#getDriver().kickIdle();
-		this.#log("round-trip-fail", { callId, name: entry.name, reason });
+		this.#log("round-trip-fail", { callId, name: entry.name, reason }, deferred ? "debug" : "warn");
|	}
|
|	/** Park the MCP call: inject into the live agy turn. Fast calls settle
@@ -2023,7 +2041,7 @@
|	const late: LateToolResult[] = [];
|	if (!ephemeral && !isContinuation) {
|		for (const r of collectToolResults(context.messages, deps.roundTrips.deadIds)) {
-			const dead = deps.roundTrips.consumeDead(r.toolCallId);
+			const dead = deps.roundTrips.consumeDead(r.toolCallId, r.isError);
|			if (dead)
|				late.push({
|					name: dead.name,
@@ -2033,6 +2051,7 @@
|					images: r.images.length > 0 ? r.images : undefined,
|				});
|		}
+		deps.roundTrips.warnMissingCompactionResults();
|		if (late.length > 0) {
|			deps.log?.("late-result", { tools: late.map((l) => l.name), freshConversation: !existing?.conversationId }, "info");
|		}
diff --git a/extensions/index.ts b/extensions/index.ts
--- a/extensions/index.ts
+++ b/extensions/index.ts
@@ -54,7 +54,7 @@
|} from "../src/provider.js";
|import { handoffToast } from "../src/handoff-toast.js";
|import { collectNativeFileOps } from "../src/native-fileops.js";
-import { preemptParkedTurnForCompaction } from "../src/compaction-preempt.js";
+import { preemptParkedTurnForCompaction, turnEndLevel } from "../src/compaction-preempt.js";
|import { PollRunFolder, type PollRunData } from "../src/poll-fold.js";
|import {
|	createShadowTool,
@@ -550,9 +550,9 @@
|			// Error text can embed the child's stderr tail; cap it in line with
|			// the ACP driver's 200-char stderr slices.
|			{ status: outcome.status, error: outcome.error?.slice(0, 500), aborted: outcome.aborted },
-			outcome.status === "OK" ? "info" : "warn",
+			turnEndLevel(outcome),
|		);
-		roundTrips.failAll(FAIL_REASON_TURN_END);
+		roundTrips.failAll(FAIL_REASON_TURN_END, outcome.recycleCause);
|		// Closes a poll run that no display event flushed.
|		closePollRun();
|		// Stamp live escalations with the ended turn's conversation: the park
@@ -721,15 +721,9 @@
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
BRIDGE_PATCH
}

if sha256sum --check --status <<<"$original"; then
    state=original
elif sha256sum --check --status <<<"$esc_only"; then
    state=esc-only
elif sha256sum --check --status <<<"$routed"; then
    state=routed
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
        original/patched|patched/original) esc_diff; routing_diff; warning_diff ;;
        esc-only/patched) routing_diff; warning_diff ;;
        routed/patched) warning_diff ;;
        routed/original) esc_diff; routing_diff ;;
        esc-only/original) esc_diff ;;
        *) fail "Unexpected transition: $state to $target" ;;
    esac
}

bridge_diff | git apply --check "${flags[@]}"
bridge_diff | git apply "${flags[@]}"
sha256sum --check --status <<<"$expected" || fail "Verification failed. Inspect $PWD before restarting Pi."
printf 'Bridge %s is now %s. Restart Pi to load the change.\n' "$version" "$target"
